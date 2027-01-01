#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

// Exercise the normal key-window path without activating the app or touching the user's pointer.
private final class SelectionWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

extension SelfTest {
    static func checkPageSelection(check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let window = SelectionWindow(contentRect: NSRect(x: -30000, y: -30000, width: 600, height: 400),
                                     styleMask: .borderless, backing: .buffered, defer: false)
        window.isRestorable = false
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let editor = EditorController()
        let table = editor.table
        let scroll = editor.scrollView
        scroll.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView = scroll
        let rows = [Block(.paragraph, "The river turns east beyond the old bridge."), Block(.bullet, "North bank"),
                    Block(.bullet, "Gravel path"), Block(.quote, "Look for the narrow crossing."), Block(.divider, ""),
                    Block(.paragraph, "Follow the footpath back to town.")]
        @discardableResult func show(_ input: [Block]) -> EditorState {
            window.makeFirstResponder(table)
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
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: offset, length: 0))
            return view
        }
        func point(_ row: Int, _ offset: Int) -> NSPoint {
            let rect = text(row).firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
            return window.convertPoint(fromScreen: NSPoint(x: rect.minX, y: rect.midY))
        }
        func drag(_ from: NSPoint, _ targets: [NSPoint], clicks: Int = 1, shift: Bool = false) {
            func event(_ kind: NSEvent.EventType, _ point: NSPoint, _ n: Int) -> NSEvent {
                NSEvent.mouseEvent(with: kind, location: point, modifierFlags: shift ? .shift : [],
                                   timestamp: ProcessInfo.processInfo.systemUptime + Double(n) / 60, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: n, clickCount: clicks, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp, targets.last ?? from, targets.count + 2), atStart: true)
            for (i, p) in targets.enumerated().reversed() {
                NSApp.postEvent(event(.leftMouseDragged, p, i + 2), atStart: true)
            }
            window.sendEvent(event(.leftMouseDown, from, 1))
        }

        let page = show(rows)
        let a = point(1, 10), b = point(6, 19)
        drag(a, [b])
        check(page.selectedBlocks?.start == 10 && page.selectedBlocks?.end == 19, "mouse drag spans text and a divider")
        for name in ["light", "dark"] {
            scroll.appearance = NSAppearance(named: name == "light" ? .aqua : .darkAqua)
            scroll.displayIfNeeded()
            snapshot("range-" + name, scroll, nil)
        }
        window.makeFirstResponder(table)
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

        func key(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            window.sendEvent(event)
        }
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

        let typing = show(rows)
        place(1, 0)
        key("a", 0, .command)
        key("a", 0, .command)
        let original = typing.selection
        key("x", 7)
        check(typing.blocks.map(\.plainText) == ["x"], "typing replaces a whole page")
        typing.undo()
        check(typing.selection == original && original?.spansBlocks == true, "undo typing restores page selection")
        if let target = window.firstResponder as? NSTextView {
            target.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            let composing = window.firstResponder as? BlockTextView
            check(composing?.hasMarkedText() == true && typing.blocks.count == 1, "marked text replaces the range before composition")
            composing?.unmarkText()
        } else { check(false, "page selection accepts composition") }

        let edit = show(rows)
        drag(a, [b])
        let selection = edit.selection
        window.firstResponder?.doCommand(by: #selector(BlockTextView.toggleBold(_:)))
        check(edit.blocks[1].runs.first?.marks == .bold && edit.selection == selection, "Format menu command changes the range")
        edit.undo()
        key("\r", 36)
        check(edit.blocks.map(\.plainText) == ["The river ", " back to town."], "Return over a range splits at the join")
        edit.undo()
        key("\u{7f}", 51)
        check(edit.blocks.map(\.plainText) == ["The river  back to town."], "Backspace joins the unselected ends")
        edit.undo()
        check(edit.selection == selection && edit.blocks.count == 6, "undo Backspace restores selected rows")
    }
}
#endif
