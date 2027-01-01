import AppKit
import FlotionCore
import FlotionEditor

struct RowSelection: Equatable {
    let start: Int?
    let end: Int?
    let active: Bool

    @MainActor var color: NSColor {
        active ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor
    }

    @MainActor func draw(in cell: FlippedCell) {
        let column = Theme.contentColumn(in: cell.bounds.width)
        let block = cell as? TextBlockCell
        let text = block?.blockTextView
        let left = block?.selectionLeft ?? column.x
        let right = column.x + column.width
        let bottom = cell.bounds.maxY
        color.setFill()
        func fill(_ x: CGFloat, _ y: CGFloat, _ maxX: CGFloat, _ maxY: CGFloat) {
            if maxX > x && maxY > y { NSRect(x: x, y: y, width: maxX - x, height: maxY - y).fill() }
        }
        guard let text, let window = cell.window, let offset = start ?? end else {
            return fill(left, 0, right, bottom)
        }
        let range = NSRange(location: min(offset, text.string.utf16.count), length: 0)
        let rect = text.firstRect(forCharacterRange: range, actualRange: nil)
        let caret = cell.convert(window.convertFromScreen(rect), from: nil)
        if start != nil {
            let last = text.firstRect(forCharacterRange: NSRange(location: text.string.utf16.count, length: 0), actualRange: nil)
            let continues = abs(rect.midY - last.midY) >= 4
            fill(caret.minX, caret.minY, right, continues ? caret.maxY : bottom)
            if continues { fill(left, caret.maxY, right, bottom) }
        } else {
            fill(left, 0, right, caret.minY)
            fill(left, caret.minY, caret.minX, caret.maxY)
        }
    }
}

//the table can recycle either endpoint while a page selection is active
final class PageSelectionInput: NSTextView {
    weak var editor: EditorController?
    var slice: SelectedBlocks?
    var rows: ClosedRange<Int>?
    var endsInsideFold = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: window)
        }
    }

    @objc private func refresh() { editor?.paintSelection() }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        refresh()
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { editor?.paintSelection(inactive: true) }
        return accepted
    }
}

extension EditorController {
    func paintSelection(inactive: Bool = false) {
        let visible = table.rows(in: table.visibleRect)
        for row in visible.location..<NSMaxRange(visible) {
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? FlippedCell
            cell?.pageSelection = highlight(row: row, inactive: inactive)
        }
    }

    func highlight(row: Int, inactive: Bool = false) -> RowSelection? {
        guard let rows = pageInput.rows, rows.contains(row), let slice = pageInput.slice else { return nil }
        let active = !inactive && table.window?.isKeyWindow == true && table.window?.firstResponder === pageInput
        return RowSelection(start: row == rows.lowerBound ? slice.start : nil,
                            end: row == rows.upperBound && !pageInput.endsInsideFold ? slice.end : nil, active: active)
    }

    func syncPageSelection() {
        guard let state, let selected = state.selectedBlocks else {
            if pageInput.rows != nil {
                pageInput.rows = nil
                pageInput.slice = nil
                paintSelection()
            }
            return
        }
        let blocks = selected.blocks
        guard let first = blocks.first, let last = blocks.last,
              let i = state.index(of: first.id), var j = state.index(of: last.id) else { return }
        pageInput.endsInsideFold = row(ofBlock: j) == nil
        while j > i, row(ofBlock: j) == nil { j -= 1 }
        guard let lower = row(ofBlock: i), let upper = row(ofBlock: j) else { return }
        pageInput.slice = selected
        pageInput.rows = lower...upper
        clearSelection()
        closeSlashMenu()
        if pageInput.superview == nil {
            pageInput.editor = self
            pageInput.setAccessibilityLabel("Selected text")
            pageInput.drawsBackground = false
            pageInput.allowsUndo = false
            table.addSubview(pageInput)
        }
        if table.window?.firstResponder !== pageInput {
            let previous = table.window?.firstResponder as? BlockTextView
            table.window?.makeFirstResponder(pageInput)
            previous?.setSelectedRange(NSRange(location: 0, length: 0))
        }
        paintSelection()
        NSAccessibility.post(element: pageInput, notification: .selectedTextChanged)
    }

    func selectPageRange(from anchor: TextPoint, to end: TextPoint) {
        guard let state else { return }
        state.select(from: anchor, to: end)
        syncPageSelection()
        if state.focus != nil {
            applyFocus()
            state.select(from: anchor, to: end)
        }
    }
}
