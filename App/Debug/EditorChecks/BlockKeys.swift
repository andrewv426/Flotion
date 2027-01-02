#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelfTest {
    static func checkBlockKeys(in window: NSWindow, check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let editor = EditorController(), fresh = EditorController()
        let table = editor.table
        for controller in [fresh, editor] {
            controller.scrollView.frame = NSRect(x: 0, y: 0, width: 540, height: 360)
            window.contentView?.addSubview(controller.scrollView)
        }
        defer {
            editor.scrollView.removeFromSuperview()
            fresh.scrollView.removeFromSuperview()
        }
        @discardableResult func show(_ rows: [Block]) -> EditorState {
            window.makeFirstResponder(table)
            var rows = rows
            for i in rows.indices { rows[i].position = Double(i + 1) * 1024 }
            let state = EditorState(pageID: "p", blocks: rows)
            editor.show(state, title: "Field notes", editedAt: Date())
            editor.scrollView.layoutSubtreeIfNeeded()
            return state
        }
        func layout(_ command: String) {
            guard let state = editor.state else { return }
            fresh.show(EditorState(pageID: "p", blocks: state.blocks), title: "Field notes", editedAt: Date())
            func heights(_ controller: EditorController) -> [CGFloat] {
                (1..<controller.endRow).map { row in
                    controller.table.scrollRowToVisible(row)
                    controller.table.layoutSubtreeIfNeeded()
                    return controller.table.rect(ofRow: row).height
                }
            }
            check(heights(editor) == heights(fresh), "row heights after \(command) match a fresh page")
        }
        @discardableResult func place(_ row: Int, _ offset: Int, _ length: Int = 0) -> BlockTextView {
            table.scrollRowToVisible(row)
            table.layoutSubtreeIfNeeded()
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
            let text = row == 0 ? (cell as! TitleCell).textView : (cell as! TextBlockCell).blockTextView
            window.makeFirstResponder(text)
            text.setSelectedRange(NSRange(location: offset, length: length))
            return text
        }
        var caret: BlockTextView? { window.firstResponder as? BlockTextView }
        func selected(_ row: Int, _ offset: Int, _ length: Int = 0) -> Bool {
            guard let text = caret, text.controller === editor, !text.visibleRect.isEmpty,
                  text.selectedRange() == NSRange(location: offset, length: length) else { return false }
            if row == 0 { return text.isTitle }
            guard let rows = editor.state?.blocks, rows.indices.contains(row - 1) else { return false }
            return text.blockID == rows[row - 1].id
        }

        let down = #selector(NSResponder.moveDown(_:)), up = #selector(NSResponder.moveUp(_:))
        let delete = #selector(NSResponder.deleteForward(_:)), back = #selector(NSResponder.deleteBackward(_:))
        let line = Block(.paragraph, "Bridge"), end = Block(.paragraph, "River")
        for type in [BlockType.divider, .pageLink, .diagram] {
            let object = Block(type, "")
            let page = show([line, object, end])
            for selector in [#selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveWordRight(_:)),
                             #selector(NSResponder.moveToEndOfParagraph(_:))] {
                place(1, 6).doCommand(by: selector)
                check(selected(3, 0), "\(selector) crosses \(type)")
            }
            for selector in [#selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveWordLeft(_:)),
                             #selector(NSResponder.moveToBeginningOfParagraph(_:))] {
                place(3, 0).doCommand(by: selector)
                check(selected(1, 6), "\(selector) crosses \(type)")
            }
            place(1, 0).doCommand(by: down)
            check(selected(3, 0), "Down crosses \(type)")
            place(1, 6).doCommand(by: delete)
            check(!page.canUndo && (type == .diagram ? editor.selectedDiagramID == object.id : selected(1, 6)),
                  "Forward Delete protects \(type)")
            show([object, Block(.paragraph, "")])
            place(2, 0).doCommand(by: back)
            check(selected(2, 0), "Backspace under \(type) keeps the caret")
            layout("Backspace under \(type)")
        }
        for text in ["Cafe\u{301} 🛶 across the water", "مرحبا بالعالم"] {
            let offset = text.prefix(7).utf16.count
            show([Block(.paragraph, text), Block(.bullet, "X", depth: 1), Block(.paragraph, "i"), Block(.paragraph, text)])
            place(1, offset)
            for _ in 0..<3 { caret?.doCommand(by: down) }
            check(selected(4, offset), "Down keeps the column through shorter lines for \(text)")
            for _ in 0..<3 { caret?.doCommand(by: up) }
            check(selected(1, offset), "Up keeps the column through shorter lines for \(text)")
        }
        let path = "East of the footbridge"
        show([Block(.paragraph, path), Block(.bullet, path, depth: 1)])
        let start = place(1, 13)
        func screenX(_ view: BlockTextView) -> CGFloat {
            view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil).minX
        }
        let x = screenX(start)
        start.doCommand(by: down)
        check(caret.map { $0 !== start && abs(screenX($0) - x) < 6 } == true, "Down adjusts for the list marker and indent")
        caret?.doCommand(by: up)
        check(selected(1, 13), "Up restores the original column after a change in depth")

        let wide = "Morning at the river"
        show([Block(.paragraph, wide), Block(.paragraph, "A\nB\n" + wide)])
        place(1, 12)
        for _ in 0..<3 { caret?.doCommand(by: down) }
        check(selected(2, 16), "Down keeps its column through two short lines in one block")

        let tall = Block(.paragraph, String(repeating: "Low water\n", count: 60) + "Last")
        show([line, tall])
        let origin = table.visibleRect.minY
        place(1, 0).doCommand(by: down)
        check(selected(2, 0) && table.visibleRect.minY == origin, "entering a tall block leaves a visible caret in place")

        show((0..<100).map { Block(.paragraph, "Line \($0)") })
        place(1, 3).doCommand(by: #selector(NSResponder.moveToEndOfDocument(_:)))
        check(selected(100, 7), "Command Down reaches an unloaded row")
        caret?.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
        check(selected(0, 0), "Command Up scrolls back to the title")

        show([line, end])
        place(1, 6).doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
        check(selected(1, 6), "Shift Right stays in the block")
        place(1, 2).doCommand(by: #selector(NSResponder.moveToEndOfDocument(_:)))
        check(selected(2, 5), "Command Down ends the page")
        place(2, 3).doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
        check(selected(0, 0), "Command Up starts the title")

        let join = show([line, end])
        place(1, 6).doCommand(by: delete)
        check(join.blocks.map(\.plainText) == ["BridgeRiver"] && selected(1, 6), "Forward Delete joins at the caret")
        layout("Forward Delete")
        join.undo()
        check(join.blocks.count == 2 && selected(1, 6), "undo Forward Delete")
        layout("undo join")

        let soft = show([Block(.bullet, "North to South"), end])
        let shiftReturn = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "\r",
                                           charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        place(1, 5, 4).interpretKeyEvents([shiftReturn])
        check(soft.blocks.map(\.plainText) == ["North\nSouth", "River"] && selected(1, 6), "Shift Return stays in the list item")
        layout("Shift Return")
        snapshot("keys-break", editor.scrollView, nil)
        soft.undo()
        check(selected(1, 5, 4), "undo Shift Return restores the selection")
        layout("undo break")

        let trailing = show([line, end])
        let oneLine = table.rect(ofRow: 1).height
        place(1, 6).keyDown(with: shiftReturn)
        check(trailing.blocks[0].plainText == "Bridge\n" && table.rect(ofRow: 1).height > oneLine,
              "a trailing break leaves space for the empty line")
        layout("trailing break")

        let typing = show([Block(.paragraph, "")])
        let target = place(1, 0)
        target.insertText("A", replacementRange: target.selectedRange())
        target.keyDown(with: shiftReturn)
        typing.undo()
        check(typing.blocks[0].plainText == "A" && selected(1, 1), "one Undo removes the line break and keeps typing")

        let code = show([Block(.code, "first\nsecond")])
        place(1, 8).doCommand(by: down)
        check(code.blocks.last?.type == .paragraph && selected(2, 0), "Down leaves the last code line")
        layout("code exit")
        snapshot("keys-code", editor.scrollView, nil)
        code.undo()
        check(selected(1, 8), "undo code exit")
        layout("undo code exit")
        let marked = place(1, 0)
        marked.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked.selectedRange())
        for selector in [down, up, delete, back, #selector(NSResponder.insertNewline(_:))] {
            check(!editor.textView(marked, doCommandBy: selector), "composition owns \(selector)")
        }
        marked.unmarkText()

        let task = show([Block(.todo, "Check forecast", props: BlockProps(checked: true)), end])
        place(1, 0).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check(task.blocks[1].props.checked == true && selected(2, 0), "Return keeps checked text together")
        layout("task split")
        snapshot("keys-task", editor.scrollView, nil)
        task.undo()
        check(selected(1, 0), "undo task split restores the task caret")
        layout("undo task split")
        task.setType(.paragraph, for: task.blocks[0].id)
        layout("task to text")
        task.setType(.todo, for: task.blocks[0].id)
        layout("text to task")

        let list = show([line, Block(.numbered, "Trail"), Block(.bullet, "Creek", depth: 1), Block(.numbered, "Camp")])
        place(2, 2).doCommand(by: #selector(NSResponder.insertTab(_:)))
        layout("indent")
        place(2, 2).doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        layout("outdent")
        editor.drop(block: 1, aboveRow: editor.endRow)
        check(selected(3, 2), "a drag keeps the caret in the moved parent")
        layout("list drop")
        snapshot("keys-drag", editor.scrollView, nil)
        list.undo()
        check(selected(2, 2), "undo drag restores the caret in the parent")
        layout("undo list drop")

        let closed = Block(.toggle, "Later", props: BlockProps(collapsed: true))
        let hidden = Block(.paragraph, "", depth: 1)
        let toggle = show([closed, hidden, end])
        place(2, 2).doCommand(by: #selector(NSResponder.insertTab(_:)))
        check(toggle.blocks[0].props.collapsed != true && selected(3, 2), "Tab opens the toggle and keeps focus")
        layout("Tab under a closed toggle")
        let last = show([closed, hidden])
        place(1, 3)
        editor.focusEnd()
        check(last.blocks[0].props.collapsed == true && selected(3, 0), "click below the page stays outside the toggle")
        layout("end click")
        last.undo()
        check(selected(1, 3), "undo end click returns to the closed toggle")
        layout("undo end click")

        let split = show([line, end])
        var outside = split.blocks
        outside.insert(Block(type: .heading2, position: 1536, runs: [TextRun("Route")]), at: 1)
        place(1, 3).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        layout("split")
        split.applyRemote(outside)
        layout("outside insert")
        split.undo()
        check(selected(1, 3), "undo split restores the caret after an outside insert")
        layout("undo after outside insert")
        split.redo()
        layout("redo after outside insert")
    }
}
#endif
