import FlotionCore
import Testing

@Suite struct MarkdownRoundTripTests {
    private func check(_ blocks: [Block], sourceLocation: SourceLocation = #_sourceLocation) {
        let markdown = MarkdownCodec.render(blocks)
        let parsed = MarkdownCodec.parse(markdown)
        #expect(parsed.count == blocks.count && zip(parsed, blocks).allSatisfy { a, b in
            a.type == b.type && a.depth == b.depth && a.props == b.props && a.runs == b.runs.normalized()
        }, "Markdown \(markdown.debugDescription) gave \(parsed.map(\.runs))", sourceLocation: sourceLocation)
    }

    @Test func backticksAndPadding() {
        for body in ["``", "a``b", "````", "a\n````\nb", " a ", "  ", "` a`", "a\n\nb"] {
            check([Block(.code, body, props: .init(language: "swift"))])
            check([Block(runs: [TextRun(body, marks: .code)])])
        }
    }

    @Test func emphasis() {
        for bits in 0..<16 {
            check([Block(runs: [TextRun("word", marks: Marks(rawValue: bits))])])
        }
        let both: Marks = [.bold, .italic]
        check([Block(runs: [TextRun("a", marks: .bold), TextRun("b", marks: .italic)])])
        check([Block(runs: [TextRun("a", marks: .bold), TextRun("b", marks: both), TextRun("c", marks: .italic)])])
        check([Block(runs: [TextRun("a", marks: .italic), TextRun("b", marks: both), TextRun("c", marks: .bold)])])
        let nested = "**outer *inner* end**"
        #expect(MarkdownCodec.render(MarkdownCodec.parse(nested)) == nested)
        check([Block(runs: [TextRun("("), TextRun("hello!", marks: .bold), TextRun(")")])])
        check([Block(runs: [TextRun("a"), TextRun("!", marks: .bold), TextRun("b")])])
        check([Block(runs: [TextRun("a", marks: .bold), TextRun("b", marks: [.bold, .strike]),
                            TextRun(" c ", marks: .strike), TextRun("d", marks: [.strike, .code])])])
        check([Block(runs: [TextRun("bold ", marks: .bold, link: "u"), TextRun("and italic", marks: both, link: "u")])])
        check([Block(runs: [TextRun("a"), TextRun("🍀", marks: .italic), TextRun("b")])])
        check([Block(runs: [TextRun("!"), TextRun("link", link: "url")])])
    }

    @Test func destinations() {
        for url in ["https://a.test/(b)", "a)", "a(", "a b", "a&copy;", "a\\b", "a>b c"] {
            check([Block(runs: [TextRun("!", marks: .italic), TextRun("title", marks: .bold, link: url)])])
        }
    }

    @Test func lineBoundaries() {
        for text in ["\n", "a\n", "\n\n", " a ", "\tindented", "    x", "a\n# b", "a\n- b", "a\n> b", "a\n1. b", "a\n---", "a\n\n", "x #", "&amp; &#39; <div>"] {
            for type in [BlockType.paragraph, .quote, .bullet, .heading1] {
                check([Block(type, text)])
            }
        }
    }

    @Test func emptyBlocksAndQuotes() {
        check([Block(), Block(.paragraph, "a"), Block(), Block(), Block(.quote, ""), Block(.quote, "a"), Block(.quote, "b"), Block()])
        for checked in [true, false] {
            check([Block(.todo, "", props: .init(checked: checked))])
        }
        #expect(MarkdownCodec.parse("> a\n>\n> b").map(\.plainText) == ["a", "b"])
    }

    @Test func sourceText() {
        for text in ["![label](url)", "![](url)", "🍀 ![a *b*](<a b> 'title') here", "| A | B |\n| :--- | ---: |\n| y | z |"] {
            let parsed = MarkdownCodec.parse(text)
            #expect(parsed.map(\.plainText) == [text])
            check(parsed)
        }
        #expect(MarkdownCodec.parse("#### d\n##### e\n###### f").map(\.type) == [.heading3, .heading3, .heading3])
        let items = MarkdownCodec.parse("5. a\n6. b")
        #expect(items.map(\.plainText) == ["a", "b"])
        #expect(items.map(\.type) == [.numbered, .numbered])
        check(items)
    }

    @Test func ordinaryProse() {
        let text = "2 * 3 * 4, 2 < 3, R&D, snake_case_name and https://a.test/a_b_c"
        #expect(MarkdownCodec.render([Block(.paragraph, text)]) == text)
        for type in [BlockType.toggle, .paragraph] {
            check([Block(type, #"run --flag a---b wait... it's "quoted""#)])
        }
    }

    // The editor audit's generator and draw order. Every case must preserve the whole paragraph.
    @Test(arguments: [UInt64(0xC0FFEE), 1, 42, 2027]) func auditParagraphs(initial: UInt64) {
        var seed = initial
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(n))
        }
        let tokens = ["a", "b", " 🍀", " ", "!", ".", "`", "``", "\n", "a\nb", "x ", "*", "#", ">", "(", "_", "🌒", "a!", "/", "a_b", "`a`"]
        let links: [String?] = [nil, nil, nil, nil, "u", "u(a)", "u)"]
        for i in 0..<3000 {
            let runs = (0...next(3)).map { _ in
                TextRun(tokens[next(tokens.count)], marks: Marks(rawValue: next(16)), link: links[next(links.count)])
            }.normalized()
            let markdown = MarkdownCodec.render([Block(runs: runs)])
            let parsed = MarkdownCodec.parse(markdown)
            guard parsed.count == 1, parsed[0].type == .paragraph, parsed[0].runs == runs else {
                Issue.record("Case \(i), \(runs) → \(markdown.debugDescription) → \(parsed.map(\.runs))")
                return
            }
        }
    }
}
