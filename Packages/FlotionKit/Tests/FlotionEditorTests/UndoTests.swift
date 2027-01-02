import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct UndoTests {
    @Test func backspaceAtPageStartKeepsRedo() {
        let row = Block(.paragraph, "")
        let editor = EditorState(pageID: "p", blocks: [row])
        editor.setRuns([TextRun("x")], for: row.id, caret: 1)
        editor.undo()
        editor.deleteBackwardAtStart(row.id)
        #expect(editor.canRedo)
        #expect(!editor.canUndo)
        editor.redo()
        #expect(editor.blocks[0].plainText == "x")
    }

    @Test(arguments: ["# ", "- ", "[] ", ">> ", "```", "---"])
    func shortcutKeepsTheLiteralPrefix(_ prefix: String) {
        let row = Block(.paragraph, "")
        let editor = EditorState(pageID: "p", blocks: [row])
        for length in 1...prefix.count {
            editor.setRuns([TextRun(String(prefix.prefix(length)))], for: row.id, caret: length)
        }
        let converted = editor.blocks
        editor.undo()
        #expect(editor.blocks.map(\.plainText) == [prefix])
        #expect(editor.focus == Focus(blockID: row.id, offset: prefix.count))
        editor.redo()
        #expect(editor.blocks == converted)
        editor.undo()
        editor.undo()
        #expect(editor.blocks == [row])
    }

    @Test func typingAfterMovingTheCaretStartsANewStep() {
        let row = Block(.paragraph, "abcd")
        let editor = EditorState(pageID: "p", blocks: [row])
        editor.setRuns([TextRun("abcdX")], for: row.id, caret: 5)
        editor.focus = Focus(blockID: row.id, offset: 1)
        editor.setRuns([TextRun("aYbcdX")], for: row.id, caret: 2)
        editor.undo()
        #expect(editor.blocks[0].plainText == "abcdX")
        #expect(editor.focus == Focus(blockID: row.id, offset: 1))
    }

    @Test func pastingOneCharacterAndFormattingBothStaySeparate() {
        let row = Block(.paragraph, "")
        let editor = EditorState(pageID: "p", blocks: [row])
        editor.setRuns([TextRun("#")], for: row.id, caret: 1)
        editor.setRuns([TextRun("# ")], for: row.id, caret: 2, edit: .paste)
        editor.setRuns([TextRun("# ", marks: .bold)], for: row.id, caret: 2, edit: .formatting)
        #expect(editor.blocks[0].type == .paragraph)
        editor.undo()
        #expect(editor.blocks[0].runs == [TextRun("# ")])
        editor.undo()
        #expect(editor.blocks[0].runs == [TextRun("#")])
    }

    @Test func undoStopsAtAJoinRewrittenOutside() {
        let a = Block(type: .paragraph, position: 1024, runs: [TextRun("A")])
        let c = Block(type: .paragraph, position: 2048, runs: [TextRun("C")])
        let editor = EditorState(pageID: "p", blocks: [a, c])
        editor.setRuns([TextRun("C!")], for: c.id, caret: 2)
        editor.deleteBackwardAtStart(c.id)
        _ = editor.takePendingChanges()
        var fresh = editor.blocks
        fresh[0].runs = [TextRun("AC! outside")]
        editor.applyRemote(fresh)
        editor.undo()
        #expect(editor.blocks.map(\.plainText) == ["AC! outside"])
        #expect(!editor.hasPendingChanges)
    }

    @Test func undoStopsAtASplitWhoseTailChangedOutside() {
        let a = Block(type: .paragraph, position: 1024, runs: [TextRun("AC")])
        let editor = EditorState(pageID: "p", blocks: [a])
        editor.setRuns([TextRun("AC!")], for: a.id, caret: 3)
        editor.split(a.id, at: 1)
        _ = editor.takePendingChanges()
        var fresh = editor.blocks
        fresh[1].runs = [TextRun("C! outside")]
        editor.applyRemote(fresh)
        editor.undo()
        #expect(editor.blocks.map(\.plainText) == ["A", "C! outside"])
        #expect(!editor.hasPendingChanges)
    }

    @Test func redoKeepsOnlyTheStepsBeforeAConflictingJoin() {
        let a = Block(type: .paragraph, position: 1024, runs: [TextRun("A")])
        let c = Block(type: .paragraph, position: 2048, runs: [TextRun("C")])
        let other = Block(type: .paragraph, position: 3072)
        let editor = EditorState(pageID: "p", blocks: [a, c, other])
        editor.setRuns([TextRun("safe")], for: other.id, caret: 4)
        editor.deleteBackwardAtStart(c.id)
        editor.setRuns([TextRun("AC!")], for: a.id, caret: 3)
        for _ in 0..<3 { editor.undo() }
        _ = editor.takePendingChanges()
        var fresh = editor.blocks
        fresh[1].runs = [TextRun("C outside")]
        editor.applyRemote(fresh)
        editor.redo()
        #expect(!editor.canRedo)
        editor.redo()
        #expect(editor.blocks.map(\.plainText) == ["A", "C outside", "safe"])
    }

    @Test func undoKeepsTheStepsAfterAConcurrentRewrite() {
        let first = Block(type: .paragraph, position: 1024)
        let second = Block(type: .paragraph, position: 2048)
        let editor = EditorState(pageID: "p", blocks: [first, second])
        editor.setRuns([TextRun("local")], for: second.id, caret: 5)
        editor.setRuns([TextRun("keep")], for: first.id, caret: 4)
        _ = editor.takePendingChanges()
        var fresh = editor.blocks
        fresh[1].runs = [TextRun("outside")]
        editor.applyRemote(fresh)
        editor.undo()
        #expect(editor.blocks.map(\.plainText) == ["", "outside"])
        #expect(editor.takePendingChanges().upserts == [first])
        #expect(!editor.canUndo)
    }

    @Test func externalInsertSurvivesUndoAndRedoOfASplit() {
        let row = Block(type: .paragraph, position: 1024, runs: [TextRun("ab")])
        let editor = EditorState(pageID: "p", blocks: [row])
        editor.split(row.id, at: 1)
        let split = editor.blocks
        _ = editor.takePendingChanges()
        let extra = Block(type: .paragraph, position: 512, runs: [TextRun("external")])
        editor.applyRemote([extra] + split)
        editor.undo()
        #expect(editor.blocks == [extra, row])
        let pending = editor.takePendingChanges()
        #expect(pending.upserts == [row])
        #expect(pending.deletes == [split[1].id])
        editor.redo()
        #expect(editor.blocks == [extra] + split)
    }

    @Test func remoteChangesPreserveRedoOnAnotherRow() {
        let first = Block(type: .paragraph, position: 1024)
        let second = Block(type: .paragraph, position: 2048)
        let editor = EditorState(pageID: "p", blocks: [first, second])
        editor.setRuns([TextRun("mine")], for: first.id, caret: 4)
        editor.undo()
        var remote = editor.blocks
        remote[1].runs = [TextRun("theirs")]
        editor.applyRemote(remote)
        editor.redo()
        #expect(editor.blocks.map(\.plainText) == ["mine", "theirs"])
    }

    @Test(arguments: [BlockType.divider, .pageLink, .diagram])
    func backspaceBelowStaticRowKeepsATypingTarget(_ type: BlockType) {
        let line = Block(.paragraph, "")
        let editor = EditorState(pageID: "p", blocks: [Block(type: type), line])
        editor.deleteBackwardAtStart(line.id)
        #expect(editor.blocks.contains { $0.type.hasText && $0.id == editor.focus?.blockID })
    }
}
