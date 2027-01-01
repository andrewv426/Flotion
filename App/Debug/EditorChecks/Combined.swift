#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelectionWindow {
    func checkCombined(model: AppModel, check: (Bool, String) -> Void) async {
        defer { orderOut(nil) }
        let page = show([Block()])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let url = "https://example.org/walk"
        board.setString("Take the river path to the mill.", forType: .string)
        board.setString("<p>Take the <a href=\"\(url)\">river path</a> to the <a href=\"https://example.org/mill\">mill</a>.</p>", forType: .html)
        var opened: [String] = []
        editor.openLink = { opened.append($0.absoluteString) }
        check(place(1, 0).paste(from: board) && page.blocks[0].runs.filter { $0.link != nil }.count == 2,
              "combined web selection keeps both links")
        drag(point(1, 11), [])
        check(opened == [url], "combined clicking a pasted web link opens its own address once")

        let find = PageFind()
        editor.find = find
        find.field.frame = NSRect(x: 300, y: 8, width: 180, height: 26)
        contentView?.addSubview(find.field)
        let label = place(1, 0)
        let range = (label.string as NSString).range(of: "river")
        label.setSelectedRange(range)
        let original = label.attributedString().copy() as? NSAttributedString
        find.open()
        await Task.yield()
        displayIfNeeded()
        check(label.selectedRange().length == 0, "combined Find clears the previous selection highlight")
        check(find.current?.blockIndex == 0 && find.current?.range == range && find.field.stringValue == "river" && find.editing,
              "combined Find matches the selected word inside a pasted link")
        check(label.attributedString() == original && page.blocks[0].runs.first(where: { $0.link != nil })?.link == url,
              "combined Find preserves the link and formatting")
        FormatMenu.shared.update(in: self)
        await Task.yield()
        let view = NSApp.mainMenu?.item(withTitle: "View")?.submenu
        if let view { view.delegate?.menuNeedsUpdate?(view) }
        check(view?.item(withTitle: "Search Pages")?.keyEquivalent == "k" && !EditorController.editLink(in: self),
              "combined Command-K belongs to Search Pages while the Find field has focus")
        find.finish()
        check(firstResponder === label && label.selectedRange() == range && EditorController.editLink(in: self) &&
              editor.linkField?.address.stringValue == url, "combined Command-K edits the matched link after leaving Find")
        editor.linkField?.close()
        find.field.removeFromSuperview()
        let replaced = show([Block(.paragraph, "Take north"), Block(.paragraph, "trail today.")])
        drag(point(1, 5), [point(2, 5)])
        let selection = replaced.selection
        for character in "**east**" { key(String(character), character == "*" ? 28 : 0) }
        check(replaced.blocks.count == 1 && replaced.blocks[0].runs == [TextRun("Take "), TextRun("east", marks: .bold), TextRun(" today.")],
              "combined typed bold replaces a selection across blocks")
        replaced.undo()
        check(replaced.blocks.first?.plainText == "Take **east** today.", "combined Undo restores the typed delimiters")
        while replaced.canUndo { replaced.undo() }
        check(replaced.blocks.count == 2 && replaced.selection == selection, "combined Undo restores the cross-block selection")

        func compose(_ text: String, in view: BlockTextView) {
            view.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let japanese = "日本語"
        let linked = Block(runs: [TextRun("map", link: url)])
        let link = show([linked])
        let caret = place(1, 1)
        compose(japanese, in: caret)
        check(FormatSelection(in: self).canLink, "combined Command-K can edit a link during composition")
        check(EditorController.editLink(in: self) && !caret.hasMarkedText() && editor.linkField?.address.stringValue == url &&
              link.blocks[0].runs == [TextRun("m日本語ap", link: url)], "combined link field commits Japanese inside the link")
        editor.linkField?.close()
        let raw = show([Block(.paragraph, "**日本語*")])
        let end = place(1, 6)
        compose("*", in: end)
        end.insertText("*", replacementRange: end.markedRange())
        check(raw.blocks[0].runs == [TextRun("**日本語**")], "combined composition ending in a delimiter stays literal")
        let beside = show([Block(.paragraph, "日本**")])
        let edge = place(1, 4)
        compose(japanese, in: edge)
        edge.unmarkText()
        check(beside.blocks[0].runs == [TextRun("日本**日本語")], "combined marked input beside delimiters commits literally")
        let fromLink = show([linked, Block(.paragraph, "old town")])
        drag(point(1, 1), [point(2, 3)])
        key("x", 7)
        check(fromLink.blocks.count == 1 && fromLink.blocks[0].runs == [TextRun("m", link: url), TextRun("x town")],
              "combined typing over a range starting inside a link keeps the prefix linked")
        fromLink.undo()
        check(fromLink.blocks.count == 2 && fromLink.blocks[0].runs == linked.runs, "combined Undo restores the linked range")

        let refresh = show([linked, Block(.paragraph, "path")])
        contentView?.addSubview(find.field)
        find.field.stringValue = "path"
        find.open()
        let editing = place(1, 1)
        compose(japanese, in: editing)
        var changed = refresh.blocks
        var above = Block(.paragraph, "path")
        above.position = 1
        changed.insert(above, at: 0)
        changed[2].runs = [TextRun("road")]
        refresh.applyRemote(changed)
        displayIfNeeded()
        check(find.matches.count == 1 && find.current?.blockID == above.id && find.current?.blockIndex == 0 &&
              text(2) === editing && editing.hasMarkedText() && editing.string == "m日本語ap",
              "combined Find follows outside edits while a linked row moves during composition")
        check(EditorController.editLink(in: self) && editor.linkField?.address.stringValue == url &&
              refresh.blocks[1].runs == [TextRun("m日本語ap", link: url)],
              "combined link field targets the moved row and commits the candidate")
        changed = refresh.blocks
        changed.removeFirst()
        refresh.applyRemote(changed)
        check(editor.linkField == nil && find.matches.isEmpty && refresh.blocks[0].runs == [TextRun("m日本語ap", link: url)],
              "combined another outside edit closes the link field and clears stale Find results")
        find.dismiss()
        find.field.removeFromSuperview()

        let titled = show([Block(.paragraph, "North")])
        editor.table.scrollRowToVisible(0)
        editor.table.layoutSubtreeIfNeeded()
        guard let title = (editor.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TitleCell)?.textView else {
            return check(false, "combined title available")
        }
        makeFirstResponder(title)
        title.setSelectedRange(NSRange(location: 6, length: 0))
        compose(japanese, in: title)
        var fresh = titled.blocks
        fresh[0].runs = [TextRun("South")]
        titled.applyRemote(fresh)
        check(editor.title == "River 日本語walk" && titled.blocks == fresh && titled.markedText == nil,
              "combined title keeps Japanese when a block changes from outside")
        titled.undo()
        check(editor.title == "River walk" && titled.blocks == fresh && !titled.canUndo,
              "combined title Undo removes the composition once and keeps outside edits")

        guard let controller = model.pageFind.editor, let state = model.editor, let main = controller.table.window,
              let i = state.blocks.firstIndex(where: { $0.type.hasText }), let row = controller.row(ofBlock: i) else {
            return check(false, "combined main editor attached")
        }
        let previous = model.ai?.isPanelOpen
        for command in ["f", "k", "j"] {
            controller.table.scrollRowToVisible(row)
            controller.table.layoutSubtreeIfNeeded()
            guard let view = (controller.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TextBlockCell)?.blockTextView else {
                return check(false, "combined main text view")
            }
            main.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            let before = state.blocks[i].plainText
            compose(japanese, in: view)
            FormatMenu.shared.update(in: main)
            await Task.yield()
            let menu = NSApp.mainMenu?.item(withTitle: command == "f" ? "Edit" : "View")?.submenu
            if let menu {
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
            }
            let item = menu?.items.firstIndex { $0.keyEquivalent == command && $0.keyEquivalentModifierMask == .command }
            if let item { menu?.performActionForItem(at: item) }
            await Task.yield()
            let active = command == "f" ? model.pageFind.isOpen : command == "k" ? model.showQuickFind : model.ai?.isPanelOpen != previous
            check(item != nil && active && !view.hasMarkedText() && state.blocks[i].plainText == japanese + before,
                  "combined Japanese committed on Command-" + command)
            view.finishComposition()
            model.pageFind.dismiss()
            model.showQuickFind = false
            if let previous { model.ai?.isPanelOpen = previous }
            state.undo()
            await Task.yield()
        }
        FormatMenu.shared.update(in: NSApp.keyWindow)
    }
}
#endif
