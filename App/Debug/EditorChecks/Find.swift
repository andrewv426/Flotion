#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor
import SwiftUI

extension SelfTest {
    static func checkFind(check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) async {
        let menu = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu
        for (title, key, shift) in [("Find…", "f", false), ("Find Next", "g", false), ("Find Previous", "g", true)] {
            let items = menu?.items.filter { $0.title == title } ?? []
            check(items.count == 1 && items[0].keyEquivalent.lowercased() == key
                  && items[0].keyEquivalentModifierMask == (shift ? [.shift, .command] : .command), "Edit menu has \(title)")
        }

        let model = AppModel()
        model.selectedPageID = "p"
        let find = model.pageFind
        let editor = EditorController()
        editor.find = find
        let table = editor.table
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 740, height: 520))
        let window = FindWindow(contentRect: root.bounds.offsetBy(dx: -30000, dy: -30000),
                                styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = root
        window.isRestorable = false
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let bar = NSHostingView(rootView: PageBar(model: model, showsSidebar: false))
        root.addSubview(bar)
        root.addSubview(editor.scrollView)
        func resize(_ width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: 520))
            bar.frame = NSRect(x: 0, y: 476, width: width, height: 44)
            editor.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: 476)
            root.layoutSubtreeIfNeeded()
        }
        func draw(_ name: String) async {
            try? await Task.sleep(for: .milliseconds(50))
            root.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            snapshot("find-" + name, root, nil)
        }
        func key(_ characters: String, _ code: UInt16, shift: Bool = false) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: code) else { return }
            NSApp.postEvent(event, atStart: true)
            _ = NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true)
            window.sendEvent(event)
        }
        func query(_ text: String) {
            find.field.stringValue = text
            find.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: find.field))
        }
        func show(_ blocks: [Block]) -> EditorState {
            var rows = blocks
            for i in rows.indices { rows[i].position = Double(i + 1) * 1024 }
            let state = EditorState(pageID: "p", blocks: rows)
            editor.show(state, title: "River survey", editedAt: Date())
            root.layoutSubtreeIfNeeded()
            return state
        }
        func place(_ row: Int, _ offset: Int, _ length: Int = 0) -> BlockTextView {
            table.scrollRowToVisible(row)
            table.layoutSubtreeIfNeeded()
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
            let view = (cell as? TitleCell)?.textView ?? (cell as! TextBlockCell).blockTextView
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: offset, length: length))
            return view
        }
        resize(740)
        window.appearance = NSAppearance(named: .aqua)
        let state = show([
            Block(.paragraph, "Follow the river upstream from the old bridge."),
            Block(.heading2, "Water level"),
            Block(.paragraph, "Measure the river at the same time each morning."),
            Block(.code, "let level = river.read()"),
            Block(.toggle, "Field observations", props: BlockProps(collapsed: true)),
            Block(.paragraph, "The river rose overnight.", depth: 1),
            Block(.paragraph, "Return to the bridge before dusk."),
        ])
        await draw("closed")
        let view = place(1, 11, 5)
        let saved = view.attributedString().copy() as? NSAttributedString
        find.open()
        await draw("matches")
        check(find.field.stringValue == "river" && find.count == "2 of 5" && find.editing,
              "find starts at the selection and counts the folded match")
        check(state.blocks[4].props.collapsed == true && !state.hasPendingChanges && view.attributedString() == saved,
              "find leaves text, saves and non-current folds alone")
        find.open()
        check(find.field.currentEditor()?.selectedRange == NSRange(location: 0, length: 5), "find again selects the query")
        key("\r", 36)
        check(find.count == "3 of 5" && find.editing, "Return finds the next match and keeps keyboard focus (\(find.count), \(find.editing))")
        key("\r", 36, shift: true)
        check(find.count == "2 of 5" && find.editing, "Shift Return goes back (\(find.count), \(find.editing))")
        find.move(-1)
        check(find.current?.blockIndex == -1 && find.count == "1 of 5", "previous reaches the title")
        find.move(-1)
        check(find.count == "5 of 5" && state.blocks[4].props.collapsed != true, "previous wraps and opens the toggle")
        await draw("toggle")
        find.move(1)
        check(find.count == "1 of 5", "next wraps to the title")
        find.move(-1)
        find.move(-1)
        window.appearance = NSAppearance(named: .darkAqua)
        await draw("code")
        key("\u{1b}", 53)
        check(!find.isOpen, "Escape closes the field")
        let code = window.firstResponder as? BlockTextView
        check(code?.blockID == state.blocks[3].id
              && state.focus == Focus(blockID: state.blocks[3].id, offset: 12, length: 5), "escape selects code ready to type")
        let deadline = ContinuousClock.now + .seconds(2)
        while find.field.window != nil && ContinuousClock.now < deadline { await Task.yield() }
        check(find.field.window == nil, "the field leaves the page bar on Escape")
        _ = place(3, 8)
        find.open()
        await draw("dark")
        check(find.editing, "reopening find focuses the field")
        if let field = find.field.currentEditor() as? NSTextView {
            field.insertText("snow", replacementRange: field.selectedRange())
        }
        resize(390)
        await draw("empty")
        check(code?.selectedRange().length == 0, "the previous code selection does not look like a search result")
        check(find.count == "No results" && find.current == nil, "no results has no current match")
        find.finish()
        check(state.focus == Focus(blockID: state.blocks[2].id, offset: 8), "no results preserves the caret")
        window.appearance = NSAppearance(named: .aqua)
        find.open()
        query("RÍVER")
        await draw("narrow")
        check(find.count == "3 of 5", "accent-insensitive search starts after the caret")
        let text = place(3, 12, 5)
        text.insertText("water", replacementRange: text.selectedRange())
        check(find.count == "3 of 4" && find.current?.blockIndex == 3, "typing removes a result and picks the nearest remaining match")
        state.undo()
        check(find.matches.count == 5, "undo restores results")
        resize(740)
        editor.selectPageRange(from: TextPoint(blockID: state.blocks[0].id, offset: 7),
                               to: TextPoint(blockID: state.blocks[2].id, offset: 22))
        await draw("selection")
        check(editor.pageInput.rows != nil && find.matches.count == 5, "find and page selection coexist")
        find.finish()
        let remote = show([Block(.paragraph, "river"), Block(.paragraph, "the river")])
        _ = place(2, 0)
        find.open()
        query("river")
        var fresh = remote.blocks
        fresh[0].runs = [TextRun("bridge")]
        _ = remote.applyRemote(fresh)
        check(find.count == "2 of 2" && find.current?.blockID == fresh[1].id, "remote changes keep the current match by ID")
        editor.setTitle("Bridge")
        check(find.count == "1 of 1", "external title updates refresh the count")
        find.finish()
        let steps = show([Block(.paragraph, "one ford, two ford, three ford")])
        find.field.stringValue = "ford"
        _ = place(1, 0)
        find.move(1)
        check(find.count == "1 of 3", "Find Next from a caret before the first match starts at the first")
        find.finish()
        find.move(1)
        check(find.count == "2 of 3", "Find Next after Escape advances past the selected match")
        find.finish()
        find.move(-1)
        check(find.count == "1 of 3", "Find Previous after Escape goes back past the selected match")
        find.finish()
        _ = place(1, 14)
        find.move(-1)
        check(find.count == "2 of 3", "Find Previous includes a match starting at an unselected caret")
        _ = place(1, 20, 5)
        find.open()
        check(find.field.stringValue == "three" && find.count == "1 of 1" && find.current?.blockID == steps.blocks[0].id,
              "Find with the field open uses a new selection on the page")
        find.finish()

        let figure = Diagram(title: "River section", format: .html, source: "<p>Hidden depth</p>", height: 125)
        editor.diagram = { _ in figure }
        let illustrated = show([Block(.paragraph, "The bank"), Block(type: .diagram, props: BlockProps(diagramID: figure.id)),
                                Block(.paragraph, "The other bank")])
        editor.selectPageRange(from: TextPoint(blockID: illustrated.blocks[0].id, offset: 0),
                               to: TextPoint(blockID: illustrated.blocks[2].id, offset: 3))
        find.open()
        query("section")
        await draw("caption")
        check(find.current?.blockIndex == 1 && editor.pageInput.rows != nil, "figure caption remains searchable in a page selection")
        query("Hidden depth")
        check(find.matches.isEmpty, "text inside a drawing is excluded")
        query("section")
        find.finish()
        check(editor.selectedDiagramID == illustrated.blocks[1].id, "escape selects the figure for a caption")
        let far = show((0..<5000).map { Block(.paragraph, $0 == 4800 ? "The crossing" : "A stream") })
        _ = place(1, 0)
        let made = editor.cellsCreated
        find.open()
        query("crossing")
        await draw("distant")
        let visible = table.rows(in: table.visibleRect)
        check(find.current?.blockID == far.blocks[4800].id && NSLocationInRange(4801, visible)
              && editor.cellsCreated - made < 80, "find reveals a distant match without building intervening rows")
        table.scrollRowToVisible(50)
        table.layoutSubtreeIfNeeded()
        let reading = table.visibleRect.minY
        editor.setTitle("River crossing")
        check(find.editing && find.count == "2 of 2" && table.visibleRect.minY == reading,
              "an external title edit updates Find without scrolling back to the current match")
        find.finish()

        let folded = show([Block(.paragraph, "ford"), Block(.toggle, "Details", props: BlockProps(collapsed: true)),
                           Block(.paragraph, "ford", depth: 1)])
        _ = place(1, 0)
        find.open()
        query("ford")
        let ready = ContinuousClock.now + .seconds(2)
        while !find.editing && ContinuousClock.now < ready { await Task.yield() }
        var changed = folded.blocks
        changed[0].runs = [TextRun("bank")]
        _ = folded.applyRemote(changed)
        check(find.editing && find.count == "1 of 1" && find.current?.blockIndex == 2 && folded.blocks[1].props.collapsed == true,
              "a remote edit can move the current match inside a toggle without opening it")
        find.move(1)
        check(folded.blocks[1].props.collapsed != true, "explicit Find navigation reveals the folded match")

        model.selectedPageID = "q"
        find.open()
        model.selectedPageID = "r"
        check(!find.isOpen, "opening another page closes find")
    }
    static func measureFind(_ find: PageFind) async -> Double {
        find.open()
        defer { find.dismiss() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !find.editing && ContinuousClock.now < deadline { await Task.yield() }
        guard let input = find.field.currentEditor() as? NSTextView else { return .infinity }
        var worst = 0.0
        for text in ["e", "f", "fo", "fox", "foxz", "fox"] {
            let start = CACurrentMediaTime()
            input.insertText(text, replacementRange: NSRange(location: 0, length: input.string.utf16.count))
            input.window?.displayIfNeeded()
            worst = max(worst, (CACurrentMediaTime() - start) * 1000)
            if find.matches.isEmpty != (text == "foxz") { return .infinity }
        }
        return worst
    }
}

private final class FindWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}
#endif
