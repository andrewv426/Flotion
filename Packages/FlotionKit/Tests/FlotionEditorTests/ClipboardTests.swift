import FlotionCore
import FlotionEditor
import Foundation
import Testing

@MainActor @Suite struct ClipboardTests {
    @Test func nestedListsInsideListsAndItems() throws {
        let bullets = "<ul><li><p>A</p></li><ul><li><p>B</p></li></ul></ul><p>After</p>"
        #expect(HTMLPaste.blocks(bullets, hasPlainText: true)?.map(\.depth) == [0, 1, 0])

        let docs = """
            <!DOCTYPE html><html><head><meta charset="utf-8"></head><body>
            <b id="docs-internal-guid-6aef73a0-1234-4567-89ab-0123456789ab" style="font-weight:normal">
            <ul><li><p><span>A</span></p></li>
                <ol><li><p>B</p></li>
                    <ul><li data-checked="true"><p>C</p></li></ul>
                    <li><p>D</p></li></ol>
                <li><p>E</p></li></ul>
            <p>After</p></b></body></html>
            """
        let insideItems = """
            <ul><li><p>A</p>
                <ol><li><p>B</p>
                    <ul><li data-checked="true"><p>C</p></li></ul></li>
                    <li><p>D</p></li></ol></li>
                <li><p>E</p></li></ul>
            <p>After</p>
            """
        for html in [docs, insideItems] {
            let blocks = try #require(HTMLPaste.blocks(html, hasPlainText: true))
            try #require(blocks.map(\.plainText) == ["A", "B", "C", "D", "E", "After"])
            #expect(blocks.map(\.depth) == [0, 1, 2, 1, 0, 0])
            #expect(blocks.map(\.type) == [.bullet, .numbered, .todo, .numbered, .bullet, .paragraph])
            #expect(blocks[2].props.checked == true)
            let state = EditorState(pageID: "p", blocks: blocks)
            #expect(state.listNumber(at: 3) == 2)
        }
    }

    @Test func nestedWebBlocksKeepListNumbering() throws {
        let children = [
            ("<pre><code>x\ny</code></pre>", "```\n   x\n   y\n   ```"),
            ("<blockquote><p>Quote</p></blockquote>", "> Quote"),
            ("<h2>Title</h2>", "## Title"),
        ]
        for (html, markdown) in children {
            let source = "<ol><li><p>One</p>\(html)</li><li>Two</li></ol>"
            let pasted = try #require(HTMLPaste.blocks(source, hasPlainText: true))
            let expected = MarkdownCodec.parse("1. One\n\n   \(markdown)\n\n2. Two")
            #expect(pasted.map(\.type) == expected.map(\.type))
            #expect(pasted.map(\.depth) == expected.map(\.depth))
            #expect(pasted.map(\.plainText) == expected.map(\.plainText))
            let state = EditorState(pageID: "p", blocks: pasted)
            #expect(state.listNumber(at: pasted.count - 1) == 2)
        }
    }

