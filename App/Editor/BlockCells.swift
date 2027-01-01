import AppKit
import FlotionCore

/// The text view inside every text block (and the page title).
/// Editing rules live in `EditorState`; this class only forwards intent.
final class BlockTextView: NSTextView {
    var blockID: String = ""
    var isTitle = false
    var isCodeBlock = false
    var selectedEmptyBlock = false
    var replacingPageSelection = false
    var blockStyle = Theme.style(for: .paragraph)
    var placeholder: String = ""
    weak var controller: EditorController?

    static func make() -> BlockTextView {
        let tv = BlockTextView(usingTextLayoutManager: true)
        tv.drawsBackground = false
        tv.isRichText = true
        tv.allowsUndo = false // undo is owned by EditorState so it can cross blocks
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.linkTextAttributes = [.foregroundColor: Theme.accent, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                 .underlineColor: Theme.accent.withAlphaComponent(0.4), .cursor: NSCursor.pointingHand]
        tv.insertionPointColor = Theme.ink
        tv.focusRingType = .none
        return tv
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { controller?.activate(self) }
        needsDisplay = true
        return ok
    }

    override func resignFirstResponder() -> Bool {
        finishComposition()
        let ok = super.resignFirstResponder()
        needsDisplay = true
        if ok {
            selectedEmptyBlock = false
            replacingPageSelection = false
            controller?.closeSlashMenu()
        }
        return ok
    }

    /// Whether the last draw pass painted the placeholder. The self-test reads it.
    private(set) var drewPlaceholder = false

    private var wantsPlaceholder: Bool {
        string.isEmpty && !placeholder.isEmpty && (isTitle || window?.firstResponder === self)
    }

    /// With TextKit 2 the text is drawn in its own layout-fragment layers, so typing only
    /// invalidates those and never this view's own layer, where `draw(_:)` paints the
    /// placeholder. Without this the hint stays visible under the first characters typed.
    private func refreshPlaceholder() {
        if wantsPlaceholder != drewPlaceholder { needsDisplay = true }
    }

    override func didChangeText() {
        super.didChangeText()
        if textContainerInset.height > 0 || hasCombiningMarks { superview?.needsLayout = true }
        refreshPlaceholder()
    }

    /// When a text view is freed, AppKit keeps its shared data until the autorelease pool drains and then
    /// stops the delegate's notices for the view's old address, which a new row's text view may have taken.
    /// Clearing the delegate here stops them while the address is still this view's.
    deinit {
        if Thread.isMainThread { MainActor.assumeIsolated { delegate = nil } }
    }

