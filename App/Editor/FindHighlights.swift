import AppKit
import FlotionEditor

extension EditorController {
    func reveal(_ match: PageMatch) {
        guard let row = match.blockIndex < 0 ? 0 : row(ofBlock: match.blockIndex) else { return }
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true), let window = table.window else { return }
        var rect = table.rect(ofRow: row)
        if let text = (cell as? TextBlockCell)?.blockTextView ?? (cell as? TitleCell)?.textView {
            let line = text.firstRect(forCharacterRange: match.range, actualRange: nil)
            if line.height > 0 { rect = table.convert(window.convertFromScreen(line), from: nil) }
        } else if let figure = cell as? DiagramBlockCell {
            rect = table.convert(figure.titleLabel.frame, from: figure)
        }
        let room = min(64, table.visibleRect.height / 5)
        table.scrollToVisible(rect.insetBy(dx: 0, dy: -room))
    }
}

extension PageFind {
    func paint(_ cell: NSView, blockIndex: Int) {
        let overlay = cell.subviews.last as? FindHighlights
        // Matches are in document order. Only visit the part belonging to this row.
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].blockIndex < blockIndex { low = mid + 1 } else { high = mid }
        }
        guard low < matches.count, matches[low].blockIndex == blockIndex else {
            overlay?.removeFromSuperview()
            return
        }
        let view = overlay ?? FindHighlights(frame: cell.bounds)
        if overlay == nil {
            view.autoresizingMask = [.width, .height]
            cell.addSubview(view)
        }
        view.ranges = matches[low...].prefix { $0.blockIndex == blockIndex }.map(\.range)
        view.active = current?.blockIndex == blockIndex ? current?.range : nil
        view.needsDisplay = true
    }
}

/// A transparent layer above the code background and the page selection. No storage attributes.
private final class FindHighlights: NSView {
    var ranges: [NSRange] = []
    var active: NSRange?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let cell = superview else { return }
        let text = (cell as? TextBlockCell)?.blockTextView ?? (cell as? TitleCell)?.textView
        for range in ranges {
            (range == active ? Theme.accent.withAlphaComponent(0.28) : Theme.accentWash).setFill()
            if let text, let layout = text.textLayoutManager,
               let start = layout.location(layout.documentRange.location, offsetBy: range.location),
               let end = layout.location(start, offsetBy: range.length),
               let span = NSTextRange(location: start, end: end) {
                let origin = text.textContainerOrigin
                layout.enumerateTextSegments(in: span, type: .selection, options: .rangeNotRequired) { _, rect, _, _ in
                    self.convert(rect.offsetBy(dx: origin.x, dy: origin.y), from: text).fill()
                    return true
                }
            } else if let label = (cell as? DiagramBlockCell)?.titleLabel {
                let value = label.attributedStringValue
                guard NSMaxRange(range) <= value.length else { continue }
                let left = value.attributedSubstring(from: NSRange(location: 0, length: range.location)).size().width
                let width = value.attributedSubstring(from: range).size().width
                let rect = convert(label.bounds, from: label)
                NSRect(x: rect.minX + 2 + left, y: rect.minY, width: width, height: rect.height).intersection(rect).fill()
            }
        }
    }
}
