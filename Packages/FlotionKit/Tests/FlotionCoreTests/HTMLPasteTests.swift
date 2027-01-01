import FlotionCore
import Testing

@Suite struct HTMLPasteTests {
    private func parse(_ html: String) -> [Block] {
        HTMLPaste.blocks(html, hasPlainText: true) ?? []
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
