#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor
import SwiftUI

extension SelfTest {
    static func checkPanelFocus(_ check: (Bool, String) -> Void) async {
        let model = AppModel()
        await model.start()
        guard let ai = model.ai, let state = model.editor else { return check(false, "panel focus needs an open page") }
        let previous = ai.isPanelOpen
        ai.isPanelOpen = false
        defer { ai.isPanelOpen = previous }
        await ai.refreshStatus()
        let window = SelectionWindow.make()
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 1200, height: 700))
        let root = NSHostingView(rootView: RootView(model: model, showsSidebar: true))
        window.contentView = root
        func update() async {
            root.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(60))
            window.displayIfNeeded()
        }
        await update()
        guard let controller = model.pageFind.editor else { return check(false, "panel focus needs an editor") }
        let table = controller.table
        table.scrollRowToVisible(1)
        table.layoutSubtreeIfNeeded()
        guard state.blocks.count > 1,
              let note = (table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TextBlockCell)?.blockTextView else {
            return check(false, "panel focus needs a text block")
        }
        func fieldEditor() -> NSTextView? {
            guard let field = window.firstResponder as? NSTextView, field.isFieldEditor else { return nil }
            return field
        }
        let range = NSRange(location: 2, length: 3)
        window.makeFirstResponder(note)
        note.setSelectedRange(NSRange(location: 0, length: 0))
        model.showQuickFind = true
        await update()
        model.showQuickFind = false
        await update()
        check(window.firstResponder === note && note.selectedRange() == NSRange(location: 0, length: 0),
              "toggling page search returns a caret at the start of the note")
        window.makeFirstResponder(note)
        note.setSelectedRange(range)
        model.showQuickFind = true
        await update()
        check(fieldEditor() != nil, "page search takes the keyboard from a selected word")
        if fieldEditor() != nil { window.key("w", 13) }
        await update()
        check(fieldEditor()?.string == "w", "page search receives the first letter")
        if fieldEditor() != nil { window.key("\u{1b}", 53) }
        await update()
        check(!model.showQuickFind, "Escape closes page search")
        if model.showQuickFind { model.showQuickFind = false; await update() }
        check(window.firstResponder === note && note.selectedRange() == range, "closing page search returns the selected word")
        window.makeFirstResponder(note)
        let caret = NSRange(location: 0, length: 0)
        note.setSelectedRange(caret)
        ai.draft = "Draft"
        ai.isPanelOpen = true
        await update()
        check(fieldEditor()?.selectedRange() == NSRange(location: 5, length: 0), "opening the assistant puts the caret after the draft")
        if fieldEditor() != nil { window.key("s", 1) }
        await update()
        check(ai.draft == "Drafts", "the first letter appends to the draft")
        ai.isPanelOpen = false
        await update()
        check(window.firstResponder === note && note.selectedRange() == caret, "closing the assistant returns the note caret")
        controller.selectPageRange(from: TextPoint(blockID: state.blocks[0].id, offset: 1),
                                   to: TextPoint(blockID: state.blocks[1].id, offset: 2))
        let saved = state.selection
        for search in [true, false] {
            if search { model.showQuickFind = true } else { ai.isPanelOpen = true }
            await update()
            check(fieldEditor() != nil, "the panel takes the keyboard from a page selection")
            if search { model.showQuickFind = false } else { ai.isPanelOpen = false }
            await update()
            check(window.firstResponder is PageSelectionInput && state.selection == saved && saved?.spansBlocks == true,
                  "closing \(search ? "search" : "the assistant") returns the selection across blocks")
        }

        // Returning to the open page still expands its parent, so the chosen result is observable.
        guard var page = model.pages.first(where: { $0.id == model.selectedPageID }) else { return }
        let parent = Page(title: "North", updatedAt: .distantFuture)
        page.parentID = parent.id
        model.pages = [parent, page, Page(title: "South", updatedAt: .distantPast)]
        model.showQuickFind = true
        await update()
        if fieldEditor() != nil {
            window.key("\u{f701}", 125)
            window.key("\u{f701}", 125)
            window.key("\u{f700}", 126)
            window.key("\r", 36)
        }
        await update()
        check(!model.showQuickFind && model.expanded.contains(parent.id), "arrows and Return open the chosen page")
    }
}
#endif
