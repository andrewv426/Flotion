import AppKit
import FlotionEditor

extension BlockTextView {
    override func mouseDown(with event: NSEvent) {
        selectedEmptyBlock = false
        if isTitle, let editor = controller, editor.pageInput.rows != nil {
            editor.state?.focus = nil
            editor.syncPageSelection()
        }
        guard !isTitle, !hasMarkedText(), let editor = controller, let state = editor.state, let window,
              !event.modifierFlags.contains(.control) else { return super.mouseDown(with: event) }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let shift = event.modifierFlags.contains(.shift)
        let anchor = shift && state.focus?.isTitle != true ? state.selection?.anchor : nil
        if !shift {
            if editor.pageInput.rows != nil {
                state.focus = nil
                editor.syncPageSelection()
            }
            //let AppKit handle links and dragging existing selected text
            if (event.clickCount == 1 && NSLocationInRange(index, selectedRange())) ||
                (index < string.utf16.count && textStorage?.attribute(.link, at: index, effectiveRange: nil) != nil) {
                return super.mouseDown(with: event)
            }
        }
        //peek before NSTextView starts its private tracking loop. ordinary clicks stay native
        let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
        if !shift, window.nextEvent(matching: mask, until: .distantFuture, inMode: .eventTracking, dequeue: false)?.type != .leftMouseDragged {
            super.mouseDown(with: event)
            state.focus = Focus(blockID: blockID, offset: selectedRange().location, length: selectedRange().length)
            return
        }
        let clicks = event.clickCount
        let initial = selectionUnit(at: index, clicks: clicks)
        let origin = blockID
        guard let i = state.index(of: origin) else { return }
        var point = event.locationInWindow
        var scroll = false
        repeat {
            let deadline = scroll ? Date(timeIntervalSinceNow: 1.0 / 60) : Date.distantFuture
            let next = window.nextEvent(matching: mask, until: deadline, inMode: .eventTracking, dequeue: true)
            point = next?.locationInWindow ?? point
            let table = editor.table
            var hit = table.convert(point, from: nil)
            let visible = table.visibleRect
            let distance = hit.y - min(visible.maxY, max(visible.minY, hit.y))
            scroll = distance != 0 && next?.type != .leftMouseUp
            if scroll {
                table.scroll(NSPoint(x: visible.minX, y: visible.minY + min(48, max(-48, distance))))
                table.layoutSubtreeIfNeeded()
                hit = table.convert(point, from: nil)
            }
            hit.x = min(table.visibleRect.maxX - 1, max(table.visibleRect.minX, hit.x))
            hit.y = min(table.visibleRect.maxY - 1, max(table.visibleRect.minY, hit.y))
            hit.y = min(table.rect(ofRow: editor.endRow - 1).maxY - 1, max(table.rect(ofRow: 1).minY, hit.y))
            let row = table.row(at: hit)
            if let j = editor.blockIndex(ofRow: row) {
                let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TextBlockCell
                let unit = cell?.blockTextView.selectionUnit(at: hit, in: table, clicks: clicks) ?? NSRange(location: 0, length: 0)
                let forward = i < j || (i == j && unit.location >= initial.location)
                let fixed = anchor ?? TextPoint(blockID: origin, offset: forward ? initial.location : NSMaxRange(initial))
                let end = TextPoint(blockID: state.blocks[j].id, offset: forward ? NSMaxRange(unit) : unit.location)
                editor.selectPageRange(from: fixed, to: end)
            }
            if next?.type == .leftMouseUp { break }
        } while window.isVisible
    }

    private func selectionUnit(at point: NSPoint, in table: NSTableView, clicks: Int) -> NSRange {
        let local = convert(point, from: table)
        let index = local.y < 0 ? 0 : local.y >= bounds.height ? string.utf16.count : characterIndexForInsertion(at: local)
        return selectionUnit(at: index, clicks: clicks)
    }

    private func selectionUnit(at index: Int, clicks: Int) -> NSRange {
        let range = NSRange(location: index, length: 0)
        guard clicks > 1 else { return range }
        return selectionRange(forProposedRange: range, granularity: clicks == 2 ? .selectByWord : .selectByParagraph)
    }
}
