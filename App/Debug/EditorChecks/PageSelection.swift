#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

// Exercise the normal key-window path without activating the app or touching the user's pointer.
final class SelectionWindow: NSWindow {
    override var isKeyWindow: Bool { true }

    private let editor = EditorController()
    private var table: EditorTableView { editor.table }
    private var scroll: EditorScrollView { editor.scrollView }

    static func make() -> SelectionWindow {
        let window = SelectionWindow(contentRect: NSRect(x: -30000, y: -30000, width: 600, height: 400),
                                     styleMask: .borderless, backing: .buffered, defer: false)
        window.isRestorable = false
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = window.scroll
        window.orderBack(nil)
        return window
    }

    @discardableResult func show(_ input: [Block]) -> EditorState {
        makeFirstResponder(table)
        var blocks = input
        for i in blocks.indices { blocks[i].position = Double(i + 1) * 1024 }
        let state = EditorState(pageID: "p", blocks: blocks)
        editor.show(state, title: "River walk", editedAt: Date())
        scroll.layoutSubtreeIfNeeded()
        return state
    }

    func text(_ row: Int) -> BlockTextView {
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        return (table.view(atColumn: 0, row: row, makeIfNecessary: true) as! TextBlockCell).blockTextView
    }

    @discardableResult func place(_ row: Int, _ offset: Int) -> BlockTextView {
        let view = text(row)
        makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: offset, length: 0))
        return view
    }

    func point(_ row: Int, _ offset: Int) -> NSPoint {
        let rect = text(row).firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
        return convertPoint(fromScreen: NSPoint(x: rect.minX, y: rect.midY))
    }

    func drag(_ from: NSPoint, _ targets: [NSPoint], clicks: Int = 1, shift: Bool = false) {
        func event(_ kind: NSEvent.EventType, _ point: NSPoint, _ n: Int) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: point, modifierFlags: shift ? .shift : [],
                               timestamp: ProcessInfo.processInfo.systemUptime + Double(n) / 60, windowNumber: windowNumber,
                               context: nil, eventNumber: n, clickCount: clicks, pressure: 1)!
        }
        NSApp.postEvent(event(.leftMouseUp, targets.last ?? from, targets.count + 2), atStart: true)
        for (i, p) in targets.enumerated().reversed() {
            NSApp.postEvent(event(.leftMouseDragged, p, i + 2), atStart: true)
        }
        sendEvent(event(.leftMouseDown, from, 1))
    }

    func key(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                     context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        sendEvent(event)
    }

    func checkSelection(check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        defer { orderOut(nil) }
        let rows = [Block(.paragraph, "The river turns east beyond the old bridge."), Block(.bullet, "North bank"),
                    Block(.bullet, "Gravel path"), Block(.quote, "Look for the narrow crossing."), Block(.divider, ""),
                    Block(.paragraph, "Follow the footpath back to town.")]
        let page = show(rows)
        let a = point(1, 10), b = point(6, 19)
        drag(a, [b])
        check(page.selectedBlocks?.start == 10 && page.selectedBlocks?.end == 19, "mouse drag spans text and a divider")
        for name in ["light", "dark"] {
            scroll.appearance = NSAppearance(named: name == "light" ? .aqua : .darkAqua)
            scroll.displayIfNeeded()
            snapshot("range-" + name, scroll, nil)
        }
        makeFirstResponder(table)
        scroll.displayIfNeeded()
        snapshot("range-inactive", scroll, nil)
        scroll.appearance = nil
        drag(b, [a])
        check(page.selection?.anchor.blockID == rows[5].id && page.selection?.end.offset == 10, "upward drag retains its anchor")
        drag(a, [b, point(1, 17)])
        check(page.focus == Focus(blockID: rows[0].id, offset: 10, length: 7), "dragging back returns to a local selection")
        place(1, 10)
        drag(b, [], shift: true)
        check(page.selectedBlocks?.end == 19 && page.selectedBlocks?.start == 10, "Shift click extends from a caret")
        drag(point(2, 2), [])
        check(page.focus == Focus(blockID: rows[1].id, offset: 2), "plain click clears the range")
        drag(point(2, 2), [point(3, 3)], clicks: 2)
        check(page.selectedBlocks?.start == 0 && page.selectedBlocks?.end == 6, "double click drag extends by word")
        drag(point(2, 2), [point(3, 3)], clicks: 3)
        check(page.selectedBlocks?.start == 0 && page.selectedBlocks?.end == 11, "triple click drag extends by paragraph")

        let many = show((0..<5000).map { Block(.paragraph, "Field note \($0)") })
        let start = point(2, 2)
        let below = table.convert(NSPoint(x: 120, y: table.visibleRect.maxY + 20), to: nil)
        let origin = table.visibleRect.minY
        drag(start, Array(repeating: below, count: 12))
        check(table.visibleRect.minY > origin && many.selection?.spansBlocks == true, "drag past the edge scrolls a long page")
        check(editor.cellsCreated < 100, "drag keeps unloaded rows out of the view hierarchy")
        place(1, 0)
        let count = editor.cellsCreated
        key("a", 0, .command)
        check(many.focus?.length == 12, "Command A selects the line")
        key("a", 0, .command)
        check(many.selectedBlocks?.blocks.count == 5000 && editor.cellsCreated == count, "Command A twice selects the page without loading rows")

        let arrows: [(String, UInt16)] = [("\u{f702}", 123), ("\u{f703}", 124), ("\u{f700}", 126), ("\u{f701}", 125)]
        for flags: NSEvent.ModifierFlags in [[.shift], [.shift, .option], [.shift, .command]] {
            for (chars, code) in arrows {
                let forward = code == 124 || code == 125
                let state = show(rows)
                place(3, forward ? 11 : 0)
                key(chars, code, flags.union([.function, .numericPad]))
                check(state.selection?.spansBlocks == true, "Shift arrow \(code) with modifiers \(flags.rawValue) crosses the edge")
                key(chars, code, [.function, .numericPad])
                check(state.focus?.length == 0, "plain arrow collapses a range")
            }
        }
        let escape = show(rows)
        drag(a, [b])
        key("\u{1b}", 53)
        check(escape.focus?.length == 0, "Escape leaves one caret")

        let empty = show([Block(), Block(.paragraph, "Notes")])
        place(1, 0)
        key("a", 0, .command)
        check(empty.selection?.spansBlocks != true, "first Select All stays in an empty block")
        key("a", 0, .command)
        check(empty.selection?.spansBlocks == true, "second Select All includes the whole page from an empty block")

        let list = show(rows)
        drag(point(2, 1), [point(3, 3)])
        key("\t", 48)
        check(list.blocks.map(\.depth) == [0, 1, 1, 0, 0, 0], "Tab moves the selected list")
        key("\u{19}", 48, .shift)
        check(list.blocks.allSatisfy { $0.depth == 0 }, "Shift Tab moves the selected list back")
        key("\u{f728}", 117, .function)
        check(list.blocks.count == 5 && list.blocks[1].plainText == "Nvel path", "forward Delete joins the unselected text")
        list.undo()
        key("\r", 36, .shift)
        check(list.blocks.count == 5 && list.blocks[1].plainText == "N\nvel path", "Shift Return leaves a soft break")

        let typing = show(rows)
        place(1, 0)
        key("a", 0, .command)
        key("a", 0, .command)
        let original = typing.selection
        key("x", 7)
        check(typing.blocks.map(\.plainText) == ["x"], "typing replaces a whole page")
        typing.undo()
        check(typing.selection == original && original?.spansBlocks == true, "undo typing restores page selection")
        if let target = firstResponder as? NSTextView {
            target.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            let composing = firstResponder as? BlockTextView
            check(composing?.hasMarkedText() == true && typing.blocks.count == 1, "marked text replaces the range before composition")
            composing?.insertText("花", replacementRange: NSRange(location: NSNotFound, length: 0))
            check(typing.blocks.map(\.plainText) == ["花"], "input method commits the composed text at the join")
            typing.undo()
            check(typing.selection == original && typing.blocks.count == rows.count, "one Undo restores a range replaced by composition")
            typing.redo()
            check(typing.blocks.map(\.plainText) == ["花"], "Redo restores the committed text")
        } else { check(false, "page selection accepts composition") }

        let edit = show(rows)
        drag(a, [b])
        let selection = edit.selection
        firstResponder?.doCommand(by: #selector(BlockTextView.toggleBold(_:)))
        check(edit.blocks[1].runs.first?.marks == .bold && edit.selection == selection, "Format menu command changes the range")
        edit.undo()
        key("\r", 36)
        check(edit.blocks.map(\.plainText) == ["The river ", " back to town."], "Return over a range splits at the join")
        edit.undo()
        key("\u{7f}", 51)
        check(edit.blocks.map(\.plainText) == ["The river  back to town."], "Backspace joins the unselected ends")
        edit.undo()
        check(edit.selection == selection && edit.blocks.count == 6, "undo Backspace restores selected rows")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard let input = firstResponder as? PageSelectionInput else {
            check(false, "Undo returns keyboard focus to the selected range")
            return
        }
        let item = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        check(input.validateMenuItem(item) && input.validRequestor(forSendType: .string, returnType: nil) as? PageSelectionInput === input,
              "Edit menu and Services can copy a range")
        check(input.accessibilitySelectedText()?.hasPrefix("turns east") == true, "accessibility reports the selected text")
        input.cut(to: board)
        check(board.string(forType: .string)?.contains("- North bank") == true &&
              board.data(forType: .rtf) != nil && board.data(forType: Clipboard.blocksType) != nil,
              "Cut writes Markdown, rich text and Flotion blocks")
        check(edit.blocks.map(\.plainText) == ["The river  back to town."], "Cut deletes only the selected slice")
        edit.undo()
        check(edit.selection == selection && edit.blocks.count == 6, "Undo Cut restores the range")
        let pasted = show([Block(.paragraph, "a"), Block(.paragraph, "z")])
        drag(point(1, 1), [point(2, 0)])
        let selected = pasted.selection
        check(input.readSelection(from: board) && pasted.blocks.map(\.type) == rows.map(\.type) &&
              pasted.blocks.first?.plainText == "aturns east beyond the old bridge." &&
              pasted.blocks.last?.plainText == "Follow the footpathz", "Paste preserves the two unselected ends and the copied blocks")
        pasted.undo()
        check(pasted.selection == selected && pasted.blocks.map(\.plainText) == ["a", "z"] && !pasted.canUndo,
              "one Undo Paste restores all text and the page range")
        guard firstResponder === input else { check(false, "Undo Paste restores range input"); return }
        Clipboard.matchStyle(in: self, from: board)
        check(pasted.blocks.count == 1 && pasted.blocks[0].plainText.contains("- North bank"), "Paste and Match Style keeps Markdown literal")
    }

    func measureSelection(_ record: (String, Double, String, Double) -> Void) {
        defer { orderOut(nil) }
        let state = show((0..<5000).map { Block(.paragraph, "Field note \($0)") })
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func elapsed(_ work: () -> Void) -> Double {
            let start = CACurrentMediaTime()
            work()
            scroll.displayIfNeeded()
            return (CACurrentMediaTime() - start) * 1000
        }
        var frames: [Double] = []
        for _ in 0..<16 {
            let row = table.row(at: NSPoint(x: 120, y: table.visibleRect.midY))
            let from = point(row, 3)
            let below = table.convert(NSPoint(x: 120, y: table.visibleRect.maxY + 20), to: nil)
            frames.append(elapsed { drag(from, [below]) })
        }
        record("drag over the edge, 5,000 blocks (worst of 16)", frames.max() ?? .infinity, "ms", 16.6)
        place(1, 0)
        scroll.displayIfNeeded()
        let first = elapsed { key("a", 0, .command) }
        let second = elapsed { key("a", 0, .command) }
        record("Select All twice, 5,000 blocks (worst key)", max(first, second), "ms", 16.6)
        var copied = false
        let copy = elapsed {
            copied = (firstResponder as? PageSelectionInput)?.writeSelection(to: board, types: [.string]) == true
        }
        let complete = copied && state.selectedBlocks?.blocks.count == 5000
        record("Select All twice and copy 5,000 blocks", complete ? first + second + copy : .infinity, "ms", 100)
    }
}
#endif