    @Test func markdownSignals() {
        let markdown = [
            "[local](./file)", "[section](#intro)", "[file](a.txt)", "[mail](mailto:t@example.org)", "[app](note:item)",
            "# Heading", "## Two", "### Three", "#### Four", "##### Five", "###### Six",
            "intro\n\n# Heading\n\ntext", "## Heading\ntext", "- a\n- b", "* a\n* b", "+ a\n+ b", "1. a\n2. b",
            "2. a\n3. b", "- [x] done", "- [ ] todo", "> quoted", "```swift\nx\n```",
            "~~~\nx\n~~~", "[map](https://example.org)", "a | b\n--- | ---\n1 | 2",
            "**bold**", "__two words__", "*word*", "_two words_", "~~done~~", "a **東京** b",
            "**first**\nsecond", "> first\n> second", "- **first**\n  second",
        ]
        let plain = [
            "intro\n# Heading", "# install deps\nnpm install\n# run\nnpm start", "import os\n# read the file\nx = open(p)",
            "__bold__", "def __init__(self):", "see __init__.py", "Use _private_ here", "handlers[name](event)",
            "a[i](b) + c", "(see [1](2))", "[name](event)", "x[a](b.js)", "_[a](b.js)", ")[a](b.js)",
            "][a](b.js)", "9[a](b.js)", "* \n* ", "Run `npm i` first.",
            "hello", "a\nb", "a\n\nb", "snake_case_name", "2 * 3 * 4", "2*3*4", "#hashtag", ">> file",
            "$ cmd -x", "echo $HOME | grep -E 'a*b'", "a,b,\"c,d\"", "a,b\n1,2", "https://x.test/a_b_c",
            "/tmp/a_b_c", "src/**/test.swift", "/tmp/*foo*/bar", "1. hello", "- option", "before\n- option\nafter",
            "before\n1. item\nafter", "2. Run the tests", "one - two", "one 1. two", "---", "```", "```swift\nx",
            "~~~~\nx\n~~~", "**open", "** bold **", "a*b*c", "a**b**c", "\\*word\\*", "**!**", "echo **",
            "`command`", "![alt](img.png)", "[missing](url", "[] item", "<b>html</b>", ">>", "  >file",
        ]
        for text in markdown { #expect(MarkdownCodec.pastedMarkdown(text) != nil, "Markdown \(text.debugDescription)") }
        for text in plain { #expect(MarkdownCodec.pastedMarkdown(text) == nil, "plain \(text.debugDescription)") }
    }

    @Test func codeStaysLiteral() {
        let samples = [
            "Python": "\"\"\"Example.\"\"\"\nimport os\n# Read the file\nx = open(p)",
            "Shell": "#!/bin/bash\n# install deps\nnpm install\n# run\nnpm start",
            "Makefile": "build:\n\t@echo building\n\tmake all",
            "C header": "#ifndef FILE_H\n#define FILE_H\nint sum(int, int);\n#endif",
            "Environment": "API_URL=https://example.org\n# token\nTOKEN=example",
            "SQL": "-- query\nSELECT * FROM users WHERE id = 1;",
            "LaTeX": "\\begin{equation}\nx_i = \\frac{a}{b}\n\\end{equation}",
            "Diff": "--- a/file\n+++ b/file\n@@ -1 +1 @@\n-old\n+new",
            "Stack trace": "Traceback (most recent call last):\n  File \"main.py\", line 2\nValueError: invalid",
            "Crontab": "0 * * * * /bin/run\n*/5 * * * * /bin/check",
            "Swift": "let values = [Int](repeating: 0, count: n)",
            "Regex": #"^[a-z_]+(\d+)$"#,
            "CSV": "name,note\n\"Smith, Ada\",\"quoted \"\"text\"\"\"",
        ]
        for (language, source) in samples { #expect(MarkdownCodec.pastedMarkdown(source) == nil, "\(language)") }
        let mixed = MarkdownCodec.pastedMarkdown("# Title\ntext\n\n- first\n- second")
        #expect(mixed?.first?.type == .heading1)
    }

    @Test func emptyStyledRowsKeepPlainFirstPiece() {
        for type in [BlockType.bullet, .numbered, .todo, .quote] {
            for paste in [false, true] {
                let block = Block(type: type, props: type == .todo ? BlockProps(checked: true) : BlockProps())
                let state = EditorState(pageID: "p", blocks: [block])
                state.replaceText(in: block.id, range: 0..<0, with: [Block(.paragraph, "a"), Block(.paragraph, "b")], pasting: paste)
                #expect(state.blocks.map(\.type) == [paste ? type : .paragraph, .paragraph])
                #expect(state.blocks.first?.props.checked == (paste ? block.props.checked : nil))
            }
        }
    }

    @Test func structureAndBreaks() throws {
        let note = try #require(MarkdownCodec.pastedMarkdown("#### Four\n##### Five\n###### Six\n\n**first**\nsecond\n\n> a\n> b\n\n- one\n  two\n- three"))
        #expect(note.map(\.type) == [.heading3, .heading3, .heading3, .paragraph, .quote, .bullet, .bullet])
        #expect(note.map(\.plainText) == ["Four", "Five", "Six", "first\nsecond", "a\nb", "one\ntwo", "three"])
        let steps = try #require(MarkdownCodec.pastedMarkdown("1. Start\n\n```\nswift test\n```\n\n2. **Run** `it` [here](https://example.org)\n    - sub\n3. Finish"))
        #expect(steps.map(\.type) == [.numbered, .code, .paragraph, .bullet, .paragraph])
        #expect(steps.map(\.depth) == [0, 0, 0, 1, 0])
        #expect(steps.map(\.plainText) == ["Start", "swift test", "2. Run it here", "sub", "3. Finish"])
        #expect(steps[2].runs.contains(TextRun("Run", marks: .bold)))
        #expect(steps[2].runs.contains(TextRun("it", marks: .code)))
        #expect(steps[2].runs.last?.link == "https://example.org")
    }

    @Test func continuingList() throws {
        #expect(MarkdownCodec.pastedMarkdown("2. Two", startingAt: 2)?.first?.type == .numbered)
        let steps = try #require(MarkdownCodec.pastedMarkdown("2. Two\n3. Three", startingAt: 2))
        #expect(steps.map(\.type) == [.numbered, .numbered])
        #expect(steps.map(\.plainText) == ["Two", "Three"])
        let start = Block(type: .numbered, position: 1, runs: [TextRun("One")])
        let next = Block(position: 2)
        let state = EditorState(pageID: "p", blocks: [start, next])
        state.replaceText(in: next.id, range: 0..<0, with: steps)
        #expect(state.listNumber(at: 2) == 3)
    }

    @Test func plainLineEndingsAndBlankLines() {
        for separator in ["\n\n", "\r\n\r\n", "\r\r", "\n \t\n"] {
            let blocks = Block.pastedParagraphs("a\r\nb" + separator + "c\n", marks: .bold, link: nil)
            #expect(blocks?.map(\.plainText) == ["a\r\nb", "c\n"])
            #expect(blocks?.last?.runs == [TextRun("c\n", marks: .bold)])
        }
    }

    @Test func manyRowsKeepOrder() {
        let start = Block(type: .bullet, position: 1)
        let current = Block(type: .bullet, depth: 1, position: 2, runs: [TextRun("A")])
        let end = Block(position: 3)
        let state = EditorState(pageID: "p", blocks: [start, current, end])
        let rows = (1...100).map { Block(.bullet, "item \($0)") }
        state.replaceText(in: current.id, range: 1..<1, with: rows)
        #expect(state.blocks.count == 102)
        #expect(state.blocks[1].plainText == "Aitem 1")
        #expect(state.blocks[1...100].allSatisfy { $0.depth == 1 })
        #expect(zip(state.blocks, state.blocks.dropFirst()).allSatisfy { $0.position < $1.position })
        state.undo()
        #expect(state.blocks == [start, current, end])
        state.redo()
        #expect(state.blocks[100].plainText == "item 100")
    }

    @Test func copiedSlice() {
        let link = TextRun("go", marks: .italic, link: "https://example.org")
        let blocks = [Block(.paragraph, "ignored"), Block(type: .bullet, depth: 1, runs: [TextRun("🌱"), link]),
                      Block(.todo, "pack", depth: 2, props: BlockProps(checked: true)), Block(.quote, "last")]
        let part = blocks[1...].copiedBlocks(from: 2, to: 2)
        #expect(part.map(\.plainText) == ["go", "pack", "la"])
        #expect(part.map(\.type) == [.paragraph, .todo, .paragraph])
        #expect(part.map(\.depth) == [0, 1, 0])
        #expect(part[0].runs == [link])
        #expect(part[1].props.checked == true)
        #expect(Set(part.map(\.id)).isDisjoint(with: blocks.map(\.id)))
    }

    @Test func togglesAndSelection() {
        for closed in [false, true] {
            let toggle = Block(type: .toggle, position: 1, runs: [TextRun("A"), TextRun("🌱"), TextRun("B", marks: .bold)],
                               props: BlockProps(collapsed: closed ? true : nil))
            let child = Block(depth: 1, position: 2, runs: [TextRun("child")])
            let state = EditorState(pageID: "p", blocks: [toggle, child])
            state.replaceText(in: toggle.id, range: 1..<3, with: [Block(.paragraph, "x"), Block(.bullet, "y")], pasting: true)
            #expect(state.blocks.map(\.plainText) == (closed ? ["Ax", "child", "yB"] : ["Ax", "yB", "child"]))
            #expect(state.blocks.map(\.depth) == (closed ? [0, 1, 0] : [0, 1, 1]))
            #expect(state.blocks[0].props.collapsed == toggle.props.collapsed)
            let end = state.blocks[closed ? 2 : 1]
            #expect(end.runs == [TextRun("y"), TextRun("B", marks: .bold)])
            #expect(state.focus == Focus(blockID: end.id, offset: 1))
            let after = state.blocks
            state.undo()
            #expect(state.blocks == [toggle, child])
            #expect(state.focus == Focus(blockID: toggle.id, offset: 1, length: 2))
            state.redo()
            #expect(state.blocks == after)
        }
    }

    @Test func dividerAndDepth() {
        let line = Block(.paragraph, "leftRIGHT")
        let state = EditorState(pageID: "p", blocks: [line])
        state.replaceText(in: line.id, range: 4..<4, with: [Block(type: .divider)])
        #expect(state.blocks.map(\.type) == [.paragraph, .divider, .paragraph])
        #expect(state.blocks.map(\.plainText) == ["left", "", "RIGHT"])
        #expect(state.focus == Focus(blockID: state.blocks.last!.id, offset: 0))
        state.undo()
        state.replaceText(in: line.id, range: 0..<9, with: [Block(.bullet, "a"), Block(.bullet, "b", depth: 12), Block(type: .divider)])
        #expect(state.blocks.map(\.depth) == [0, 1, 0, 0])
        #expect(state.focus == Focus(blockID: state.blocks.last!.id, offset: 0))
    }
}
