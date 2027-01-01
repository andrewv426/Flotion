#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelfTest {
    static func checkBlockGaps(in window: NSWindow, check: (Bool, String) -> Void) {
        let editor = EditorController(), fresh = EditorController()
        for controller in [editor, fresh] {
            controller.scrollView.frame = NSRect(x: 0, y: 0, width: 540, height: 360)
            window.contentView?.addSubview(controller.scrollView)
        }
        defer {
            editor.scrollView.removeFromSuperview()
            fresh.scrollView.removeFromSuperview()
        }

        func show(_ blocks: [Block]) -> EditorState {
            var blocks = blocks
            for i in blocks.indices { blocks[i].position = Double(i + 1) * 1024 }
            let state = EditorState(pageID: "p", blocks: blocks)
            editor.show(state, title: "Field notes", editedAt: Date())
            editor.scrollView.layoutSubtreeIfNeeded()
            return state
        }
        func frame(_ row: Int, in controller: EditorController) -> NSRect {
            let table = controller.table
            table.scrollRowToVisible(row)
            table.layoutSubtreeIfNeeded()
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
            cell?.layoutSubtreeIfNeeded()
            let box: NSRect
            switch cell {
            case let cell as TitleCell: box = cell.editedLabel.frame
            case let cell as TextBlockCell: box = cell.backdrop.isHidden ? cell.blockTextView.frame : cell.backdrop.frame
            case let cell as StaticBlockCell: box = cell.line.isHidden ? cell.label.frame : cell.line.frame
            case let cell as DiagramBlockCell: box = cell.numberLabel.frame
            default: return .null
            }
            return box.offsetBy(dx: 0, dy: table.rect(ofRow: row).minY)
        }
        for type in BlockType.allCases {
            _ = show([Block(type, "Bend")])
            let gap = frame(1, in: editor).minY - frame(0, in: editor).maxY
            check(gap == 17, "Edited to \(type) is 17 pt, got \(gap)")
        }
        for (first, next, gap) in [(BlockType.heading1, BlockType.heading2, 10), (.heading1, .heading3, 10),
                                   (.heading2, .heading3, 10), (.paragraph, .bullet, 10), (.bullet, .paragraph, 10),
                                   (.heading1, .numbered, 7), (.heading2, .todo, 6), (.bullet, .bullet, 2),
                                   (.paragraph, .quote, 10), (.quote, .quote, 4), (.quote, .code, 10),
                                   (.code, .numbered, 10), (.divider, .todo, 10), (.quote, .diagram, 10)] {
            _ = show([Block(first, "River"), Block(next, "Bend")])
            let actual = frame(2, in: editor).minY - frame(1, in: editor).maxY
            check(actual == CGFloat(gap), "\(first) to \(next) is \(gap) pt, got \(actual)")
        }

        _ = show([Block(.quote, "First"), Block(.quote, "Second")])
        for row in 1...2 {
            let text = frame(row, in: editor)
            let rect = editor.table.rect(ofRow: row)
            let cell = editor.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TextBlockCell
            let bar = cell?.subviews.first { !$0.isHidden && $0 !== cell?.blockTextView }
            let bounds = bar?.frame.offsetBy(dx: 0, dy: rect.minY)
            check(bounds?.minY == (row == 1 ? text.minY : rect.minY) && bounds?.maxY == (row == 1 ? rect.maxY : text.maxY),
                  "the quote bar joins lines and stops at the outside edge of line \(row)")
        }

        func matchesFreshLayout() -> Bool {
            guard let state = editor.state else { return false }
            fresh.show(EditorState(pageID: "p", blocks: state.blocks), title: "Field notes", editedAt: Date())
            guard editor.endRow == fresh.endRow else { return false }
            for row in 1..<editor.endRow {
                guard frame(row, in: editor) == frame(row, in: fresh),
                      editor.table.rect(ofRow: row) == fresh.table.rect(ofRow: row) else { return false }
            }
            return true
        }
        let lists: [BlockType] = [.bullet, .numbered, .todo]
        for parent in lists {
            for child in lists + [.quote] {
                _ = show([Block(parent, "Survey"), Block(child, "Inspect", depth: 1), Block(parent, "Record")])
                let down = frame(2, in: editor).minY - frame(1, in: editor).maxY
                let up = frame(3, in: editor).minY - frame(2, in: editor).maxY
                let gap: CGFloat = child == .quote ? 10 : 2
                check(down == gap && up == gap, "\(parent) around nested \(child) expects \(gap) pt, got \(down) and \(up)")
            }
        }

        let mixed = show([Block(.bullet, "Survey"), Block(.numbered, "Inspect"), Block(.bullet, "Record")])
        let middle = mixed.blocks[1].id
        func checkAroundMiddle(_ gap: CGFloat, _ action: String) {
            let above = frame(2, in: editor).minY - frame(1, in: editor).maxY
            let below = frame(3, in: editor).minY - frame(2, in: editor).maxY
            check(above == gap && below == gap && matchesFreshLayout(), "\(action) expects \(gap) pt, got \(above) and \(below)")
        }
        checkAroundMiddle(10, "different lists at the same depth")
        mixed.indent(middle)
        checkAroundMiddle(2, "indent a numbered item between bullets")
        mixed.outdent(middle)
        checkAroundMiddle(10, "outdent a numbered item between bullets")
        mixed.undo()
        checkAroundMiddle(2, "undo outdent")
        mixed.redo()
        checkAroundMiddle(10, "redo outdent")

        _ = show([Block(.bullet, "Survey"), Block(.numbered, "Inspect", depth: 1),
                  Block(.todo, "Photograph", depth: 2), Block(.bullet, "Record")])
        let back = frame(4, in: editor).minY - frame(3, in: editor).maxY
        check(back == 2, "returning two levels from a task to a bullet expects 2 pt, got \(back)")

        _ = show([Block(.paragraph, "Equipment"), Block(.bullet, "Lens")])
        _ = frame(1, in: editor)
        if let view = (editor.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TextBlockCell)?.blockTextView {
            window.makeFirstResponder(view)
            view.insertText(":", replacementRange: NSRange(location: 9, length: 0))
            check(matchesFreshLayout() && frame(2, in: editor).minY - frame(1, in: editor).maxY == 6,
                  "typing a colon tightens the list below")
            window.makeFirstResponder(editor.table)
        } else {
            check(false, "list introduction can be edited")
        }

        let state = show([Block(.toggle, "Notes"), Block(.heading1, "Survey", depth: 1),
                          Block(.heading2, "Channel"), Block(.paragraph, "Equipment:"), Block(.bullet, "Lens")])
        let toggle = state.blocks[0].id, heading = state.blocks[1].id
        check(matchesFreshLayout(), "initial layout matches a fresh page")
        check(frame(5, in: editor).minY - frame(4, in: editor).maxY == 6, "an introduction stays with its list")
        state.toggleFolded(toggle)
        check(matchesFreshLayout(), "closing a toggle updates its successor")
        state.toggleFolded(toggle)
        check(matchesFreshLayout(), "opening a toggle uses the last visible child")
        state.setType(.paragraph, for: heading)
        check(matchesFreshLayout(), "changing a heading updates its successor")
        state.undo()
        check(matchesFreshLayout(), "undo restores heading spacing")
        state.redo()
        check(matchesFreshLayout(), "redo restores paragraph spacing")
        state.outdent(heading)
        check(matchesFreshLayout(), "outdent matches a fresh page")
        state.indent(heading)
        check(matchesFreshLayout(), "indent matches a fresh page")
        let inserted = state.insertBlock(Block(.quote, "Follow the bank"), after: heading)
        check(matchesFreshLayout(), "insert updates both neighbours")
        state.move(from: 2, to: 5)
        check(matchesFreshLayout(), "move updates both ends")
        state.delete(inserted)
        check(matchesFreshLayout(), "delete restores the old gap")
        _ = state.takePendingChanges()
        var remote = state.blocks
        remote[1].type = .heading1
        state.applyRemote(remote)
        check(matchesFreshLayout(), "an outside change updates its successor")

        var seed: UInt64 = 1729
        let types: [BlockType] = [.paragraph, .heading1, .heading2, .bullet, .quote, .code]
        for step in 0..<24 {
            seed = seed &* 6364136223846793005 &+ 1
            let i = Int(seed >> 32) % state.blocks.count
            state.setType(types[Int(seed >> 16) % types.count], for: state.blocks[i].id)
            if !matchesFreshLayout() { return check(false, "spacing after edit \(step) with seed 1729") }
        }
        check(true, "24 seeded edits match fresh layouts")
    }
}
#endif