    // AppKit can end a marked range without sending a final textDidChange.
    private(set) var updatingComposition = false
    private(set) var compositionStart: NSRange?
    private var compositionStyle: (start: Int, outside: Int, attributes: [NSAttributedString.Key: Any])?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !hasMarkedText() {
            prepareLinkForInsertion(replacementRange)
            compositionStart = self.selectedRange()
            if !isTitle, let storage = textStorage {
                let range = replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange
                compositionStyle = (range.location, storage.length - range.length, typingAttributes)
            }
            controller?.state?.commitMarkedText = { [weak self] in self?.finishComposition() }
            NotificationCenter.default.addObserver(self, selector: #selector(windowClosing(_:)),
                                                   name: NSWindow.willCloseNotification, object: window)
        }
        updatingComposition = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        updatingComposition = false
        if !hasMarkedText() { commitComposition() }
        refreshPlaceholder()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let composing = hasMarkedText() || updatingComposition
        let committing = composing && !updatingComposition
        if !updatingComposition { prepareLinkForInsertion(committing ? markedRange() : replacementRange) }
        if committing { updatingComposition = true }
        super.insertText(string, replacementRange: replacementRange)
        if committing {
            updatingComposition = false
            if !hasMarkedText() { commitComposition() }
        }
        guard !composing else { return }
        if allowsMarks, let typed = string as? String, typed.utf8.count == 1, "*_`~)".contains(typed),
           controller?.state?.convertTypedInline(in: blockID, at: selectedRange().location) == true {
            typingAttributes = RichText.attributes(style: blockStyle)
        }
    }

    override func unmarkText() {
        let commit = hasMarkedText() && !updatingComposition
        let mark = markedRange()
        if commit { updatingComposition = true }
        super.unmarkText()
        if commit {
            setSelectedRange(NSRange(location: NSMaxRange(mark), length: 0))
            updatingComposition = false
            commitComposition()
        }
    }

    @objc private func windowClosing(_ notification: Notification) { finishComposition() }

    func finishComposition() {
        guard hasMarkedText() else { return }
        unmarkText()
        inputContext?.discardMarkedText()
    }

    private func commitComposition() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        controller?.state?.commitMarkedText = nil
        // AppKit can reuse the previous composition's link, even in another row.
        // Leave candidate styling to the input method until the text is committed.
        if let style = compositionStyle, let storage = textStorage, storage.length > style.outside {
            let range = NSRange(location: style.start, length: storage.length - style.outside)
            if NSMaxRange(range) <= storage.length { storage.setAttributes(style.attributes, range: range) }
        }
        compositionStyle = nil
        controller?.commitText(in: self)
        compositionStart = nil
    }

    private var hasCombiningMarks: Bool { string.rangeOfCharacter(from: .nonBaseCharacters) != nil }

    /// The first line's ink can reach above its typographic box. Extend the view into
    /// the row padding and inset the text by the same amount so the baseline stays put.
    func placeText(in rect: NSRect) {
        var extra: CGFloat = 0
        if hasCombiningMarks, let layout = textLayoutManager {
            if frame.width != rect.width { frame = rect }
            layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: .ensuresLayout) { fragment in
                extra = max(0, -fragment.renderingSurfaceBounds.minY)
                return false
            }
        }
        if textContainerInset.height != extra { textContainerInset = NSSize(width: 0, height: extra) }
        frame = rect.insetBy(dx: 0, dy: -extra)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drewPlaceholder = wantsPlaceholder
        guard drewPlaceholder else { return }
        var attrs = RichText.attributes(style: blockStyle)
        attrs[.foregroundColor] = Theme.placeholder
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let content = NSTextContentStorage()
        content.textStorage = NSTextStorage(string: placeholder, attributes: attrs)
        let layout = NSTextLayoutManager()
        content.addTextLayoutManager(layout)
        layout.textContainer = NSTextContainer(size: bounds.size)
        layout.textContainer?.lineFragmentPadding = 0
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: .ensuresLayout) { fragment in
            fragment.draw(at: self.textContainerOrigin, in: context)
            return false
        }
    }

    override func paste(_ sender: Any?) { _ = paste(from: .general) }

    // MARK: Formatting commands (Format menu)

    @objc func toggleBold(_ sender: Any?) { toggle(.bold) }
    @objc func toggleItalic(_ sender: Any?) { toggle(.italic) }
    @objc func toggleCode(_ sender: Any?) { toggle(.code) }
    @objc func toggleStrike(_ sender: Any?) { toggle(.strike) }

    /// Opens or closes the toggle the caret is in.
    @objc func toggleFolding(_ sender: Any?) {
        if !isTitle { controller?.foldToggle(around: blockID) }
    }

    private func toggle(_ mark: Marks) {
        guard allowsMarks, let storage = textStorage else { return }
        let range = selectedRange()
        if range.length == 0 {
            var marks = Marks(rawValue: typingAttributes[RichText.marksKey] as? Int ?? 0)
            marks.formSymmetricDifference(mark)
            typingAttributes = RichText.attributes(style: blockStyle, marks: marks, link: typingAttributes[RichText.linkKey] as? String)
            return
        }
        var allHaveIt = true
        storage.enumerateAttribute(RichText.marksKey, in: range) { value, _, _ in
            if !Marks(rawValue: value as? Int ?? 0).contains(mark) { allHaveIt = false }
        }
        storage.beginEditing()
        storage.enumerateAttributes(in: range) { attrs, sub, _ in
            var marks = Marks(rawValue: attrs[RichText.marksKey] as? Int ?? 0)
            if allHaveIt { marks.remove(mark) } else { marks.insert(mark) }
            storage.setAttributes(RichText.attributes(style: blockStyle, marks: marks, link: attrs[RichText.linkKey] as? String), range: sub)
        }
        storage.endEditing()
        didChangeText()
    }

    /// True when the caret is on the first (or last) visual line, so an arrow key should leave the block.
    func caretIsOnEdgeLine(first: Bool) -> Bool {
        let length = (string as NSString).length
        guard length > 0 else { return true }
        let caret = firstRect(forCharacterRange: NSRange(location: selectedRange().location, length: 0), actualRange: nil)
        let edge = firstRect(forCharacterRange: NSRange(location: first ? 0 : length, length: 0), actualRange: nil)
        return abs(caret.midY - edge.midY) < 4
    }
}

class FlippedCell: NSTableCellView {
    var pageSelection: RowSelection? {
        didSet { if oldValue != pageSelection { needsDisplay = true } }
    }

