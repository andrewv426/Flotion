#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelfTest {
    static func checkHTMLPaste(_ check: (Bool, String) -> Void) {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func read(_ html: String, text: String? = "fallback", type: String? = nil, literal: Bool = false) -> [Block] {
            board.clearContents()
            board.setString(html, forType: .html)
            if let text { board.setString(text, forType: .string) }
            if let type { board.setString("{}", forType: .init(type)) }
            let blocks = Clipboard.blocks(from: board, startingAt: 1, literal: literal, marks: [], link: nil) ?? []
            board.setString("<meta charset='utf-8'>" + html, forType: .html)
            let chrome = Clipboard.blocks(from: board, startingAt: 1, literal: literal, marks: [], link: nil) ?? []
            check(blocks.elementsEqual(chrome) {
                $0.type == $1.type && $0.depth == $1.depth && $0.runs == $1.runs && $0.props == $1.props
            }, "charset prefix leaves web paste unchanged")
            return blocks
        }
        let fixture = "<b>HTML</b>"
        let rtf = NSAttributedString(string: "RTF").rtf(from: NSRange(location: 0, length: 3), documentAttributes: [:])
        for mask in 1...7 {
            board.clearContents()
            if mask & 4 != 0, let rtf { board.setData(rtf, forType: .rtf) }
            if mask & 2 != 0 { board.setString(fixture, forType: .html) }
            if mask & 1 != 0 { board.setString("plain", forType: .string) }
            let expected = mask & 2 != 0 ? TextRun("HTML", marks: .bold) : TextRun(mask & 1 != 0 ? "plain" : "RTF")
            let clipped = Clipboard.blocks(from: board, startingAt: 1, literal: false, marks: [], link: nil)
            check(clipped?.first?.runs == [expected], "HTML, plain and RTF combination \(mask)")
        }
        check(read(fixture, text: "# Orion").first?.type == .heading1, "ChatGPT Markdown beats HTML")
        check(read(fixture, text: "Orion\n• upper").first?.runs == [TextRun("HTML", marks: .bold)], "Notion HTML beats plain")
        check(read(fixture, literal: true).first?.plainText == "fallback", "match style ignores HTML")
        for type in ["com.microsoft.VSCode.editorData", "com.apple.dt.Xcode.source", "com.jetbrains.editor", "com.apple.Terminal.text"] {
            check(read(fixture, text: "# code", type: type).first?.plainText == "# code", "\(type) keeps code literal")
        }
        let styled = "<pre><span style='color:red'>let</span> x = 2</pre>"
        check(read(styled, text: "let x = 2").first?.type == .paragraph, "highlighted source stays literal")
        let docs = read("""
            <meta charset="utf-8"><b id="docs-internal-guid-test" style="font-weight:normal">
            <h1>Résumé 🧭</h1><p><span>Plan </span><span style="font-weight:700">ahead</span><br>
            <span style="font-style:italic;text-decoration:line-through">later</span></p></b>
            """)
        check(docs.map(\.type) == [.heading1, .paragraph] && docs.first?.plainText == "Résumé 🧭"
              && docs.last?.runs == [TextRun("Plan "), TextRun("ahead", marks: .bold), TextRun("\n"),
                                     TextRun("later", marks: [.italic, .strike])], "Docs weight, inline styles and break")
        let safari = read("<p><b>One</b> <em>two</em> <a href='https://example.org/a?x=1&amp;y=2'>site</a></p>")
        check(safari.first?.runs == [TextRun("One", marks: .bold), TextRun(" "), TextRun("two", marks: .italic),
                                     TextRun(" "), TextRun("site", link: "https://example.org/a?x=1&y=2")], "Safari inline styles and URL")
        let notion = read("""
            <ul><li><p>Pack</p><ol><li>First</li><li>Second</li></ol></li>
              <li><input type="checkbox" checked> Boots</li><li><input type="checkbox"> Map</li></ul>
            <blockquote><p>Keep <code>dry</code></p><p>Go</p></blockquote><hr>
            <pre><code class="language-swift">let x = 1
                print(x)</code></pre>
            """)
        check(notion.map(\.type) == [.bullet, .numbered, .numbered, .todo, .todo, .quote, .quote, .divider, .code]
              && notion.map(\.depth) == [0, 1, 1, 0, 0, 0, 0, 0, 0] && notion[3].props.checked == true
              && notion[4].props.checked == false && notion[5].runs.last?.marks == .code
              && notion[8].plainText == "let x = 1\n    print(x)", "Notion nested list, tasks, quotes, rule and code")
        for url in ["javascript:alert(1)", "data:text/html,x", "file:///tmp/a", "flotion://page/1", "//example.org", "/path",
                    "https://example.org", "http://example.org", "mailto:hi@example.org"] {
            let expected = url.hasPrefix("http") || url.hasPrefix("mailto") ? url : nil
            let link = read("<p><a href='\(url)'>label</a></p>").first?.runs
            check(link == [TextRun("label", link: expected)], "HTML link policy \(url)")
        }
        let safe = read("<style>p{color:red}</style><script>bad()</script><p>Safe <u>text</u><img src='https://example.invalid/pixel'></p>")
        check(safe.map(\.plainText) == ["Safe text"], "no scripts, styles or image content")
        for html in ["<p><b>unfinished", "<p>broken</div>", "<a href='missing>", "<!DOCTYPE x [<!ENTITY e SYSTEM 'file:///nonexistent'>]><p>&e;</p>"] {
            check(read(html).first?.plainText == "fallback", "broken or unsafe HTML falls back to plain text")
        }
    }
}
#endif
