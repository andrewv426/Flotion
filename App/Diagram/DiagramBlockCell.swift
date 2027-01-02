import AppKit
import FlotionCore
import WebKit

/// Builds the locked-down web views that render diagrams.
///
/// Two independent layers keep LLM-authored content offline: the document's
/// Content-Security-Policy (`DiagramTemplate`) and a WebKit content rule that blocks
/// every network request. Storage is non-persistent and navigation is refused.
@MainActor
enum DiagramSandbox {
    private static var ruleList: WKContentRuleList?
    private static var waiting: [(WKContentRuleList?) -> Void] = []
    private static var compiling = false

    static func prepare(_ done: @escaping (WKContentRuleList?) -> Void) {
        if let ruleList { done(ruleList); return }
        waiting.append(done)
        guard !compiling else { return }
        compiling = true
        let rules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "flotion.block-network", encodedContentRuleList: rules) { list, _ in
            Task { @MainActor in
                ruleList = list
                compiling = false
                let callbacks = waiting
                waiting = []
                callbacks.forEach { $0(list) }
            }
        }
    }

    static func makeWebView(rules: WKContentRuleList?) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        if let rules { config.userContentController.add(rules) }
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground") // let the page colour show through
        webView.allowsMagnification = false
        return webView
    }
}

/// Laid-out Flow diagrams, kept so that asking a row for its height does not lay the diagram out again.
@MainActor
enum FlowScenes {
    private static var cache: [String: (stamp: Date, scene: FlowScene?)] = [:]

    static func scene(for diagram: Diagram) -> FlowScene? {
        if let hit = cache[diagram.id], hit.stamp == diagram.updatedAt { return hit.scene }
        let scene = try? FlowScene(source: diagram.source)
        if cache.count > 200 { cache.removeAll() }
        cache[diagram.id] = (diagram.updatedAt, scene)
        return scene
    }
}