    override func layout() {
        super.layout()
        // The text and markers can move while the selection offsets stay the same.
        if pageSelection != nil { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        pageSelection?.draw(in: self)
    }

    var spacing = Theme.BlockSpacing() {
        didSet { if spacing != oldValue { needsLayout = true } }
    }

    override var isFlipped: Bool { true }
}

/// A row with editable text and an optional marker (bullet, number, checkbox, toggle arrow, quote bar).
final class TextBlockCell: FlippedCell {
    let blockTextView = BlockTextView.make()
    private let number = NSTextField(labelWithString: "")
    private let bullet = NSView()
    let checkbox = TodoCheckbox()
    let arrow = ToggleArrow()
    private let bar = NSView()
    let backdrop = NSView()
    var selectionLeft: CGFloat { backdrop.isHidden ? blockTextView.frame.minX : backdrop.frame.minX }
    private var block = Block()
    private var style = Theme.style(for: .paragraph)

    override init(frame: NSRect) {
        super.init(frame: frame)
        for view in [backdrop, bar, bullet] { view.wantsLayer = true }
        backdrop.layer?.cornerRadius = 5
        bullet.layer?.cornerRadius = 2.5
        number.textColor = Theme.secondary
        number.alignment = .right
        addSubview(backdrop)
        addSubview(bar)
        addSubview(bullet)
        addSubview(number)
        addSubview(checkbox)
        addSubview(arrow)
        addSubview(blockTextView)
        checkbox.target = self
        checkbox.action = #selector(toggleCheckbox)
        arrow.target = self
        arrow.action = #selector(toggleFolded)
        applyLayerColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        withEffectiveAppearance {
            backdrop.layer?.backgroundColor = Theme.wash.cgColor
            bar.layer?.backgroundColor = Theme.secondary.cgColor
            bullet.layer?.backgroundColor = Theme.secondary.cgColor
        }
    }

    func configure(_ block: Block, number: Int, controller: EditorController) {
        self.block = block
        style = Theme.style(for: block.type)
        blockTextView.controller = controller
        blockTextView.delegate = controller
        blockTextView.blockID = block.id
        blockTextView.isCodeBlock = block.type == .code
        blockTextView.blockStyle = style
        blockTextView.placeholder = block.type == .paragraph ? "Type '/' for commands" : block.type.placeholder
        let text = RichText.attributed(block)
        if !blockTextView.attributedString().isEqual(to: text) {
            blockTextView.textStorage?.setAttributedString(text)
        }
        blockTextView.typingAttributes = RichText.attributes(style: style, dimmed: block.type == .todo && block.props.checked == true)

        bullet.isHidden = block.type != .bullet
        self.number.isHidden = block.type != .numbered
        self.number.stringValue = "\(number)."
        checkbox.isHidden = block.type != .todo
        checkbox.state = block.props.checked == true ? .on : .off
        arrow.isHidden = block.type != .toggle
        arrow.isOpen = block.props.collapsed != true
        bar.isHidden = block.type != .quote
        backdrop.isHidden = block.type != .code
        needsLayout = true
        blockTextView.needsDisplay = true
    }

    override func layout() {
        super.layout()
        let column = Theme.contentColumn(in: bounds.width)
        let inset = Theme.textInset(for: block)
        let textX = column.x + inset
        let top = style.top + spacing.topChange
        let bottom = style.bottom + spacing.bottomChange
        let textHeight = bounds.height - top - bottom
        blockTextView.placeText(in: NSRect(x: textX, y: top, width: column.width - inset - (block.type == .code ? 16 : 0), height: textHeight))
        let markerX = column.x + CGFloat(block.depth) * Theme.indentStep
        if !bullet.isHidden || !number.isHidden || !checkbox.isHidden || !arrow.isHidden {
            let layout = blockTextView.textLayoutManager
            var origin = (style.lineHeight - style.baselineOffset).rounded()
            if let layout {
                layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: .ensuresLayout) { fragment in
                    if let first = fragment.textLineFragments.first { origin = first.glyphOrigin.y }
                    return false
                }
            }
            let baseline = top + origin - style.baselineOffset
            let middle = baseline - style.font.xHeight / 2
            bullet.frame = NSRect(x: markerX + 6, y: middle - 2.5, width: 5, height: 5)
            checkbox.frame = NSRect(x: markerX - 1.5, y: middle - 9, width: 18, height: 18)
            arrow.frame = NSRect(x: markerX - 3, y: middle - 11, width: 22, height: 22)
            if !number.isHidden {
                let right = textX - Theme.markerGap
                number.font = Theme.numberFont
                number.sizeToFit()
                // At minimum margin a fourth digit can run past the window edge.
                if number.frame.width > right {
                    let size = (Theme.numberFont.pointSize * right / number.frame.width).rounded(.down)
                    number.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
                    number.setFrameSize(number.intrinsicContentSize)
                }
                number.setFrameOrigin(NSPoint(x: right - number.frame.width, y: baseline - number.firstBaselineOffsetFromTop))
            }
        }
        if !bar.isHidden {
            let start = spacing.joinsQuoteAbove ? 0 : top
            let end = spacing.joinsQuoteBelow ? bounds.height : bounds.height - bottom
            bar.frame = NSRect(x: markerX, y: start, width: 2, height: end - start)
        }
        if !backdrop.isHidden {
            backdrop.frame = NSRect(x: markerX, y: top - Theme.codeInset,
                                    width: column.width - CGFloat(block.depth) * Theme.indentStep,
                                    height: textHeight + 2 * Theme.codeInset)
        }
    }

