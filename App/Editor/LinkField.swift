import AppKit
import FlotionCore
import FlotionEditor

/// A single-line editor in the document window so that the selection stays visible.
final class LinkField: NSView, NSTextFieldDelegate {
    let address = NSTextField()
    private weak var editor: EditorController?
    private let local: Focus?
    private var monitor: Any?

    init(editor: EditorController, local: Focus?, value: String) {
        self.editor = editor
        self.local = local
        super.init(frame: NSRect(x: 0, y: 0, width: SlashMenuPresenter.width, height: 36))
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 8
        shadow.shadowColor = Theme.shadow
        self.shadow = shadow
        address.isBordered = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.usesSingleLineMode = true
        address.cell?.isScrollable = true
        address.placeholderAttributedString = NSAttributedString(string: "Paste or type a link",
                                                                 attributes: [.foregroundColor: Theme.quiet])
        address.setAccessibilityLabel("Link address")
        address.font = .systemFont(ofSize: 14)
        address.textColor = Theme.ink
        address.stringValue = value
        address.delegate = self
        addSubview(address)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        Theme.raised.setFill()
        outline.fill()
        Theme.rule.setStroke()
        outline.stroke()
    }

    func show(under line: NSRect) {
        guard let host = editor?.table.window?.contentView else { return }
        let available = host.bounds.insetBy(dx: 8, dy: 8)
        let width = min(bounds.width, available.width)
        let gap: CGFloat = 6
        let below = host.isFlipped ? line.maxY + gap : line.minY - gap - bounds.height
        let above = host.isFlipped ? line.minY - gap - bounds.height : line.maxY + gap
        let x = min(max(line.minX - 12, available.minX), available.maxX - width)
        let y = below < available.minY || below + bounds.height > available.maxY ? above : below
        frame = NSRect(x: x, y: y, width: width, height: bounds.height)
        address.frame = bounds.insetBy(dx: 12, dy: 8)
        host.addSubview(self)
        address.selectText(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            let dismissed = MainActor.assumeIsolated {
                guard let self else { return false }
                let sameWindow = event.window === self.window
                if sameWindow && self.bounds.contains(self.convert(event.locationInWindow, from: nil)) { return false }
                self.close()
                return sameWindow && event.type == .leftMouseDown
            }
            return dismissed ? nil : event
        }
    }

    func close(restore: Bool = true) {
        guard let editor, editor.linkField === self else { return }
        editor.linkField = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        address.delegate = nil
        removeFromSuperview()
        if restore {
            editor.applyFocus()
            editor.syncPageSelection()
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) { close() }

    func controlTextDidChange(_ obj: Notification) {
        address.textColor = Theme.ink
        address.setAccessibilityHelp(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(cancelOperation(_:)): close()
        case #selector(insertNewline(_:)):
            let text = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let destination = LinkAddress.fromField(text)
            if !text.isEmpty && destination == nil {
                address.textColor = .systemRed
                address.setAccessibilityHelp("Enter a web or email address.")
                return true
            }
            let state = editor?.state
            close()
            state?.setLink(destination, in: local)
        default: return false
        }
        return true
    }
}

extension EditorController {
    static func editLink(in window: NSWindow?) -> Bool {
        if let view = window?.firstResponder as? BlockTextView { return view.beginLink() }
        if let input = window?.firstResponder as? PageSelectionInput {
            return input.editor?.showLinkField() == true
        }
        return false
    }

    func showLinkField(in local: Focus? = nil) -> Bool {
        guard let state, let host = table.window?.contentView, let window = table.window else { return false }
        state.markedText?.commit()
        let ranges = state.formattingRanges(in: local)
        guard !ranges.isEmpty else { return false }
        let visible = table.rows(in: table.visibleRect)
        var anchor: NSRect?
        var label: BlockTextView?
        var value: String?
        var mixed = false
        for (i, span) in ranges {
            let selected = state.blocks[i].runs.droppingUTF16Prefix(span.lowerBound).splitUTF16(at: span.count).0
            for run in selected {
                if run.link == nil || (value != nil && run.link != value) { mixed = true }
                value = run.link
            }
            if anchor == nil, let row = row(ofBlock: i), NSLocationInRange(row, visible),
               let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TextBlockCell {
                let rect = cell.blockTextView.firstRect(forCharacterRange: NSRange(span), actualRange: nil)
                label = cell.blockTextView
                anchor = host.convert(window.convertFromScreen(rect), from: nil)
            }
        }
        let field = LinkField(editor: self, local: local, value: mixed ? "" : value ?? "")
        closeSlashMenu()
        linkField = field
        field.show(under: anchor ?? host.convert(scrollView.bounds, from: scrollView).insetBy(dx: 24, dy: 40))
        if state.selection?.spansBlocks != true, let span = ranges.first?.range {
            label?.setSelectedRange(NSRange(span))
        }
        return true
    }
}