/// A diagram block, set like a figure in a book: "Fig. N" and the diagram's title, then the drawing in a
/// sandboxed web view. A Flow diagram sits straight on the page at its own size; the older html and steps
/// formats keep a thin frame at the height their author gave.
/// Web views exist only for rows on screen, because the table reuses a handful of cells.
final class DiagramBlockCell: FlippedCell, WKNavigationDelegate {
    // Opaque web content covers the selection drawn behind the cell.
    private final class SelectionTint: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let selection = (superview as? DiagramBlockCell)?.pageSelection else { return }
            selection.color.withAlphaComponent(0.38).setFill()
            bounds.fill()
        }
    }

    private let tint = SelectionTint()
    override var pageSelection: RowSelection? {
        didSet {
            guard oldValue != pageSelection else { return }
            tint.isHidden = pageSelection == nil
            tint.needsDisplay = true
            titleLabel.textColor = pageSelection == nil ? Theme.secondary : Theme.ink
        }
    }
    private let frameView = NSView()
    private let selectionView = NSView()
    let numberLabel = NSTextField(labelWithString: "")
    let titleLabel = NSTextField(labelWithString: "")
    let actionsButton = NSButton()
    private(set) var blockID = ""
    private weak var controller: EditorController?
    private var hasInteractiveContent = false
    private var hoverArea: NSTrackingArea?
    private var isHovered = false
    var isBlockSelected = false {
        didSet { updateBlockAppearance() }
    }
    private(set) var webView: WKWebView?
    private var loadedKey = ""
    /// How many documents this cell has loaded; the self-test reads it.
    private(set) var loads = 0
    private var pendingHTML: String?
    private var depth = 0
    private var frameless = false
    private var initialLoad: WKNavigation?

    override init(frame: NSRect) {
        super.init(frame: frame)
        selectionView.wantsLayer = true
        selectionView.layer?.cornerRadius = 8
        selectionView.layer?.borderWidth = 1.5
        selectionView.isHidden = true
        frameView.wantsLayer = true
        frameView.layer?.cornerRadius = 8
        numberLabel.font = Theme.figureNumberFont
        numberLabel.textColor = Theme.ink
        titleLabel.font = Theme.figureTitleFont
        titleLabel.textColor = Theme.secondary
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(selectionView)
        addSubview(frameView)
        tint.isHidden = true
        tint.wantsLayer = true
        addSubview(tint)
        addSubview(numberLabel)
        addSubview(titleLabel)
        actionsButton.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        actionsButton.imagePosition = .imageOnly
        actionsButton.isBordered = false
        actionsButton.contentTintColor = Theme.secondary
        actionsButton.toolTip = "Figure actions"
        actionsButton.setAccessibilityLabel("Figure actions")
        actionsButton.wantsLayer = true
        actionsButton.layer?.cornerRadius = 5
        actionsButton.target = self
        actionsButton.action = #selector(showActions)
        actionsButton.isHidden = true
        addSubview(actionsButton)
        updateBlockAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `number` is the figure's place among the page's diagrams, counted from the top. Changing only
    /// the number never reloads the drawing.
    func configure(_ block: Block, diagram: Diagram?, number: Int, controller: EditorController) {
        blockID = block.id
        self.controller = controller
        depth = block.depth
        frameless = diagram == nil || diagram?.format == .flow
        hasInteractiveContent = diagram.map { diagram in
            diagram.format != .flow || FlowScenes.scene(for: diagram)?.stepped == true
        } ?? false
        numberLabel.stringValue = "Fig. \(number)"
        titleLabel.stringValue = diagram?.title ?? "Figure unavailable"
        isBlockSelected = controller.selectedDiagramID == block.id
        needsLayout = true
        guard let diagram else { return }
        // Reload only when the content actually changed, so scrolling does not restart animations.
        let key = "\(diagram.id)|\(diagram.updatedAt.timeIntervalSince1970)"
        guard key != loadedKey else { return }
        loadedKey = key
        loads += 1
        let html = DiagramTemplate.document(for: diagram)
        if let webView {
            initialLoad = webView.loadHTMLString(html, baseURL: nil)
        } else {
            pendingHTML = html
            DiagramSandbox.prepare { [weak self] rules in self?.attachWebView(rules) }
        }
    }

    private func attachWebView(_ rules: WKContentRuleList?) {
        guard webView == nil else { return }
        let webView = DiagramSandbox.makeWebView(rules: rules)
        webView.navigationDelegate = self
        frameView.addSubview(webView)
        self.webView = webView
        needsLayout = true
        if let html = pendingHTML {
            pendingHTML = nil
            initialLoad = webView.loadHTMLString(html, baseURL: nil)
        }
    }

    /// Space above the caption, the caption line with the gap under it, and space below the drawing.
    private static let top = Theme.figurePadding
    private static let caption: CGFloat = 28
    private static let bottom = Theme.figurePadding
    /// How far the selection reaches beyond the figure.
    private static let selectionOutset = NSSize(width: 12, height: 8)

    override func layout() {
        super.layout()
        let column = Theme.contentColumn(in: bounds.width)
        let x = column.x + CGFloat(depth) * Theme.indentStep
        let width = column.width - (x - column.x)
        let captionY = Self.top + spacing.topChange
        numberLabel.sizeToFit()
        titleLabel.sizeToFit()
        // Labels draw their text 2 pt in from their frames. The two fonts differ, so the title is placed by
        // its baseline, on the number's.
        numberLabel.frame.origin = NSPoint(x: x - 2, y: captionY)
        let baseline = captionY + numberLabel.firstBaselineOffsetFromTop
        let titleX = numberLabel.frame.maxX + 3
        titleLabel.frame = NSRect(x: titleX, y: baseline - titleLabel.firstBaselineOffsetFromTop,
                                  width: max(0, x + width - titleX), height: titleLabel.frame.height)
        frameView.frame = NSRect(x: x, y: captionY + Self.caption, width: width,
                                 height: bounds.height - captionY - Self.caption - Self.bottom - spacing.bottomChange)
            .insetBy(dx: frameless ? -DiagramTemplate.flowBleed : 0, dy: 0)
        tint.frame = NSRect(x: x, y: frameView.frame.minY, width: width, height: frameView.frame.height)
        selectionView.frame = NSRect(x: x, y: captionY, width: width, height: frameView.frame.maxY - captionY)
            .insetBy(dx: -Self.selectionOutset.width, dy: -Self.selectionOutset.height)
            .intersection(bounds)
        if selectionView.frame.minX - 28 >= 4 {
            actionsButton.frame = NSRect(x: selectionView.frame.minX - 28, y: captionY - 2, width: 24, height: 22)
        } else {
            // No room left of the figure on a narrow page: end the caption row, with the title cut short for it.
            actionsButton.frame = NSRect(x: x + width - 24, y: captionY - 2, width: 24, height: 22)
            titleLabel.frame.size.width = max(0, titleLabel.frame.width - 28)
        }
        webView?.frame = frameless ? frameView.bounds : frameView.bounds.insetBy(dx: 1, dy: 1)
    }

    func containsBlock(at point: NSPoint) -> Bool {
        selectionView.frame.union(actionsButton.frame).contains(point)
    }

    /// Interactive diagrams get normal WebKit mouse handling inside their drawing.
    func interactiveHit(at point: NSPoint) -> NSView? {
        guard hasInteractiveContent, let webView else { return nil }
        return webView.hitTest(frameView.convert(point, from: self))
    }

    override func mouseDown(with event: NSEvent) {
        if controller?.selectDiagram(blockID) != true { super.mouseDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.diagramMenu(for: blockID)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        isHovered = window.map { visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        updateBlockAppearance()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateBlockAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateBlockAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBlockAppearance()
    }

    private func updateBlockAppearance() {
        selectionView.isHidden = !isBlockSelected
        actionsButton.isHidden = !isHovered && !isBlockSelected
        withEffectiveAppearance {
            selectionView.layer?.backgroundColor = Theme.accentWash.cgColor
            selectionView.layer?.borderColor = Theme.accent.cgColor
            frameView.layer?.borderWidth = frameless ? 0 : 1
            frameView.layer?.borderColor = Theme.rule.cgColor
            actionsButton.layer?.backgroundColor = Theme.wash.cgColor
        }
    }

    @objc private func showActions() {
        guard let menu = controller?.diagramMenu(for: blockID) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: actionsButton.bounds.height), in: actionsButton)
    }

    /// The row's space around the drawing: margins and the caption line.
    private static var chrome: CGFloat { top + caption + bottom }

    /// A Flow diagram is as tall as its drawing at this width; it shrinks to fit a narrow column and never grows.
    static func rowHeight(for diagram: Diagram?, width: CGFloat) -> CGFloat {
        guard let diagram else { return 120 + chrome }
        if diagram.format == .flow, let scene = FlowScenes.scene(for: diagram) {
            return scene.displayHeight(forWidth: width) + chrome
        }
        // The frame's two borders.
        return diagram.height + 2 + chrome
    }

    // Only the document we load ourselves may be shown; links and redirects go nowhere.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let isOwnLoad = navigationAction.navigationType == .other && (navigationAction.request.url?.absoluteString ?? "") == "about:blank"
        decisionHandler(isOwnLoad ? .allow : .cancel)
    }
}