    @objc private func toggleCheckbox() {
        blockTextView.controller?.toggleChecked(block.id)
    }

    @objc private func toggleFolded() {
        blockTextView.controller?.toggleFolded(block.id)
    }
}

/// The arrow beside a toggle's title: right when closed, down when open. A real button, so Space and
/// VoiceOver work it.
final class ToggleArrow: NSButton {
    var isOpen = true {
        didSet {
            setAccessibilityLabel(isOpen ? "Close toggle" : "Open toggle")
            setAccessibilityExpanded(isOpen)
            if isOpen != oldValue { needsDisplay = true }
        }
    }
    private var hovering = false
    private var hoverArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.momentaryChange)
        title = ""
        isBordered = false
        setAccessibilityLabel("Close toggle")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        if hovering {
            Theme.wash.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        let middle = NSPoint(x: bounds.midX, y: bounds.midY)
        let points = isOpen ? [(-4.5, -2.5), (4.5, -2.5), (0.0, 4.0)] : [(-2.5, -4.5), (4.0, 0.0), (-2.5, 4.5)]
        let shape = NSBezierPath()
        for (i, p) in points.enumerated() {
            let point = NSPoint(x: middle.x + p.0, y: middle.y + p.1)
            if i == 0 { shape.move(to: point) } else { shape.line(to: point) }
        }
        shape.close()
        shape.lineWidth = 1.5
        shape.lineJoinStyle = .round
        (hovering ? Theme.ink : Theme.secondary).set()
        shape.fill()
        shape.stroke()
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }
}

/// A to-do's box. Still a real checkbox (state, Space to toggle, accessibility), drawn in the page's style:
/// a quiet outline, or the accent with a tick when done.
final class TodoCheckbox: NSButton {
    private var hovering = false
    private var hoverArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.switch)
        title = ""
        isBordered = false
        setAccessibilityLabel("Done")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    private var box: NSRect {
        NSRect(x: (bounds.width - 15) / 2, y: (bounds.height - 15) / 2, width: 15, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        if state == .on {
            (isEnabled ? Theme.accent : Theme.quiet).setFill()
            NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5).fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: box.minX + 3.8, y: box.minY + 7.8))
            tick.line(to: NSPoint(x: box.minX + 6.4, y: box.minY + 10.4))
            tick.line(to: NSPoint(x: box.minX + 11.2, y: box.minY + 4.8))
            tick.lineWidth = 1.6
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            Theme.onAccent.setStroke()
            tick.stroke()
        } else {
            let outline = NSBezierPath(roundedRect: box.insetBy(dx: 0.625, dy: 0.625), xRadius: 3, yRadius: 3)
            outline.lineWidth = 1.25
            (hovering && isEnabled ? Theme.secondary : Theme.quiet).setStroke()
            outline.stroke()
        }
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5).fill()
    }

    override var focusRingMaskBounds: NSRect { box }
}

private extension BlockType {
    var placeholder: String {
        switch self {
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .bullet, .numbered: "List item"
        case .todo: "To-do"
        case .toggle: "Toggle"
        case .quote: "Quote"
        default: ""
        }
    }
}

