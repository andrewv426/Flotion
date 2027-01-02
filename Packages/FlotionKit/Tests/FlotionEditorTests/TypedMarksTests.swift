import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct TypedMarksTests {
    @Test func adjacentEastAsianText() {
        let cases: [(String, String, String, Marks)] = [
            ("日本", "**太字**", "です", .bold), ("用", "*斜体*", "字", .italic), ("あ", "~~取消~~", "ア", .strike),
            ("コー", "`code`", "です", .code), ("新", "[地図](https://example.org)", "へ", []),
            ("Ａ", "**全角**", "９", .bold), ("가", "**굵게**", "는", .bold), ("𠮷", "**名**", "前", .bold)
        ]
        for (left, syntax, right, marks) in cases {
            let line = left + syntax + right
            let typed = MarkdownCodec.typedInline(in: line, caret: (left + syntax).utf16.count)
            #expect(typed?.marks == marks, "typed \(line)")
            let pasted = MarkdownCodec.pastedMarkdown(line)?.first?.runs
            #expect(pasted?.count == 3 && pasted?[1].marks == marks, "pasted \(line)")
            if marks.isEmpty {
                #expect(typed?.link == "https://example.org")
                #expect(pasted?.dropFirst().first?.link == typed?.link)
            }
        }
        for word in ["a", "я", "α", "3"] {
            let line = word + "**bold**" + word
            #expect(MarkdownCodec.typedInline(in: line, caret: (word + "**bold**").utf16.count) == nil)
            #expect(MarkdownCodec.pastedMarkdown(line) == nil)
        }
    }

    @Test func boundaries() {
        for source in ["snake_case_name", "2*3*4", "word*inside*", "path/**file**", "a`code`", "**bold*", "_ word_",
                       "**word **", "****", "~~ ~~", "~~~", "[](/)", "[label ](https://example.org)", "handlers[name](event)",
                       "[name](javascript:alert)", "\\*word*", "word~~strike~~", "~~strike~", "a[text](https://example.org)"] {
            #expect(MarkdownCodec.typedInline(in: source, caret: source.utf16.count) == nil, "Literal: \(source)")
        }
        #expect(MarkdownCodec.typedInline(in: "*word*tail", caret: 6) == nil)
        #expect(MarkdownCodec.typedInline(in: "_word_", caret: 6)?.marks == .italic)
        #expect(MarkdownCodec.pastedMarkdown("_word_") == nil)
    }

    @Test func preserveRunsAndCaret() {
        let url = "https://example.org/日本"
        let first = "🌳\nTurn "
        let inside = [TextRun("東", marks: .italic, link: url), TextRun(" and "), TextRun("西", marks: .code)]
        let raw = [TextRun(first + "**")] + inside + [TextRun("**. End")]
        let row = Block(runs: raw)
        let state = EditorState(pageID: "p", blocks: [row])
        let caret = first.utf16.count + inside.utf16Count + 4
        state.focus = Focus(blockID: row.id, offset: caret)
        #expect(state.convertTypedInline(in: row.id, at: caret))
        #expect(state.focus == Focus(blockID: row.id, offset: caret - 4))
        #expect(state.blocks[0].runs == [TextRun(first), TextRun("東", marks: [.bold, .italic], link: url),
                                         TextRun(" and ", marks: .bold), TextRun("西", marks: [.bold, .code]), TextRun(". End")])
        state.undo()
        #expect(state.blocks[0].runs == raw)
        #expect(state.focus?.offset == caret)
        state.redo()
        #expect(state.focus?.offset == caret - 4)
    }

    @Test func reversedCaseSelection() {
        var rows = [Block(.paragraph, "start"), Block(.code, "code"), Block(runs: [TextRun("straße!", marks: .bold)])]
        for i in rows.indices { rows[i].position = Double(i + 1) * 1024 }
        let state = EditorState(pageID: "p", blocks: rows)
        state.select(from: TextPoint(blockID: rows[2].id, offset: 6), to: TextPoint(blockID: rows[0].id, offset: 1))
        let selection = state.selection
        state.changeCase { $0.uppercased() }
        #expect(state.blocks.map(\.plainText) == ["sTART", "code", "STRASSE!"])
        #expect(state.blocks[2].runs == [TextRun("STRASSE!", marks: .bold)])
        #expect(state.selection?.anchor.offset == 7)
        #expect(state.selection?.end == selection?.end)
        state.undo()
        #expect(state.selection == selection && state.blocks == rows)
    }
}
