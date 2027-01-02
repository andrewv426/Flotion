#if DEBUG || SELFTEST
import AppKit
import FlotionAI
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
        let searchField = fieldEditor()?.delegate as? NSTextField
        check(searchField?.accessibilityIdentifier() == "quick-find-field" &&
              searchField?.accessibilityLabel() == "Search pages" && searchField?.placeholderString == "Search pages",
              "page search identifies its field to accessibility clients")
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
        ai.applyInspection(AccountInspection(status: .signedOut, models: []), for: ai.selectedModel.service)
        ai.isPanelOpen = true
        await update()
        check(window.firstResponder === note, "opening a signed-out assistant leaves the note focused")
        ai.isPanelOpen = false
        await update()
        await ai.refreshStatus()
        ai.draft = "Draft"
        ai.isPanelOpen = true
        await update()
        check(fieldEditor()?.selectedRange() == NSRange(location: 5, length: 0), "opening the assistant puts the caret after the draft")
        if fieldEditor() != nil { window.key("s", 1) }
        await update()
        check(ai.draft == "Drafts", "the first letter appends to the draft")
        window.makeFirstResponder(note)
        ai.compose("Add a figure")
        await update()
        let end = NSRange(location: ai.draft.utf16.count, length: 0)
        check(fieldEditor()?.string == "Drafts\nAdd a figure" && fieldEditor()?.selectedRange() == end,
              "a new compose request refocuses the end of the prefilled draft")
        ai.isPanelOpen = false
        await update()
        check(window.firstResponder === note && note.selectedRange() == caret, "closing the assistant returns the note caret")

        // AppKit can detach the field editor before or after the next main queue turn.
        let original = note.string
        var restored = 0
        var draftsAtEnd = 0
        for turn in 0..<20 {
            window.makeFirstResponder(note)
            note.setSelectedRange(range)
            let search = turn.isMultiple(of: 2)
            if search { model.showQuickFind = true } else { ai.isPanelOpen = true }
            await update()
            guard let input = fieldEditor(), let field = input.delegate as? NSTextField else {
                return check(false, "the panel owns the field editor before closing")
            }
            if !search && input.selectedRange() == end { draftsAtEnd += 1 }
            if turn == 0 {
                input.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0),
                                    replacementRange: NSRange(location: NSNotFound, length: 0))
                check(input.hasMarkedText(), "search has an unfinished composition")
                let commands = [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))]
                check(commands.allSatisfy { field.delegate?.control?(field, textView: input, doCommandBy: $0) == false }
                      && model.showQuickFind, "Return and Escape belong to the input method during composition")
            }
            if !search { ai.isPanelOpen = false }
            else if turn.isMultiple(of: 4) { model.showQuickFind = false }
            else { window.key("\u{1b}", 53) }
            // Forcing layout here would detach the field early and mask the race.
            try? await Task.sleep(for: .milliseconds(90))
            if field.window == nil && window.firstResponder === note && note.selectedRange() == range { restored += 1 }
        }
        check(draftsAtEnd == 10, "reopening chat keeps the caret after the draft (\(draftsAtEnd)/10)")
        check(restored == 20, "the selected word regains focus after the panel detaches (\(restored)/20)")
        check(note.string == original && !note.hasMarkedText(), "closing search keeps unfinished composition out of the note")

        ai.isPanelOpen = true
        await update()
        table.scrollRowToVisible(0)
        guard let title = (table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TitleCell)?.textView else {
            return check(false, "the page title is available")
        }
        window.makeFirstResponder(title)
        title.setSelectedRange(NSRange(location: 4, length: 0))
        ai.isPanelOpen = false
        await update()
        check(window.firstResponder === title && title.selectedRange().location == 4, "closing chat leaves the title caret alone")
        for target in [note, title] {
            model.showQuickFind = true
            await update()
            window.makeFirstResponder(target)
            model.showQuickFind = false
            await update()
            check(window.firstResponder === target, "closing search leaves the focused \(target.isTitle ? "title" : "note") alone")
        }
        ai.isPanelOpen = true
        await update()
        model.pageFind.open()
        await update()
        let findEditor = model.pageFind.field.currentEditor()
        ai.isPanelOpen = false
        await update()
        check(findEditor != nil && window.firstResponder === findEditor, "closing chat leaves Find in charge of the keyboard")
        model.pageFind.finish()
        await update()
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

        // A second Undo after clearing the field must leave the edit behind the panel alone.
        window.makeFirstResponder(note)
        note.setSelectedRange(caret)
        note.insertText("Q", replacementRange: caret)
        let edited = state.blocks[0].plainText
        check(edited == "Q" + original, "the note has an edit to undo")
        for search in [true, false] {
            ai.draft = ""
            if search { model.showQuickFind = true } else { ai.isPanelOpen = true }
            await update()
            if fieldEditor() != nil { window.key("w", 13) }
            await update()
            model.undo(in: window)
            model.undo(in: window)
            check(fieldEditor()?.string == "" && state.blocks[0].plainText == edited,
                  "Undo twice in \(search ? "search" : "chat") leaves the note unchanged")
            model.redo(in: window)
            check(fieldEditor()?.string == "w" && state.blocks[0].plainText == edited,
                  "Redo restores only the \(search ? "query" : "draft")")
            if search { model.showQuickFind = false } else { ai.isPanelOpen = false }
            await update()
        }
        model.undo(in: window)
        check(state.blocks[0].plainText == original, "Undo in the note still removes its edit")

        // The loaded page is the second result. Give the outgoing note its own identity
        // so Return must load the page from the workspace, even with just one saved page.
        guard let page = model.pages.first(where: { $0.id == model.selectedPageID }) else {
            return check(false, "page search needs a recent page")
        }
        let other = Page(title: "North", updatedAt: .distantFuture)
        model.selectedPageID = other.id
        model.pages = [other, page, Page(title: "South", updatedAt: .distantPast)]
        window.makeFirstResponder(note)
        note.setSelectedRange(range)
        model.showQuickFind = true
        await update()
        if fieldEditor() != nil {
            window.key("\u{f701}", 125)
            window.key("\u{f701}", 125)
            window.key("\u{f700}", 126)
            window.key("\r", 36)
        }
        await update()
        check(!model.showQuickFind && model.selectedPageID == page.id && model.editor !== state,
              "arrows and Return open the chosen page")
        check(window.firstResponder !== note && model.editor?.selection == nil, "opening another page leaves the old selection behind")
    }
}
#endif