/// The page title and, under it, when the page was last edited.
final class TitleCell: FlippedCell {
    let textView = BlockTextView.make()
    let editedLabel = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        textView.isTitle = true
        textView.isRichText = false
        textView.blockStyle = Theme.titleStyle
        textView.placeholder = "Untitled"
        textView.typingAttributes = RichText.attributes(style: Theme.titleStyle)
        textView.setAccessibilityIdentifier("page-title")
        editedLabel.font = Theme.metaFont
        editedLabel.textColor = Theme.secondary
        editedLabel.lineBreakMode = .byTruncatingTail
        editedLabel.setAccessibilityIdentifier("page-edited")
        addSubview(textView)
        addSubview(editedLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(title: String, edited: String, controller: EditorController) {
        textView.controller = controller
        textView.delegate = controller
        if textView.string != title {
            textView.textStorage?.setAttributedString(NSAttributedString(string: title, attributes: RichText.attributes(style: Theme.titleStyle)))
        }
        if editedLabel.stringValue != edited { editedLabel.stringValue = edited }
        needsLayout = true
    }

    /// The title text's height for the row's height (see `EditorController.titleHeight`).
    static func height(textHeight: CGFloat) -> CGFloat {
        Theme.titleStyle.top + textHeight + Theme.metaGap + Theme.metaLineHeight + Theme.titleRowBottom
    }

    override func layout() {
        super.layout()
        let column = Theme.contentColumn(in: bounds.width)
        let textHeight = bounds.height - Theme.titleStyle.top - Theme.metaGap - Theme.metaLineHeight - Theme.titleRowBottom
        textView.placeText(in: NSRect(x: column.x, y: Theme.titleStyle.top, width: column.width, height: textHeight))
        // A label draws its text 2 pt in from its frame.
        editedLabel.frame = NSRect(x: column.x - 2, y: Theme.titleStyle.top + textHeight + Theme.metaGap, width: column.width + 4, height: Theme.metaLineHeight)
    }
}

/// Rows without editable text: divider and sub-page link.
final class StaticBlockCell: FlippedCell {
    override var pageSelection: RowSelection? {
        didSet { if oldValue != pageSelection { applyLayerColors() } }
    }
    let line = NSView()
    let label = NSButton(title: "", target: nil, action: nil)
    private var block = Block()
    private weak var controller: EditorController?

    override init(frame: NSRect) {
        super.init(frame: frame)
        line.wantsLayer = true
        label.isBordered = false
        label.alignment = .left
        label.lineBreakMode = .byTruncatingTail
        label.target = self
        label.action = #selector(activate)
        addSubview(line)
        addSubview(label)
        applyLayerColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        withEffectiveAppearance {
            let rule = pageSelection == nil ? Theme.rule : Theme.ink.withAlphaComponent(0.3)
            line.layer?.backgroundColor = rule.cgColor
        }
    }

    /// `icon` is the linked page's own icon, shown only when it has one.
    func configure(_ block: Block, title: String, icon: String?, controller: EditorController) {
        self.block = block
        self.controller = controller
        line.isHidden = block.type != .divider
        label.isHidden = block.type == .divider
        if block.type == .pageLink {
            let text = NSMutableAttributedString()
            let font = Theme.style(for: .paragraph).font
            if let icon, !icon.isEmpty {
                text.append(NSAttributedString(string: icon + "  ", attributes: [.font: font]))
            }
            text.append(NSAttributedString(string: title, attributes: [
                .font: font, .foregroundColor: Theme.ink,
                .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Theme.quiet,
            ]))
            label.attributedTitle = text
            label.setAccessibilityLabel(title)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let column = Theme.contentColumn(in: bounds.width)
        let x = column.x + CGFloat(block.depth) * Theme.indentStep
        line.frame = NSRect(x: x, y: Theme.dividerPadding + spacing.topChange, width: column.width - (x - column.x), height: 1)
        let style = Theme.style(for: .pageLink)
        let top = style.top + spacing.topChange
        label.frame = NSRect(x: x, y: top, width: min(label.intrinsicContentSize.width, column.width - (x - column.x)),
                             height: bounds.height - top - style.bottom - spacing.bottomChange)
    }

    override func resetCursorRects() {
        if !label.isHidden { addCursorRect(label.frame, cursor: .pointingHand) }
    }

    @objc private func activate() {
        if block.type == .pageLink, let target = block.props.targetPageID { controller?.onOpenPage?(target) }
    }
}

/// The empty space after the last block, so the last line can be scrolled up to a comfortable
/// height and typed below. Clicking it puts the caret in an empty block at the end of the page.
final class EndSpaceCell: FlippedCell {
    weak var controller: EditorController?

    override func mouseDown(with event: NSEvent) {
        controller?.focusEnd()
    }
}

/// A 1 pt line in the rule colour, drawn rather than layer-filled so it follows the appearance.
final class RuleView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Theme.rule.setFill()
        bounds.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
