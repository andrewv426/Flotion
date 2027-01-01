import FlotionCore
import Testing

@Suite struct MarkdownRoundTripTests {
    private func check(_ blocks: [Block], sourceLocation: SourceLocation = #_sourceLocation) {
        let markdown = MarkdownCodec.render(blocks)
        let parsed = MarkdownCodec.parse(markdown)
        #expect(sameBlocks(parsed, blocks), "Markdown \(markdown.debugDescription) gave \(parsed.map(\.runs))", sourceLocation: sourceLocation)
    }

    private func sameBlocks(_ parsed: [Block], _ blocks: [Block]) -> Bool {
        parsed.count == blocks.count && zip(parsed, blocks).allSatisfy { a, b in
            a.type == b.type && a.depth == b.depth && a.props == b.props && a.runs == b.runs.normalized()
        }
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

    @Test func literalLinesAndTables() {
        let table = "a | b\n--- | ---"
        for source in [table, table + "\n1 | 2", "| a | b |\n|---|---|\n| 1 | 2 |"] {
            let blocks = MarkdownCodec.parse(source)
            #expect(blocks.map(\.plainText) == [source])
            #expect(MarkdownCodec.render(blocks) == source)
            check(blocks)
        }
        for type in [BlockType.paragraph, .bullet, .quote, .heading2, .todo, .toggle] {
            let props = BlockProps(checked: type == .todo ? false : nil)
            for text in ["a\n* b", "a\n* * *", table, "before\n" + table, "\\", "a\\\nb", "\\<br>", "</summary>"] {
                check([Block(type, text, props: props)])
            }
        }
    }

    @Test func lineEndings() {
        for type in [BlockType.paragraph, .heading2, .quote, .todo, .bullet, .toggle, .code] {
            let source = MarkdownCodec.render([Block(type, "a\r\nb\rc")])
            #expect(MarkdownCodec.parse(source).map(\.plainText) == ["a\nb\nc"])
        }
        #expect(MarkdownCodec.parse("a | b\r\n--- | ---").map(\.plainText) == ["a | b\n--- | ---"])
    }

    @Test func emptyListItems() {
        for type in [BlockType.bullet, .numbered, .todo] {
            let props = BlockProps(checked: type == .todo ? true : nil)
            for child in [BlockType.heading2, .quote, .divider, .paragraph, .bullet, .numbered, .code, .toggle] {
                check([Block(type, "", props: props), Block(child, child == .divider ? "" : "child", depth: 1)])
            }
            for child in [BlockType.bullet, .numbered] {
                check([Block(type, "é", props: props), Block(child, "", depth: 1)])
            }
        }
    }

    @Test func nestedTablesAndToggles() {
        for parent in [BlockType.bullet, .numbered, .todo, .toggle] {
            let props = BlockProps(checked: parent == .todo ? true : nil)
            for text in ["a | b\n--- | ---", "| a | b |\n|---|---|\n| **b** | z |"] {
                check([Block(parent, "parent", props: props), Block(.paragraph, text, depth: 1)])
            }
            check([Block(parent, "", props: props), Block(depth: 1)])
        }
        for text in ["\\", "\\\\", "a\\\nb", "a\\\\\nb", "a\\<br>", "a</summary>b", "a\\</summary>b", "<br>", "1. name"] {
            check([Block(.toggle, text), Block(.paragraph, "inside", depth: 1)])
            check([Block(type: .toggle, runs: [TextRun(text, marks: .code)])])
        }
    }

    @Test func taskStateComesFromTheBox() {
        for marker in ["-", "*", "+", "1.", "1)"] {
            for (box, example) in [(" ", "x"), (" ", "X"), ("x", " "), ("X", " ")] {
                let literal = "[\(example)]"
                for label in ["Type `\(literal)` to finish", "See \(literal)(https://example.org)", "Write \(literal) here"] {
                    let expected = MarkdownCodec.parse(label).first?.runs
                    let line = "\(marker) [\(box)] \(label)"
                    for prefix in ["", "> ", "- parent\n    ", "> - parent\n>     "] {
                        let source = prefix + line
                        let blocks = MarkdownCodec.parse(source)
                        #expect(blocks.last?.type == .todo, "\(source)")
                        #expect(blocks.last?.props.checked == (box != " "), "\(source)")
                        #expect(blocks.last?.runs == expected, "\(source)")
                        check(blocks)
                    }
                }
            }
        }
        let nested = MarkdownCodec.parse("- parent\n\n    10) [ ] Type `[x]` to finish")
        #expect(nested.last?.depth == 1 && nested.last?.props.checked == false)
        check([Block(type: .todo, runs: [TextRun("&&amp;[x] ", marks: [.code, .bold, .italic])],
                     props: BlockProps(checked: false))])
    }

    @Test func proseAndMarkedSpaces() {
        for text in ["2 * 3 * 4", "R&D, 2 < 3, snake_case_name", "Type `[x]` to finish", "東京 * 2", "x\t*\ty"] {
            let blocks = MarkdownCodec.parse(text)
            #expect(MarkdownCodec.render(blocks) == text)
        }
        for text in [" * y", "x * ", "x\n* y", "x *\ny", "\n * y", "x * \ny"] {
            let blocks = [Block(type: .heading1, runs: [TextRun(text, marks: .italic)])]
            check(blocks)
        }
    }

    @Test func markedLineStarts() {
        let types: [BlockType] = [.paragraph, .heading1, .heading2, .heading3, .quote, .bullet, .numbered, .todo, .toggle]
        for type in types {
            let props = BlockProps(checked: type == .todo ? false : nil)
            for bits in 0..<16 {
                for marker in ["*", "_", "~", "+", "-", "1."] {
                    let run = TextRun("\n\(marker) y", marks: Marks(rawValue: bits))
                    check([Block(type: type, runs: [run], props: props)])
                }
            }
        }
    }

    // SplitMix64 with the review probe's draw order. Each seed visits 1,500 short documents.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    @Test(arguments: 1...6) func auditDocuments(seed: Int) {
        var random = Generator(state: UInt64(seed))
        let types: [BlockType] = [.paragraph, .heading1, .heading3, .bullet, .numbered, .todo, .quote, .code, .divider, .toggle]
        let words = ["river", "a", "2", "*", "_x_", "`", "a b", "[l]", "<b>", "&amp;", "-", "1. q", "#",
                     "> ", "|", "~~", "\n", " ", "é", "👩🏽‍🚀", "!", "(c)", "\n- y", "\n\n", "::", "https://x.y/a_b",
                     "[x] ", "[X] ", "[ ] ", "\n* y", "**", "__", "``", "```", "~~~", "---", "\t", "\u{a0}", "東京",
                     "<details>", "</details>", "<!-- x -->", "<https://a.b>", "](", "![", "\\"]
        for i in 0..<1500 {
            var blocks: [Block] = []
            var maxDepth = 0
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                let type = types.randomElement(using: &random)!
                let depth = Int.random(in: 0...maxDepth, using: &random)
                var runs: [TextRun] = []
                if type != .divider {
                    for _ in 0..<Int.random(in: 0...3, using: &random) {
                        let marks = type == .code ? Marks() : Marks(rawValue: Int.random(in: 0...15, using: &random))
                        let word = (0..<Int.random(in: 1...2, using: &random)).map { _ in words.randomElement(using: &random)! }.joined()
                        runs.append(TextRun(word, marks: Bool.random(using: &random) ? marks : []))
                    }
                }
                let props = BlockProps(checked: type == .todo ? Bool.random(using: &random) : nil)
                blocks.append(Block(type: type, depth: depth, runs: runs.normalized(), props: props))
                maxDepth = [.bullet, .numbered, .todo, .toggle].contains(type) ? depth + 1 : depth
            }
            let markdown = MarkdownCodec.render(blocks)
            let parsed = MarkdownCodec.parse(markdown)
            guard sameBlocks(parsed, blocks) else {
                Issue.record("Document \(i), Markdown \(markdown.debugDescription) gave \(parsed) for \(blocks)")
                return
            }
        }
    }
}
