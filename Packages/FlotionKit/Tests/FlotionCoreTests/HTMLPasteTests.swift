import FlotionCore
import Testing

@Suite struct HTMLPasteTests {
    private func parse(_ html: String) -> [Block] {
        let blocks = HTMLPaste.blocks(html, hasPlainText: true) ?? []
        let chrome = HTMLPaste.blocks("<meta charset='utf-8'>" + html, hasPlainText: true) ?? []
        #expect(blocks.elementsEqual(chrome) {
            $0.type == $1.type && $0.depth == $1.depth && $0.runs == $1.runs && $0.props == $1.props
        }, "Adding a charset tag must not change \(html)")
        return blocks
    }

    @Test func rawScriptAndStyleText() {
        let html = """
            <script>if (a<b) {}</script><p>One</p>
            <style data-example="x">p::after { content: '<span>'; }</STYLE >
            <SCRIPT>let text = "</scripted>";</script><p>Two</p>
            """
        #expect(parse(html).map(\.plainText) == ["One", "Two"])
        #expect(parse("<p>ok</p><script>if (a<b)").isEmpty)
    }

    @Test func trailingBreaksAndBlankLines() {
        let blocks = parse("<div>One<br></div><div><br></div><div>Two</div>")
        #expect(blocks.map(\.plainText) == ["One", "", "Two"])
        #expect(blocks.map(\.type) == [.paragraph, .paragraph, .paragraph])
        #expect(parse("<p>A<br>B<br><br></p>").first?.plainText == "A\nB\n")
        #expect(parse("<div><b>One<br></b>  </div><p><br></p>").map(\.plainText) == ["One", ""])
        #expect(parse("<pre><code>A<br>B<br></code></pre>").first?.plainText == "A\nB")
    }

    @Test func webFragment() {
        let blocks = parse("""
            <!DOCTYPE html><html><head><meta charset="utf-8"></head><body><!--StartFragment-->
            <h1>One</h1><h2>Two</h2><h3>Three</h3><h5>Five</h5>
            <p>Look <strong>here</strong> <i>now</i><br>Next&nbsp;line</p>
            <div>A <del>removed</del> word and <code>x</code>.</div>
            <!--EndFragment--></body></html>
            """)
        #expect(blocks.map(\.type) == [.heading1, .heading2, .heading3, .heading3, .paragraph, .paragraph])
        #expect(blocks.map(\.plainText) == ["One", "Two", "Three", "Five", "Look here now\nNext\u{a0}line", "A removed word and x."])
        #expect(blocks.last?.runs.contains(TextRun("removed", marks: .strike)) == true)
        #expect(blocks.last?.runs.contains(TextRun("x", marks: .code)) == true)
    }

    @Test func spacesBetweenInlineElements() {
        let runs = parse("<p><b>One</b> <em>two</em> <a href='https://example.org/a?x=1&amp;y=2'>site</a></p>").first?.runs
        #expect(runs == [TextRun("One", marks: .bold), TextRun(" "), TextRun("two", marks: .italic),
                         TextRun(" "), TextRun("site", link: "https://example.org/a?x=1&y=2")])
    }

    @Test func nestedLists() {
        let blocks = parse("""
            <ol><li>A<ul><li data-checked="true">B</li>
            <li><span role="checkbox" aria-checked="false"></span>C</li></ul></li>
            <li>D</li></ol><p>Outside</p>
            """)
        #expect(blocks.map(\.plainText) == ["A", "B", "C", "D", "Outside"])
        #expect(blocks.map(\.type) == [.numbered, .todo, .todo, .numbered, .paragraph])
        #expect(blocks.map(\.depth) == [0, 1, 1, 0, 0])
        #expect(blocks.compactMap(\.props.checked) == [true, false])
    }

    @Test func keepRealCode() {
        let code = parse("<pre><code class='language-swift'><span>let</span> x = 1<br>    print(x)</code></pre>")
        #expect(code.first?.type == .code)
        #expect(code.first?.props.language == "swift")
        #expect(code.first?.plainText == "let x = 1\n    print(x)")
        #expect(parse("<pre>  a\n  b</pre>").first?.type == .code)
        #expect(parse("<div style='white-space:pre'><span style='color:red'>x</span></div>").isEmpty)
    }

    @Test func chatCodeKeepsItsOwnTextAndLanguage() {
        let html = """
            <p>Use <strong>bold</strong></p><pre class="overflow"><div><div>python</div><div><button>Copy code</button></div><div><code class="language-python"><span># hi</span>
            x = 1
            </code></div></div></pre>
            """
        for prefix in ["", "<meta charset='utf-8'>", "<p>R&D<br>note&nbsp;&copy;<img src='image'></p>"] {
            let blocks = parse(prefix + html)
            #expect(blocks.map(\.type) == (prefix.hasPrefix("<p>") ? [.paragraph, .paragraph, .code] : [.paragraph, .code]))
            #expect(blocks.last?.props.language == "python")
            #expect(blocks.last?.plainText == "# hi\nx = 1")
        }
        let raw = parse("<pre><button>Copy</button>one &amp; two\n\n</pre>")
        #expect(raw.first?.plainText == "one & two\n")
    }

    @Test func voidTagsAndEntities() {
        let blocks = parse("<p>R&D<br>note&nbsp;&copy; &#x1F331; &lt;ok&gt;<img src='image'></p><hr><ul><li><input type=checkbox checked>Done</li></ul>")
        #expect(blocks.map(\.type) == [.paragraph, .divider, .todo])
        #expect(blocks.map(\.plainText) == ["R&D\nnote\u{a0}© 🌱 <ok>", "", "Done"])
        #expect(blocks.last?.props.checked == true)
    }

    @Test func listContinuationMatchesMarkdown() {
        let html = parse("<ol><li><p>One</p><p>more</p></li><li><p>Two</p></li></ol>")
        let markdown = MarkdownCodec.parse("1. One\n\n   more\n\n2. Two")
        #expect(html.map(\.plainText) == markdown.map(\.plainText))
        #expect(html.map(\.type) == markdown.map(\.type))
        #expect(html.map(\.depth) == markdown.map(\.depth))
        #expect(markdown.map(\.type) == [.numbered, .paragraph, .numbered])
        #expect(markdown.map(\.depth) == [0, 1, 0])
        let task = parse("<ul><li data-checked='true'><p>Task</p><p>Note</p><ol><li>Sub</li></ol></li></ul>")
        #expect(task.map(\.type) == [.todo, .paragraph, .numbered])
        #expect(task.map(\.depth) == [0, 1, 1])
        #expect(task.compactMap(\.props.checked) == [true])
    }

    @Test func docsStylesNeedNoStylesheet() {
        let blocks = parse("""
            <b style="font-weight:normal"><p><span style="white-space:pre-wrap">Note </span><span
            style="white-space:pre-wrap; font-weight:700; font-style: italic">this</span></p></b>
            """)
        #expect(blocks.first?.runs == [TextRun("Note "), TextRun("this", marks: [.bold, .italic])])
    }

    @Test func untrustedFragments() {
        for input in ["<p>unfinished", "<b><i>wrong</b></i>", "<div", "no tags", "<!-- comment -->",
                      "<script>bad()</script>", "<style>@import 'https://example.invalid';</style>",
                      "<!DOCTYPE html SYSTEM 'https://example.invalid'><p>x</p>"] {
            #expect(parse(input).isEmpty, "\(input)")
        }
        let safe = parse("<p onclick='bad()'>a<img src='https://example.invalid'>b<iframe src='https://example.invalid'></iframe></p>")
        #expect(safe.first?.plainText == "ab")
    }
}
