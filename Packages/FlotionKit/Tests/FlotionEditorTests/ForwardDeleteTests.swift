import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct ForwardDeleteTests {
    @Test func joinPreservesMarksAndSelection() {
        let line = Block(type: .paragraph, position: 1024, runs: [TextRun("Café 🛶")])
        let next = Block(type: .bullet, position: 2048, runs: [TextRun("River", marks: .bold)])
        let editor = EditorState(pageID: "p", blocks: [line, next])
        let caret = Focus(blockID: line.id, offset: line.runs.utf16Count)
        editor.focus = caret
        editor.deleteForwardAtEnd(line.id)
        let joined = editor.blocks
        #expect(joined.count == 1 && joined[0].runs == line.runs + next.runs)
        #expect(editor.focus == caret)
        editor.undo()
        #expect(editor.blocks == [line, next] && editor.focus == caret && !editor.canUndo)
        editor.redo()
        #expect(editor.blocks == joined && editor.focus == caret)
    }

    @Test func joinBelowClosedToggleSkipsItsContents() {
        let title = Block(type: .toggle, position: 1024, runs: [TextRun("A")], props: BlockProps(collapsed: true))
        let hidden = Block(type: .paragraph, depth: 1, position: 2048, runs: [TextRun("B")])
        let next = Block(type: .paragraph, position: 3072, runs: [TextRun("C")])
        let editor = EditorState(pageID: "p", blocks: [title, hidden, next])
        editor.deleteForwardAtEnd(title.id)
        #expect(editor.blocks.map(\.plainText) == ["AC", "B"])
        #expect(editor.blocks[1] == hidden && editor.blocks[0].props.collapsed == true)
        editor.undo()
        #expect(editor.blocks == [title, hidden, next])
    }
}
