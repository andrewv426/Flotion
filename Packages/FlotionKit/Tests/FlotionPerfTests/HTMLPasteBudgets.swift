import FlotionCore
import Testing

@MainActor @Suite struct HTMLPasteBudgets {
    @Test func largeWebSelections() {
        let paragraph = "<p>Some <b>text</b> &amp; more words here</p>"
        let span = #"<span style="font-weight: 700; font-style: italic; color: #111111;">some text</span>"#
        let line = "<span class=\"k\">let</span> x = 1\n"
        let cases = [
            ("2,000 paragraphs", String(repeating: paragraph, count: 2_000), 2_000, "Some text & more words here"),
            ("8,000 paragraphs", String(repeating: paragraph, count: 8_000), 8_000, "Some text & more words here"),
            ("8,000 styled spans", "<p>" + String(repeating: span, count: 8_000) + "</p>", 1, String(repeating: "some text", count: 8_000)),
            ("8,000 highlighted lines", "<pre><code>" + String(repeating: line, count: 8_000) + "</code></pre>", 1,
             String(repeating: "let x = 1\n", count: 7_999) + "let x = 1"),
        ]
        for (name, html, count, last) in cases {
            var blocks: [Block] = []
            let timing = measure("parse HTML, \(name)", runs: 5) { _ in
                blocks = HTMLPaste.blocks(html, hasPlainText: true) ?? []
            }
            #expect(blocks.count == count)
            #expect(blocks.last?.plainText == last)
            #expect(timing.p95 < 100, "\(name) should parse in under 100 ms")
        }
    }
}
