import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct BlockKeysTests {
    private func page(_ rows: [Block]) -> EditorState {
        var rows = rows
        for i in rows.indices { rows[i].position = Double(i + 1) * 1024 }
        return EditorState(pageID: "p", blocks: rows)
    }

    @Test func completionStaysWithTheTask() {
        let task = Block(.todo, "Book train", props: BlockProps(checked: true))
        let editor = page([task])
        editor.split(task.id, at: 0)
        #expect(editor.blocks.map(\.props.checked) == [false, true])
        #expect(editor.blocks.map(\.plainText) == ["", "Book train"])
        editor.undo()
        #expect(editor.focus == Focus(blockID: task.id, offset: 0))
        editor.setType(.paragraph, for: task.id)
        editor.setType(.todo, for: task.id)
        #expect(editor.blocks.first?.props.checked == true)
    }

    @Test(arguments: [BlockType.bullet, .numbered, .todo])
    func movingAnItemCarriesItsDescendants(_ type: BlockType) {
        let parent = Block(type, "Route")
        let editor = page([Block(.paragraph, "Plan"), parent, Block(.bullet, "North", depth: 1),
                           Block(.paragraph, "Bridge", depth: 2), Block(type, "Weather")])
        let before = editor.blocks
        let caret = Focus(blockID: parent.id, offset: 3)
        editor.focus = caret
        editor.indent(parent.id)
        #expect(editor.blocks.map(\.depth) == [0, 1, 2, 3, 0])
        editor.outdent(parent.id)
        #expect(editor.blocks.map(\.depth) == [0, 0, 1, 2, 0])
        editor.move(from: 1, to: 3)
        #expect(editor.blocks.map(\.id) == before.map(\.id))
        editor.move(from: 1, to: 5)
        #expect(editor.blocks.map(\.plainText) == ["Plan", "Weather", "Route", "North", "Bridge"])
        editor.undo()
        #expect(editor.blocks.map(\.id) == before.map(\.id) && editor.focus == caret)
    }

    @Test func childrenMoveUpWhenTheirParentIsDeleted() {
        let parent = Block(.bullet, "Day one")
        let editor = page([parent, Block(.todo, "Lunch", depth: 1), Block(.bullet, "Soup", depth: 2)])
        let before = editor.blocks
        editor.delete(parent.id)
        #expect(editor.blocks.map(\.depth) == [0, 1])
        editor.undo()
        #expect(editor.blocks == before)
    }

    @Test func deepestToggleCannotMakeLevelSeven() {
        let rows = (0...6).map { Block(.toggle, "Row", depth: $0) }
        let editor = page(rows)
        editor.split(rows[6].id, at: 3)
        #expect(editor.blocks.last?.depth == 6)
    }

    @Test func endClickStaysOutsideTheLastToggle() {
        let toggle = Block(.toggle, "Later", props: BlockProps(collapsed: true))
        let editor = page([toggle, Block(.paragraph, "", depth: 1)])
        let last = editor.focusEnd()
        #expect(editor.blocks.first?.props.collapsed == true && editor.blocks.last?.depth == 0)
        #expect(editor.focusEnd() == last && editor.blocks.count == 3)
    }

    @Test func splitAndOutsideInsertAtTheSamePosition() {
        let original = Block(.paragraph, "AB")
        let editor = page([original, Block(.paragraph, "D")])
        var outside = editor.blocks
        outside.insert(Block(type: .paragraph, position: 1536, runs: [TextRun("C")]), at: 1)
        editor.split(original.id, at: 1)
        editor.applyRemote(outside)
        let combined = editor.blocks
        #expect(zip(combined, combined.dropFirst()).allSatisfy { $0.position < $1.position })
        #expect(Set(combined.map(\.plainText)) == ["A", "B", "C", "D"])
        #expect(editor.takePendingChanges().upserts.count == 2)
        editor.undo()
        #expect(editor.blocks == outside)
        editor.redo()
        #expect(editor.blocks == combined)
    }
}
