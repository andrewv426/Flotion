#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelectionWindow {
    func checkSelectionInput(check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) async {
        defer { orderOut(nil) }
        checkHighlightLayout(check, snapshot: snapshot)
        checkOldSelection(check, snapshot: snapshot)
        checkFirstKey(check)
        checkCompositionUndo(check)
        checkLeaving(check, snapshot: snapshot)
        checkCompositionRefresh(check)
        await checkCompositionSaves(check)
    }

    private func mark(_ view: BlockTextView) {
        for text in ["に", "にほんご", "日本語"] {
            view.setMarkedText(text, selectedRange: NSRange(location: 0, length: text.utf16.count),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    private func checkLeaving(_ check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let rows = [Block(.paragraph, "alpha beta gamma"), Block(.paragraph, "Next")]
        let current = show(rows)
        let first = place(1, 6)
        mark(first)
        check(first.hasMarkedText() && first.string == "alpha 日本語beta gamma", "marked text is visible before leaving")
        drag(point(2, 1), [])
        check(current.blocks[0].plainText == "alpha 日本語beta gamma", "clicking another block commits marked text to the model")
        let committed = current.blocks
        current.undo()
        check(current.blocks.map(\.plainText) == rows.map(\.plainText) && !current.canUndo, "one Undo removes the entire composition")
        current.redo()
        check(current.blocks[0].plainText == "alpha 日本語beta gamma", "Redo restores the committed candidate")
        show(committed)
        snapshot("input-composition", editor.scrollView, nil)
        check(text(1).string == "alpha 日本語beta gamma", "redrawing from the model keeps marked text")

        let unmarked = show(rows)
        let view = place(1, 6)
        mark(view)
        view.unmarkText()
        check(unmarked.blocks[0].plainText == "alpha 日本語beta gamma", "unmarking commits the final candidate")
        let same = show(rows)
        mark(place(1, 6))
        drag(point(1, 1), [])
        check(same.blocks[0].plainText == "alpha 日本語beta gamma", "clicking within a block commits marked text")

        let tab = show(rows)
        let tabView = place(2, 0)
        mark(tabView)
        key("\t", 48)
        check(tabView.hasMarkedText() && tabView.string == "日本語Next" && tab.blocks[1].depth == 0,
              "Tab leaves the candidate available to the input method without indenting")
        drag(point(1, 1), [])
        check(tab.blocks[1].plainText == "日本語Next", "leaving after Tab keeps the candidate")

        let other = SelectionWindow.make()
        other.isReleasedWhenClosed = false
        let closing = other.show(rows)
        other.mark(other.place(1, 6))
        other.close()
        check(closing.blocks[0].plainText == "alpha 日本語beta gamma", "closing the window commits marked text")
    }

    private func checkCompositionRefresh(_ check: (Bool, String) -> Void) {
        let rows = [Block(.paragraph, "North"), Block(.paragraph, "alpha beta"), Block(.paragraph, "South")]
        for insert in [false, true] {
            let state = show(rows)
            let view = place(2, 6)
            mark(view)
            let candidate = view.selectedRange()
            var fresh = state.blocks
            if insert {
                for position in (1...25).reversed() {
                    var extra = Block(.paragraph, "Bridge \(position)")
                    extra.position = Double(position)
                    fresh.insert(extra, at: 0)
                }
            } else {
                fresh[0].runs = [TextRun("River")]
            }
            state.applyRemote(fresh)
            let row = fresh.count - 1
            let target = text(row)
            let change = insert ? "inserting above" : "changing another block"
            check(target === view && firstResponder === view && view.hasMarkedText() && view.string == "alpha 日本語beta"
                  && view.selectedRange() == candidate && !state.canUndo && state.blocks == fresh, "\(change) leaves the same candidate active")
            target.insertText("日本語で", replacementRange: NSRange(location: NSNotFound, length: 0))
            check(state.blocks[row - 1].plainText == "alpha 日本語でbeta", "can continue composing after \(change)")
            state.undo()
            check(state.blocks.map(\.plainText) == fresh.map(\.plainText) && !state.canUndo,
                  "Undo after \(change) keeps the outside changes")
        }

        let same = show(rows)
        let view = place(2, 6)
        mark(view)
        var fresh = same.blocks
        fresh[1].runs = [TextRun("Outside")]
        let conflicts = same.applyRemote(fresh)
        check(conflicts == [fresh[1].id] && !view.hasMarkedText() && text(2).string == "alpha 日本語beta"
              && same.blocks[1].plainText == "alpha 日本語beta", "an outside edit of the marked block keeps the local candidate")
        same.undo()
        check(same.blocks[1].plainText == "alpha beta" && !same.canUndo, "Undo after an outside conflict removes the candidate once")

        let removed = show(rows)
        let doomed = place(2, 6)
        mark(doomed)
        removed.applyRemote([removed.blocks[0], removed.blocks[2]])
        check(removed.blocks.map(\.plainText) == ["North", "South"] && text(2).string == "South"
              && !removed.hasPendingChanges && !doomed.hasMarkedText() && removed.markedText == nil,
              "deleting the marked block leaves its neighbours intact")
    }

    private func checkCompositionSaves(_ check: (Bool, String) -> Void) async {
        let model = AppModel()
        guard let db = model.workspace else { return check(false, "composition save test needs a workspace") }
        do {
            let a = try db.createPage(title: "Route", blocks: [Block(.paragraph, "North")])
            let b = try db.createPage(title: "Bridge", blocks: [Block(.paragraph, "South")])
            await model.reloadPages()
            await model.open(a.id)
            guard let first = model.editor else { return check(false, "composition needs a page") }
            editor.show(first, title: model.title, editedAt: nil)
            mark(place(1, 0))
            await model.open(b.id)
            guard let second = model.editor else { return check(false, "composition needs the next page") }
            editor.show(second, title: model.title, editedAt: nil)
            check(try db.blocks(pageID: a.id).first?.plainText == "日本語North", "page switch saves marked text to its own page")
            mark(place(1, 0))
            model.flushNow()
            let reopened = try Workspace(url: db.url)
            check(try reopened.blocks(pageID: b.id).first?.plainText == "日本語South", "quit saves marked text before reopening")
        } catch {
            check(false, "saving a composition failed: \(error)")
        }
    }

    private func checkCompositionUndo(_ check: (Bool, String) -> Void) {
        for length in [0, 4] {
            let state = show([Block(.paragraph, "alpha beta gamma")])
            let view = place(1, 6)
            let before = NSRange(location: 6, length: length)
            view.setSelectedRange(before)
            mark(view)
            view.insertText("日本語", replacementRange: NSRange(location: NSNotFound, length: 0))
            state.undo()
            check(state.blocks[0].plainText == "alpha beta gamma" && text(1).selectedRange() == before && !state.canUndo,
                  "Undo composition restores initial selection length \(length), got \(text(1).selectedRange())")
        }
    }

    @objc private func observeTyping(_ notice: Notification) {
        if let view = notice.object as? BlockTextView, view.window === self {
            view.identifier = NSUserInterfaceItemIdentifier("receivedTyping")
        }
    }

    private func checkFirstKey(_ check: (Bool, String) -> Void) {
        let state = show([Block(.paragraph, "alpha "), Block(.paragraph, "beta gamma")])
        drag(point(1, 3), [point(2, 4)])
        let range = state.selection
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(observeTyping), name: NSText.didChangeNotification, object: nil)
        defer { center.removeObserver(self, name: NSText.didChangeNotification, object: nil) }
        key("n", 45)
        let view = firstResponder as? BlockTextView
        check(view?.identifier?.rawValue == "receivedTyping" && view?.string == "alpn gamma",
              "the real block text view handles the first key of range replacement")
        state.undo()
        check(state.blocks.count == 2 && state.selection == range && !state.canUndo, "first key replacement takes one Undo")
        key("", 14, .option)
        check(firstResponder is BlockTextView, "a dead key starts on the real text view")
        if let target = firstResponder as? NSTextView {
            target.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            target.insertText("日本語", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        check(state.blocks.first?.plainText == "alp日本語 gamma", "marked input finishes at the join")
        state.undo()
        check(state.blocks.count == 2 && state.selection == range && !state.canUndo, "one Undo restores the range after a dead key")
    }

    private func checkOldSelection(_ check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let state = show([Block(.paragraph, "The path runs east."), Block(.paragraph, "Cross the bridge."),
                          Block(.paragraph, "Look for the mill.")])
        drag(point(1, 1), [point(1, 12)])
        check(text(1).selectedRange().length == 11, "ordinary drag selects one phrase")
        drag(point(2, 3), [point(3, 7)])
        snapshot("input-selection", editor.scrollView, nil)
        check(text(1).selectedRange().length == 0 && state.selection?.spansBlocks == true, "a new range clears the old native selection")
        drag(point(1, 5), [point(2, 8)])
        check(state.selection?.anchor.offset == 5 && state.selection?.anchor.blockID == state.blocks[0].id &&
              state.selection?.end.offset == 8, "press inside the old phrase starts a fresh drag")
        key("\u{1b}", 53)
        drag(point(3, 6), [point(1, 4)])
        check(state.selection?.anchor.offset == 6 && state.selection?.end.offset == 4 && state.selection?.spansBlocks == true,
              "first drag after Escape starts from the press")
    }

    private func checkHighlightLayout(_ check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        let state = show([Block(.paragraph, "Along the river"), Block(.bullet, "Cross the footbridge"),
                          Block(.bullet, "Take the path through the meadow"), Block(.bullet, "Stop at the old mill")])
        drag(point(2, 3), [point(4, 9)])
        let table = editor.table
        guard let cell = text(3).superview as? TextBlockCell else { return check(false, "selected row is visible") }
        // AppKit may invalidate only the backing layer of a table cell.
        var redrawPending: Bool { cell.needsDisplay || cell.layer?.needsDisplay() == true }
        let before = cell.selectionLeft
        editor.scrollView.displayIfNeeded()
        key("\t", 48)
        table.layoutSubtreeIfNeeded()
        check(cell.selectionLeft > before && redrawPending, "indent redraws an unchanged highlight at its new position")
        snapshot("input-indent", editor.scrollView, nil)
        editor.scrollView.displayIfNeeded()
        let indented = cell.selectionLeft
        state.setSelectionType(.quote)
        table.layoutSubtreeIfNeeded()
        check(cell.selectionLeft != indented && redrawPending && cell.pageSelection != nil, "type change redraws a selected row")
        setContentSize(NSSize(width: 435, height: 400))
        editor.scrollView.layoutSubtreeIfNeeded()
        check(cell.pageSelection != nil && cell.frame.width <= 435, "resizing keeps the selected row in the text column")
        snapshot("input-quote", editor.scrollView, nil)

        let folded = show([Block(.paragraph, "Follow the path"), Block(.toggle, "Details", props: BlockProps(collapsed: true)),
                           Block(.paragraph, "Keep to the left", depth: 1), Block(.paragraph, "Cross the bridge")])
        drag(point(1, 4), [point(3, 9)])
        let range = folded.selection
        editor.toggleFolded(folded.blocks[1].id)
        table.layoutSubtreeIfNeeded()
        check(folded.selection == range && (text(3).superview as? TextBlockCell)?.pageSelection != nil &&
              (text(4).superview as? TextBlockCell)?.pageSelection?.end == 9, "opening a toggle highlights its children inside the range")
        snapshot("input-toggle", editor.scrollView, nil)
    }
}
#endif
