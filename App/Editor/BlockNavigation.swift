import AppKit
import FlotionCore
import FlotionEditor

extension BlockTextView {
    //AppKit normally maps both Return and Shift Return to insertNewline
    private func handleLineBreak(_ event: NSEvent) -> Bool {
        guard !isTitle, !hasMarkedText(), event.charactersIgnoringModifiers == "\r",
              event.modifierFlags.intersection([.shift, .option, .control, .command]) == .shift else { return false }
        doCommand(by: #selector(NSResponder.insertLineBreak(_:)))
        return true
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText(), event.keyCode == 48 {
            finishComposition()
            return
        }
        if controller?.selectionKey(event, from: self) == true || handleLineBreak(event) { return }
        let start = controller?.state?.selection?.anchor
        super.keyDown(with: event)
        //NSTextView reports only the sorted range. Keep the fixed end for the next Shift arrow.
        if event.modifierFlags.contains(.shift), (123...126).contains(event.keyCode),
           let start, start.blockID == blockID, window?.firstResponder === self {
            let range = selectedRange()
            let end = start.offset == range.location ? NSMaxRange(range) : range.location
            controller?.state?.select(from: start, to: TextPoint(blockID: blockID, offset: end))
        }
    }

    override func interpretKeyEvents(_ events: [NSEvent]) {
        if events.count == 1, handleLineBreak(events[0]) { return }
        super.interpretKeyEvents(events)
    }

    func caretRect(at offset: Int) -> NSRect {
        firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
    }

    func insertion(atX x: CGFloat, y: CGFloat) -> Int {
        guard let window else { return 0 }
        let point = window.convertPoint(fromScreen: NSPoint(x: x, y: y))
        return characterIndexForInsertion(at: convert(point, from: nil))
    }
}

extension EditorController {
    //keep the original screen column until something other than a vertical arrow moves the caret
    func navigate(from text: BlockTextView, command: Selector) -> Bool {
        guard let state else { return false }
        let range = text.selectedRange()
        let column = verticalColumn
        verticalColumn = nil
        let direction: Int
        var x: CGFloat?
        switch command {
        case #selector(NSResponder.moveToBeginningOfDocument(_:)):
            return moveCaret(to: 0, atEnd: false)
        case #selector(NSResponder.moveToEndOfDocument(_:)):
            return moveCaret(to: textRow(from: endRow, direction: -1) ?? 0, atEnd: true)
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveWordLeft(_:)),
             #selector(NSResponder.moveToBeginningOfParagraph(_:)):
            guard range.length == 0, range.location == 0 else { return false }
            direction = -1
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveWordRight(_:)),
             #selector(NSResponder.moveToEndOfParagraph(_:)):
            guard range.length == 0, range.location == text.string.utf16.count else { return false }
            direction = 1
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            guard range.length == 0 else { return false }
            direction = command == #selector(NSResponder.moveUp(_:)) ? -1 : 1
            let caret = text.caretRect(at: range.location)
            let target = column ?? caret.minX
            if !text.caretIsOnEdgeLine(first: direction < 0) {
                let y = caret.midY - CGFloat(direction) * text.blockStyle.lineHeight
                return placeCaret(in: text, at: text.insertion(atX: target, y: y), column: target)
            }
            x = target
        default:
            return false
        }

        let row = text.isTitle ? 0 : state.index(of: text.blockID).flatMap(row(ofBlock:))
        guard let row else { return false }
        if let next = textRow(from: row, direction: direction) {
            return moveCaret(to: next, atEnd: direction < 0, column: x)
        }
        if command == #selector(NSResponder.moveDown(_:)), let i = blockIndex(ofRow: row),
           i == state.blocks.count - 1, state.blocks[i].type == .code {
            state.insertBlock(Block(type: .paragraph, depth: state.blocks[i].depth), after: text.blockID)
            return true
        }
        return false
    }

    func textRow(from row: Int, direction: Int) -> Int? {
        guard let state else { return nil }
        var next = row + direction
        while let i = blockIndex(ofRow: next) {
            if state.blocks[i].type.hasText { return next }
            next += direction
        }
        return next == 0 ? 0 : nil
    }

    private func moveCaret(to row: Int, atEnd: Bool, column: CGFloat? = nil) -> Bool {
        //only reveal the edge we are entering, even when the row is taller than the viewport
        let rect = table.rect(ofRow: row)
        table.scrollToVisible(NSRect(x: rect.minX, y: atEnd ? rect.maxY - 1 : rect.minY, width: 1, height: 1))
        table.layoutSubtreeIfNeeded()
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
        guard let text = (cell as? TextBlockCell)?.blockTextView ?? (cell as? TitleCell)?.textView else { return false }
        cell?.layoutSubtreeIfNeeded()
        let edge = atEnd ? text.string.utf16.count : 0
        let offset = column.map { text.insertion(atX: $0, y: text.caretRect(at: edge).midY) } ?? edge
        return placeCaret(in: text, at: offset, column: column)
    }

    private func placeCaret(in text: BlockTextView, at offset: Int, column: CGFloat?) -> Bool {
        guard let window = text.window, window.firstResponder === text || window.makeFirstResponder(text) else { return false }
        text.setSelectedRange(NSRange(location: offset, length: 0))
        state?.focus = Focus(blockID: text.blockID, offset: offset)
        verticalColumn = column
        text.scrollToVisible(text.convert(window.convertFromScreen(text.caretRect(at: offset)), from: nil))
        return true
    }
}
