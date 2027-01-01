import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct UndoRoundTripTests {
    @Test func undoThenRedoRestoresBlocksAndSelection() {
        var seed: UInt64 = 0xb10c
        func pick(_ count: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % count
        }
        let types = BlockType.allCases.filter(\.hasText)
        for trial in 0..<500 {
            var rows = [Block]()
            for i in 0..<(2 + pick(8)) {
                let depth = pick(min(6, (rows.last?.depth ?? -1) + 1) + 1)
                rows.append(Block(id: "b\(i)", pageID: "p", type: types[pick(types.count)], depth: depth,
                                  position: Double(i + 1) * 1024, runs: [TextRun(String(UnicodeScalar(i + 65)!))]))
            }
            let editor = EditorState(pageID: "p", blocks: rows)
            for step in 0..<30 {
                let before = editor.blocks
                let hidden = before.hiddenIndexes
                let visible = before.indices.filter { !hidden.contains($0) }
                let i = visible[pick(visible.count)]
                let block = before[i]
                let offset = pick(block.runs.utf16Count + 1)
                let action = pick(11)
                var selection = Focus(blockID: block.id, offset: offset)
                editor.focus = selection
                switch action {
                case 0 where block.type != .code: editor.split(block.id, at: offset)
                case 1 where !(block.type == .toggle && block.runs.isEmpty && !before.contents(at: i).isEmpty):
                    selection.offset = 0
                    editor.focus = selection
                    editor.deleteBackwardAtStart(block.id)
                case 2: editor.indent(block.id)
                case 3: editor.outdent(block.id)
                case 4: editor.move(from: i, to: pick(before.count + 1))
                case 5: editor.setType(types[pick(types.count)], for: block.id)
                case 6 where block.type == .todo: editor.toggleChecked(block.id)
                case 7: editor.delete(block.id)
                case 8: editor.insertBlock(Block(.paragraph, "Z"), after: block.id)
                case 9: editor.focusEnd()
                default:
                    let parts = block.runs.splitUTF16(at: offset)
                    editor.setRuns((parts.head + [TextRun("x")] + parts.tail).normalized(), for: block.id, caret: offset + 1)
                }
                let after = editor.blocks
                let focus = editor.focus
                if before != after {
                    editor.undo()
                    #expect(editor.blocks == before && editor.focus == selection, "undo trial \(trial), step \(step)")
                    editor.redo()
                    #expect(editor.blocks == after && editor.focus == focus, "redo trial \(trial), step \(step)")
                }
                //the audit stops each trial when it leaves the supported nesting range
                if after.indices.contains(where: { after[$0].depth > min(6, $0 == 0 ? 0 : after[$0 - 1].depth + 1) }) { break }
            }
        }
    }
}
