import AppKit
import FlotionEditor

extension BlockTextView {
    override func selectAll(_ sender: Any?) {
        if string.isEmpty, !selectedEmptyBlock {
            selectedEmptyBlock = true
            return
        }
        let range = selectedRange()
        if !isTitle, !hasMarkedText(), range.location == 0, range.length == string.utf16.count, let controller {
            controller.state?.selectAllBlocks()
            controller.syncPageSelection()
        } else {
            super.selectAll(sender)
        }
    }
}

extension PageSelectionInput {
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r", event.modifierFlags.intersection([.shift, .option, .control, .command]) == .shift {
            doCommand(by: #selector(insertLineBreak(_:)))
        } else if editor?.selectionKey(event) != true {
            // The first key, including a dead key, must reach the same input context as the rest.
            let modifiers = event.modifierFlags
            let text = event.charactersIgnoringModifiers ?? ""
            let printable = text.unicodeScalars.first.map { !CharacterSet.controlCharacters.contains($0) }
                ?? modifiers.contains(.option)
            if printable, modifiers.intersection([.command, .control, .function]).isEmpty,
               event.specialKey == nil, let view = beginTyping() {
                view.keyDown(with: event)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func selectAll(_ sender: Any?) {
        editor?.state?.selectAllBlocks()
        editor?.syncPageSelection()
    }
}

extension EditorController {
    func selectionKey(_ event: NSEvent, from view: BlockTextView? = nil) -> Bool {
        guard let state, view?.isTitle != true, view?.hasMarkedText() != true, slashMenu == nil else { return false }
        let flags = event.modifierFlags.intersection([.option, .command, .shift, .control])
        if flags == .command, event.charactersIgnoringModifiers == "a" {
            (view as NSTextView? ?? pageInput).selectAll(nil)
            return true
        }
        view?.selectedEmptyBlock = false
        let active = pageInput.rows != nil
        if active, event.keyCode == 53, let end = state.selection?.end {
            collapseRange(to: end)
            return true
        }
        guard (123...126).contains(event.keyCode), !flags.contains(.control) else { return false }
        let down = event.keyCode == 125
        let forward = down || event.keyCode == 124
        let vertical = event.keyCode >= 125
        let direction = forward ? 1 : -1
        if active, !flags.contains(.shift), let slice = pageInput.slice {
            let rows = slice.blocks
            guard let block = forward ? rows.last : rows.first else { return false }
            collapseRange(to: TextPoint(blockID: block.id, offset: forward ? slice.end : slice.start))
            return true
        }
        guard flags.contains(.shift) else { return false }
        let anchor: TextPoint
        let end: TextPoint
        if let view {
            let range = view.selectedRange()
            if let selection = state.selection, state.focus == Focus(blockID: view.blockID, offset: range.location, length: range.length) {
                anchor = selection.anchor
                end = selection.end
            } else {
                anchor = TextPoint(blockID: view.blockID, offset: forward ? range.location : NSMaxRange(range))
                end = TextPoint(blockID: view.blockID, offset: forward ? NSMaxRange(range) : range.location)
            }
        } else if let selection = state.selection {
            anchor = selection.anchor
            end = selection.end
        } else { return false }

        if flags.contains(.command), vertical, let block = forward ? state.blocks.last : state.blocks.first {
            selectPageRange(from: anchor, to: TextPoint(blockID: block.id, offset: forward ? block.runs.utf16Count : 0))
            if let rows = pageInput.rows { table.scrollRowToVisible(forward ? rows.upperBound : rows.lowerBound) }
            return true
        }
        guard let i = state.index(of: end.blockID), let row = row(ofBlock: i) else { return false }
        let block = state.blocks[i]
        let string = block.plainText as NSString
        let atEdge = end.offset == (forward ? string.length : 0)
        let lineMove = vertical && !flags.contains(.option)
        var column: CGFloat?
        var destination = end
        if lineMove, let text = view ?? selectionText(row: row, atEnd: forward) {
            let rect = text.caretRect(at: end.offset)
            let x = verticalColumn ?? rect.minX
            column = x
            let edge = text.caretRect(at: forward ? string.length : 0)
            if abs(edge.midY - rect.midY) >= 4 {
                guard active else { return false }
                let offset = text.insertion(atX: x, y: rect.midY - CGFloat(direction) * text.blockStyle.lineHeight)
                destination = TextPoint(blockID: end.blockID, offset: offset)
            }
        } else if !atEdge {
            guard active else { return false }
            let offset: Int
            if flags.contains(.command) || vertical {
                let line = string.lineRange(for: NSRange(location: end.offset, length: 0))
                offset = forward ? NSMaxRange(line) : line.location
            } else if flags.contains(.option) {
                offset = NSAttributedString(string: block.plainText).nextWord(from: end.offset, forward: forward)
            } else {
                let cluster = string.rangeOfComposedCharacterSequence(at: forward ? end.offset : end.offset - 1)
                offset = forward ? NSMaxRange(cluster) : cluster.location
            }
            destination = TextPoint(blockID: end.blockID, offset: offset)
        }
        if destination == end {
            guard let next = textRow(from: row, direction: direction), let j = blockIndex(ofRow: next) else { return true }
            let target = state.blocks[j]
            var offset = forward ? 0 : target.runs.utf16Count
            if let x = column, let text = selectionText(row: next, atEnd: !forward) {
                offset = text.insertion(atX: x, y: text.caretRect(at: offset).midY)
            } else if flags.contains(.command) || (vertical && flags.contains(.option)) {
                offset = forward ? target.runs.utf16Count : 0
            }
            destination = TextPoint(blockID: target.id, offset: offset)
        }
        selectPageRange(from: anchor, to: destination)
        if let i = state.index(of: destination.blockID), let target = self.row(ofBlock: i) { table.scrollRowToVisible(target) }
        verticalColumn = column
        return true
    }

    private func selectionText(row: Int, atEnd: Bool) -> BlockTextView? {
        let rect = table.rect(ofRow: row)
        table.scrollToVisible(NSRect(x: 0, y: atEnd ? rect.maxY - 1 : rect.minY, width: 1, height: 1))
        table.layoutSubtreeIfNeeded()
        return (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TextBlockCell)?.blockTextView
    }

    private func collapseRange(to point: TextPoint) {
        guard let state, let i = state.index(of: point.blockID) else { return }
        var target = i
        while target > 0, row(ofBlock: target) == nil { target -= 1 }
        let block = state.blocks[target]
        if block.type.hasText {
            state.focus = Focus(blockID: block.id, offset: target == i ? point.offset : block.runs.utf16Count)
        } else {
            let id = state.neighbour(of: block.id, direction: 1) ?? state.neighbour(of: block.id, direction: -1)
            state.focus = Focus(blockID: id ?? "", offset: 0)
        }
        syncPageSelection()
        applyFocus()
    }
}
