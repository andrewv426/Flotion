#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import FlotionEditor

extension SelectionWindow {
    func checkLinks(check: (Bool, String) -> Void, snapshot: (String, NSView?, URL?) -> Void) {
        defer { orderOut(nil) }
        let url = "https://example.org/trails"
        let label = Block(runs: [TextRun("North", marks: .bold, link: url), TextRun(" trail", link: url)])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString(url, forType: .string)
        let paste = show([Block(.paragraph, "North trail")])
        let text = place(1, 0)
        text.setSelectedRange(NSRange(location: 0, length: 11))
        _ = text.paste(from: board)
        check(paste.blocks[0].runs == [TextRun("North trail", link: url)], "one address links the selected label")
        paste.undo()
        check(paste.blocks[0].plainText == "North trail", "undo link paste restores the original text")
        let bare = show([Block()])
        _ = place(1, 0).paste(from: board)
        check(bare.blocks[0].runs == [TextRun(url, link: url)], "one address pasted alone becomes a link")
        for (input, accepted) in [("  " + url + "\n", true), (url + "\n" + url, false), ("See " + url, false)] {
            board.clearContents()
            board.setString(input, forType: .string)
            let state = show([Block()])
            let pasted = Clipboard.pasteAddress(from: board, into: state, at: Focus(blockID: state.blocks[0].id, offset: 0))
            check(pasted == accepted && (!pasted || state.blocks[0].runs == [TextRun(url, link: url)]),
                  "one address with surrounding whitespace: " + input.debugDescription)
        }
        for word in ["README.md", "notes.txt", "main.swift", "3.14", "v1.2.3", "192.168.0.1", "e.g", "Mr.Smith"] {
            board.clearContents()
            board.setString(word, forType: .string)
            board.setString(url, forType: .URL)
            let page = show([Block(.paragraph, "Label")])
            let view = place(1, 0)
            view.setSelectedRange(NSRange(location: 0, length: 5))
            _ = view.paste(from: board)
            check(page.blocks[0].runs == [TextRun(word)], "paste replaces the label with " + word)
            check(RichText.attributes(style: view.blockStyle, link: word)[.link] == nil, "no guessed destination for " + word)
        }
        board.clearContents()
        board.setString("file:///tmp/file", forType: .URL)
        check(!Clipboard.pasteAddress(from: board, into: bare, at: bare.focus), "ignore a file address")
        board.clearContents()
        board.setString(url, forType: .URL)
        check(Clipboard.pasteAddress(from: board, into: bare, at: bare.focus), "accept a web address without a string")
        board.clearContents()
        board.setString(url, forType: .string)
        for offset in [0, 3, 5, 11] {
            let page = show([label])
            place(1, offset).insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            let linked = page.blocks[0].runs.droppingUTF16Prefix(offset).first?.link
            check(linked == ((0 < offset && offset < 11) ? url : nil), "link typing at offset \(offset)")
        }
        let deleted = show([label])
        let view = place(1, 0)
        view.setSelectedRange(NSRange(location: 0, length: 11))
        view.deleteBackward(nil)
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(deleted.blocks[0].runs.first?.link == nil, "deleting the label clears the destination")
        let split = show([label])
        place(1, 3).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check(split.blocks.count == 2 && split.blocks.allSatisfy { $0.runs.first?.link == url }, "Return links both halves")
        let page = show([Block(.paragraph, "Follow the river to the old stone bridge."), label,
                         Block(runs: [TextRun("South trail", link: "https://example.org/south")])])
        var tv = place(2, 3)
        let attrs = tv.attributedString().attributes(at: 1, effectiveRange: nil)
        check(attrs[.link] != nil && attrs[.toolTip] as? String == url, "native link and address tooltip")
        let spoken = tv.accessibilityAttributedString(for: NSRange(location: 1, length: 1))
        let keys = spoken?.attributes(at: 0, effectiveRange: nil).keys.map(\.rawValue) ?? []
        check(keys.contains("AXLink"), "accessibility exposes the link")
        check(tv.responds(to: NSSelectorFromString("editLink:")), "edit link command")
        guard let controller = tv.controller else { return check(false, "link test controller") }
        var opened: [URL] = []
        controller.openLink = { opened.append($0) }
        var copied: String?
        controller.copyLink = { copied = $0 }
        let point = self.point(2, 3)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let menu = tv.menu(for: event)
        check(menu?.items.map(\.title) == ["Open Link", "Edit Link…", "Copy Link", "Remove Link"], "link context actions")
        check(attrs[.cursor] as? NSCursor == .pointingHand, "pointing hand over the label")
        makeFirstResponder(nil)
        snapshot("link-rest", contentView, nil)
        // The system pointer is outside the off-screen window. Draw the cursor the link supplies.
        if let cursor = attrs[.cursor] as? NSCursor, let contentView {
            let pointer = NSImageView(image: cursor.image)
            let p = contentView.convert(point, from: nil)
            pointer.frame = NSRect(x: p.x - cursor.hotSpot.x,
                                   y: p.y - (contentView.isFlipped ? cursor.hotSpot.y : cursor.image.size.height - cursor.hotSpot.y),
                                   width: cursor.image.size.width, height: cursor.image.size.height)
            contentView.addSubview(pointer)
            snapshot("link-pointer", contentView, nil)
            pointer.removeFromSuperview()
        }
        drag(point, [])
        check(opened.map(\.absoluteString) == [url], "ordinary click opens the address once")
        let away = self.point(1, 5)
        func mouse(_ type: NSEvent.EventType, _ position: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: position, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(mouse(.leftMouseUp, away), atStart: true)
        sendEvent(mouse(.leftMouseDown, point))
        check(opened.count == 1, "release outside the label does not open it")
        drag(point, [self.point(2, 8)])
        check(tv.selectedRange().length == 5, "drag selects through a link")
        place(2, 1)
        drag(point, [], shift: true)
        check(tv.selectedRange() == NSRange(location: 1, length: 2), "Shift-click extends through a link")
        place(2, 3)
        drag(point, [])
        drag(point, [], clicks: 2)
        check(opened.count == 2, "second press does not open a link twice")

        func command(_ selector: Selector) {
            guard let field = controller.linkField else { return check(false, "link field is visible") }
            _ = field.control(field.address, textView: field.address.currentEditor() as? NSTextView ?? tv, doCommandBy: selector)
        }
        if let menu, menu.items.count == 4 {
            menu.update()
            menu.performActionForItem(at: 0)
            menu.performActionForItem(at: 2)
            check(opened.map(\.absoluteString) == [url, url, url] && copied == url, "open and copy target the clicked address")
        }
        let enter = #selector(NSResponder.insertNewline(_:))
        let cancel = #selector(NSResponder.cancelOperation(_:))
        place(2, 3)
        check(EditorController.editLink(in: self) && controller.linkField?.address.stringValue == url, "caret edits the entire link")
        displayIfNeeded()
        snapshot("link-field", contentView, nil)
        controller.linkField?.address.stringValue = "file:///etc/hosts"
        command(enter)
        check(controller.linkField?.address.stringValue == "file:///etc/hosts" && !page.canUndo, "invalid input remains editable")
        command(cancel)
        check(firstResponder === tv && tv.selectedRange().location == 3 && !page.canUndo, "Escape restores the caret")
        _ = tv.beginLink()
        controller.linkField?.address.stringValue = "example.com"
        command(enter)
        check(page.blocks[1].runs.allSatisfy { $0.link == "https://example.com" } && page.blocks[1].runs[0].marks == .bold,
              "link editing preserves marks and adds https")
        page.undo()
        tv = self.text(2)
        check(firstResponder === tv && tv.selectedRange().location == 3, "Undo restores focus in the refreshed row")
        check(page.blocks[1].runs == label.runs && page.focus?.offset == 3, "undo restores both runs and caret")
        _ = tv.beginLink()
        controller.linkField?.address.stringValue = ""
        command(enter)
        check(page.blocks[1].runs.allSatisfy { $0.link == nil }, "empty address removes the link")
        check(!EditorController.editLink(in: self), "unlinked caret falls back to search")
        tv = place(1, 0)
        let range = (tv.string as NSString).range(of: "old stone bridge")
        tv.setSelectedRange(range)
        _ = tv.beginLink()
        displayIfNeeded()
        snapshot("link-empty", contentView, nil)
        controller.linkField?.address.stringValue = "mailto:hello@example.org"
        command(enter)
        check(page.blocks[0].runs.filter { $0.link != nil }.plainText == "old stone bridge" && tv.selectedRange() == range,
              "Return links exactly the selection")
        let unicode = "https://example.org/日本"
        _ = tv.beginLink()
        controller.linkField?.address.stringValue = unicode
        command(enter)
        check(page.blocks[0].runs.contains { $0.link == unicode } && MarkdownCodec.render(page.blocks).contains(unicode),
              "field and Markdown keep the unencoded address")
        _ = tv.beginLink()
        check(controller.linkField?.address.stringValue == unicode, "reopen the original address")
        command(cancel)
        let tap = self.point(1, range.location + 2)
        if let copy = tv.menu(for: mouse(.rightMouseDown, tap)), copy.items.count == 4 {
            copy.update()
            copy.performActionForItem(at: 2)
        }
        check(copied == unicode, "Copy Link keeps the original address")
        _ = show(MarkdownCodec.parse("[notes](notes.md)"))
        let imported = place(1, 0)
        let count = opened.count
        drag(self.point(1, 2), [])
        check(opened.count == count && imported.attributedString().attribute(.toolTip, at: 0, effectiveRange: nil) as? String == "notes.md",
              "a relative address stays visible without opening a website")
        let walk = ["Meet at the station at nine.", "Cross the footbridge.", "Turn left along the river.",
                    "Keep to the lower path.", "Look for the old stone bridge.", "Follow the signs for the mill.",
                    "Take the path beside the weir.", "Return by the west bank."]
        _ = show(walk.map { Block(.paragraph, $0) } + [label])
        let bottom = place(9, 3)
        _ = bottom.beginLink()
        displayIfNeeded()
        snapshot("link-bottom", contentView, nil)
        command(cancel)
        let blocks = [Block(.paragraph, "First"), Block(.code, "literal"), Block(.paragraph, "Last")]
        let multi = show(blocks)
        let first = TextPoint(blockID: blocks[0].id, offset: 1), last = TextPoint(blockID: blocks[2].id, offset: 2)
        controller.selectPageRange(from: last, to: first)
        let before = multi.selection
        check(EditorController.editLink(in: self), "link command across rows")
        controller.linkField?.address.stringValue = url
        command(enter)
        func linksMatch() -> Bool {
            multi.blocks.flatMap(\.runs).filter { $0.link == url }.plainText == "irstLa" && multi.selection == before
        }
        check(linksMatch(), "link across rows skips code and keeps both ends")
        multi.undo()
        check(!multi.canUndo && multi.selection == before && multi.blocks.flatMap(\.runs).allSatisfy { $0.link == nil }, "one undo restores the range")
        _ = controller.pageInput.paste(from: board)
        check(linksMatch(), "one address across a range works like the link command")
        multi.undo()
        _ = controller.pageInput.paste(from: board, matchingStyle: true)
        check(multi.blocks.count == 1 && multi.blocks[0].runs.isPlain, "match style replaces the range without a link")
        for kind in [BlockType.code, .paragraph] {
            let plain = show([Block(type: kind)])
            _ = place(1, 0).paste(from: board, matchingStyle: kind == .paragraph)
            check(plain.blocks[0].runs.isPlain, "code and paste matching style stay literal")
        }
    }
}
#endif
