import FlotionCore
import FlotionEditor
import Testing

@MainActor @Suite struct RangeHistoryTests {
    @Test func commandsAndOutsideChanges() throws {
        var seed: UInt64 = 0xb10c
        func pick(_ count: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % count
        }
        let types: [BlockType] = [.paragraph, .bullet, .todo, .quote, .heading2, .code]
        for trial in 0..<500 {
            var rows = [Block]()
            for i in 0..<(4 + pick(6)) {
                let depth = pick(min(6, (rows.last?.depth ?? -1) + 1) + 1)
                rows.append(Block(type: types[pick(types.count)], depth: depth, position: Double(i + 1) * 1024,
                                  runs: [TextRun("row\(i)", marks: pick(2) == 0 ? .bold : [])]))
            }
            let editor = EditorState(pageID: "p", blocks: rows)
            let first = pick(rows.count - 2)
            let last = first + 2 + pick(rows.count - first - 2)
            let start = TextPoint(blockID: rows[first].id, offset: pick(5))
            let end = TextPoint(blockID: rows[last].id, offset: pick(5))
            editor.select(from: trial.isMultiple(of: 2) ? start : end, to: trial.isMultiple(of: 2) ? end : start)
            let selection = editor.selection
            let text = rows.map(\.plainText).joined()
            let prefix = rows[..<first].map(\.plainText).joined() + rows[first].plainText.prefix(start.offset)
            let suffix = rows[last].plainText.dropFirst(end.offset) + rows[(last + 1)...].map(\.plainText).joined()
            var expected = text
            switch trial % 10 {
            case 0:
                editor.deleteSelection()
                expected = prefix + suffix
            case 1:
                editor.replaceSelection(with: [Block(.paragraph, "X")])
                expected = prefix + "X" + suffix
            case 2:
                editor.replaceSelection(with: [Block(.paragraph, "X"), Block(.bullet, "Y")])
                expected = prefix + "XY" + suffix
            case 3: editor.indentSelection()
            case 4: editor.outdentSelection()
            case 5: editor.setSelectionType(.heading1)
            default: editor.toggleSelectionMark([.bold, .italic, .code, .strike][trial % 10 - 6])
            }
            let after = editor.blocks
            let result = editor.selection
            try #require(after.map(\.plainText).joined() == expected, "text in trial \(trial)")
            try checkOrder(after)
            if after != rows {
                editor.undo()
                try #require(editor.blocks == rows && editor.selection == selection && !editor.canUndo, "undo in trial \(trial)")
                editor.redo()
                try #require(editor.blocks == after && editor.selection == result, "redo in trial \(trial)")
                editor.undo()
            }

            _ = editor.takePendingChanges()
            let index = [first, last, first + 1][trial % 3]
            var fresh = editor.blocks
            let id = fresh[index].id
            fresh[index].runs = [TextRun("outside")]
            editor.applyRemote(fresh)
            try #require(editor.selection == selection)
            editor.redo()
            try #require(editor.blocks.first { $0.id == id }?.plainText == "outside")
            try checkOrder(editor.blocks)
            editor.undo()
            try #require(editor.blocks.first { $0.id == id }?.plainText == "outside")
            try checkOrder(editor.blocks)
        }
    }

    private func checkOrder(_ rows: [Block]) throws {
        try #require(rows.first?.depth == 0)
        try #require(zip(rows, rows.dropFirst()).allSatisfy { a, b in
            a.position < b.position && (0...min(6, a.depth + 1)).contains(b.depth)
        })
    }
}
