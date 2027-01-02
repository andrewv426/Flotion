import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct HiddenTextTests {
    @Test func dividerUsesFollowingTextWhenAvailable() {
        let line = Block(.paragraph, "")
        let next = Block(.paragraph, "tail")
        let editor = EditorState(pageID: "p", blocks: [line, next])
        editor.setType(.divider, for: line.id)
        #expect(editor.blocks.map(\.type) == [.divider, .paragraph])
        #expect(editor.focus == Focus(blockID: next.id, offset: 0))
    }

    @Test(arguments: [BlockType.divider, .pageLink, .diagram])
    func staticRowsRejectText(_ type: BlockType) {
        let block = Block(type: type)
        let editor = EditorState(pageID: "p", blocks: [block])
        editor.setRuns([TextRun("secret")], for: block.id, caret: 6)
        editor.replaceText(in: block.id, range: 0..<0, with: [Block(.paragraph, "hidden")])
        #expect(editor.blocks == [block])
        #expect(!editor.hasPendingChanges)
        #expect(!editor.canUndo)
    }
}
