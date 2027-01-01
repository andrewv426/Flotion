import AppKit
import FlotionCore
import FlotionEditor
import SwiftUI

/// Hosts the AppKit editor: an NSTableView with one reused row per block.
/// (Spike result: this holds 120 Hz at 5,000 blocks with sub-millisecond keystrokes.)
struct EditorView: NSViewRepresentable {
    let model: AppModel
    /// Changes whenever the model swaps in a different page's editor.
    let generation: Int
    /// Changes whenever a diagram on the open page is edited elsewhere.
    let diagramGeneration: Int

    func makeCoordinator() -> EditorController { EditorController() }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let controller = context.coordinator
        controller.find = model.pageFind
        controller.onTitleChange = { [model] in model.setTitle($0) }
        controller.onOpenPage = { [model] id in Task { await model.open(id) } }
        controller.titleOfPage = { [model] in model.title(of: $0) }
        controller.iconOfPage = { [model] id in model.pages.first { $0.id == id }?.icon }
        controller.diagram = { [model] id in model.diagrams[id] }
        controller.ai = model.ai
        controller.isSaveFailing = model.isSaveFailing
        controller.onSelectionChange = { [model] in model.selection = $0 }
        controller.onAskChat = { [model] in model.askChat($0) }
        let editedAt = model.pages.first { $0.id == model.selectedPageID }?.updatedAt
        if controller.generation != generation, let editor = model.editor {
            controller.generation = generation
            controller.diagramGeneration = diagramGeneration
            controller.show(editor, title: model.title, editedAt: editedAt)
        } else {
            controller.setTitle(model.title)
            controller.setEditedAt(editedAt)
            if controller.diagramGeneration != diagramGeneration {
                controller.diagramGeneration = diagramGeneration
                controller.reloadDiagrams()
            }
        }
    }
}

final class EditorScrollView: NSScrollView {
    // AppKit's responsive scrolling can bypass scrollWheel(with:) after a gesture starts.
    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    /// A hairline along the top edge, under the page bar, shown only while the page is scrolled down
    /// so text does not run into the bar with a hard cut. It changes only when the top is crossed.
    let topRule = RuleView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        topRule.isHidden = true
        addSubview(topRule)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func tile() {
        super.tile()
        topRule.frame = NSRect(x: 0, y: isFlipped ? 0 : bounds.height - 1, width: bounds.width, height: 1)
    }

    func updateTopRule() {
        let scrolled = contentView.bounds.minY > 0.5
        if topRule.isHidden == scrolled { topRule.isHidden = !scrolled }
    }

    override func scrollWheel(with event: NSEvent) {
        let deltaY = event.scrollingDeltaY
        if event.momentumPhase == .began || event.momentumPhase == .changed,
           deltaY != 0 {
            let bounds = contentView.bounds
            let direction: CGFloat = deltaY > 0 ? -1 : 1
            let next = contentView.constrainBoundsRect(bounds.offsetBy(dx: 0, dy: direction))
            if next.minY == bounds.minY { return }
        }
        // Apply a phase-less pixel wheel turn immediately so AppKit cannot coalesce it with the next turn.
        if event.phase.isEmpty, event.momentumPhase.isEmpty, event.hasPreciseScrollingDeltas,
           deltaY != 0, event.scrollingDeltaX == 0, !event.modifierFlags.contains(.shift) {
            let clip = contentView
            let next = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -deltaY))
            clip.scroll(to: next.origin)
            reflectScrolledClipView(clip)
            return
        }
        super.scrollWheel(with: event)
    }

    func constrainVerticalScrollPosition() {
        let clip = contentView
        let bounds = clip.bounds
        let y = clip.constrainBoundsRect(bounds).minY
        // A fast momentum step can cross the edge even with elasticity disabled.
        guard abs(y - bounds.minY) > 0.5 else { return }
        clip.scroll(to: NSPoint(x: bounds.minX, y: y))
        reflectScrolledClipView(clip)
    }
}

final class EditorTableView: NSTableView {
    var onWidthChange: (() -> Void)?
    weak var editor: EditorController?
    private var lastWidth: CGFloat = 0
    private weak var diagramMouseTarget: NSView?

    override func mouseDown(with event: NSEvent) {
        diagramMouseTarget = nil
        let point = convert(event.locationInWindow, from: nil)
        // AppKit may give a diagram click to the table for row selection.
        guard let (cell, target) = diagramHit(at: point, event: event) else {
            super.mouseDown(with: event)
            return
        }
        if let webView = cell.webView, target === webView || target.isDescendant(of: webView) {
            diagramMouseTarget = webView
            window?.makeFirstResponder(webView)
            webView.mouseDown(with: event)
        } else {
            target.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let target = diagramMouseTarget {
            target.mouseDragged(with: event)
        } else {
            super.mouseDragged(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let target = diagramMouseTarget {
            diagramMouseTarget = nil
            target.mouseUp(with: event)
        } else {
            super.mouseUp(with: event)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastWidth) > 0.5 {
            lastWidth = newSize.width
            onWidthChange?()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return diagramHit(at: convert(point, from: superview), event: NSApp.currentEvent)?.target ?? hit
    }

    private func diagramHit(at point: NSPoint, event: NSEvent?) -> (cell: DiagramBlockCell, target: NSView)? {
        let index = row(at: point)
        guard index > 0,
              let cell = view(atColumn: 0, row: index, makeIfNecessary: false) as? DiagramBlockCell else { return nil }
        let localPoint = cell.convert(point, from: self)
        guard cell.containsBlock(at: localPoint) else { return nil }
        if !cell.actionsButton.isHidden, cell.actionsButton.frame.contains(localPoint) {
            return (cell, cell.actionsButton)
        }
        let modifiers = event?.modifierFlags ?? []
        if modifiers.contains([.command, .shift]) || modifiers.contains(.control) || event?.type == .rightMouseDown {
            return (cell, cell)
        }
        guard let target = cell.interactiveHit(at: localPoint) else { return (cell, cell) }
        // Keep both scrolling and momentum on AppKit's native responder chain.
        return (cell, event?.type == .scrollWheel ? self : target)
    }

    override func keyDown(with event: NSEvent) {
        if editor?.handleDiagramKey(event) != true { super.keyDown(with: event) }
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        editor?.clearDiagramSelection()
        return true
    }
}

@MainActor
final class EditorController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {
    let scrollView = EditorScrollView()
    let table = EditorTableView()
    let pageInput = PageSelectionInput(frame: .zero)
    private(set) var state: EditorState?
    private(set) var selectedDiagramID: String?
    private(set) var title = ""
    weak var find: PageFind? { didSet { find?.editor = self } }
    var generation = -1

    var onTitleChange: ((String) -> Void)?
    var linkField: LinkField?
    var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var copyLink: (String) -> Void = { address in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
    }
    var onOpenPage: ((String) -> Void)?
    var titleOfPage: (String) -> String = { _ in "Untitled" }
    var iconOfPage: (String) -> String? = { _ in nil }
    var diagram: (String) -> Diagram? = { _ in nil }
    var diagramGeneration = 0

    // Inline AI (see EditorController+AI.swift)
    var ai: AIController?
    var onSelectionChange: ((EditorSelection?) -> Void)?
    var onAskChat: ((String) -> Void)?
    var currentSelection: EditorSelection?
    let aiButton = NSButton()
    var inlinePopover: NSPopover?
    var inlineModel: InlineEditModel?

    /// The open "/" menu, if any (see SlashMenu.swift).
    private(set) var slashMenu: SlashMenuPresenter?
    /// Where a "/" is about to be typed, recorded before the edit so the menu opens only for a typed slash.
    private var typedSlashAt: Int?
    private var selectionBeforeEdit: Focus?
    private weak var activeTextView: BlockTextView?

    func activate(_ view: BlockTextView?) {
        guard activeTextView !== view else { return }
        if let previous = activeTextView, previous.selectedRange().length > 0 {
            previous.setSelectedRange(NSRange(location: previous.selectedRange().location, length: 0))
        }
        activeTextView = view
    }

    fileprivate var isPasting = false
    private var insertingBreak = false
    var verticalColumn: CGFloat?
    private var applyingChange = false

    /// Measured heights, by block. A row is measured when the table asks for its height, so the
    /// table never has to be corrected about a row it is showing (see `tableView(_:heightOfRow:)`).
    private var heights: [String: (block: Block, height: CGFloat)] = [:]
    private var staleRows = IndexSet()
    private var flushScheduled = false
    /// Whether the next flush keeps the rows on screen where they are (see `noteHeights`).
    private var holdPositionOnFlush = false
    /// Rows the table was given an estimate for, because measuring them all at once would stall
    /// the page. They are measured a few at a time afterwards (see `settlePendingRows`).
    private var pendingRows = IndexSet()
    private var settleScheduled = false
    /// The rows on screen and about a screenful either side, as of the last scroll. These are
    /// always measured, whatever the time already spent.
    private var nearRows = 0..<0
    private var resolveAheadScheduled = false
    private static let lookaheadRows = 60
    private var measureWindowStart = 0.0
    private var measureSpent = 0.0
    /// Until this time only `nearRows` are measured and settling waits: a page is opening, or the
    /// width is changing (on every frame, while a window is dragged wider).
    private var busyUntil = 0.0
    /// Measuring time allowed in any `measureWindow`, both in seconds: half a 120 Hz frame.
    private static let measureSlice = 0.004
    private static let measureWindow = 0.008
    private var widthChangeScheduled = false
    private static let dragType = NSPasteboard.PasteboardType("app.flotion.block-row")
    /// Cells from earlier pages, detached and kept for the next page's rows (see `dequeue`), and
    /// how many cells have been built; the self-test reads the count.
    private var spareCells: [NSUserInterfaceItemIdentifier: [NSTableCellView]] = [:]
    private static let maxSpareCellsPerKind = 40
    private(set) var cellsCreated = 0
    /// Diagram cells taken out of their rows just before the rows are rebuilt, by block, so each
    /// diagram gets its own cell back and its drawing does not load again (see `keepDiagramCells`).
    private var diagramCells: [String: DiagramBlockCell] = [:]
    /// Each diagram block's figure number, counted from the top of the page. Worked out when first
    /// needed after the blocks change.
    private var figureNumbers: [String: Int]?

    /// When the open page was last saved, and whether it has been edited here since it opened
    /// (the line under the title then says "just now").
    private var editedAt: Date?
    private var editedHere = false

    override init() {
        super.init()
        let column = NSTableColumn(identifier: .init("block"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.backgroundColor = Theme.page
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.editor = self
        table.registerForDraggedTypes([Self.dragType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.onWidthChange = { [weak self] in self?.widthChanged() }
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.verticalScrollElasticity = .none
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.page
        // The slash menu is its own window, so it follows the "/" when the page scrolls.
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scrollView.constrainVerticalScrollPosition()
                self?.scrollView.updateTopRule()
                self?.slashMenu?.reposition()
                self?.refreshNearRows()
                self?.scheduleResolveAhead()
            }
        }
        // The space after the last block follows the window's height.
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewportChanged() }
        }
    }

    // MARK: Rows and blocks

    /// The blocks that have a row, by their place in the page: all but those inside a closed toggle.
    /// Rows are the title, these in order, then the end space. Only `reloadRows` and `updateRows`, which
    /// tell the table, change it.
    ///
    /// The table's own `hideRows` is not used: it makes cells for hidden rows as if they were on screen
    /// and keeps them, hundreds for a long toggle.
    private var shownBlocks: [Int] = []

    func blockIndex(ofRow row: Int) -> Int? {
        shownBlocks.indices.contains(row - 1) ? shownBlocks[row - 1] : nil
    }

    private func spacing(at row: Int) -> Theme.BlockSpacing {
        guard let state, let index = blockIndex(ofRow: row) else { return Theme.BlockSpacing() }
        let previous = blockIndex(ofRow: row - 1).map { state.blocks[$0] }
        let next = blockIndex(ofRow: row + 1).map { state.blocks[$0] }
        return Theme.spacing(for: state.blocks[index], after: previous, before: next)
    }

    /// A neighbour changed. Keep the text, selection and intrinsic height intact.
    private func refreshSpacing(at row: Int) {
        guard blockIndex(ofRow: row) != nil else { return }
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? FlippedCell
        cell?.spacing = spacing(at: row)
        staleRows.insert(row)
    }

    /// Nil for a block inside a closed toggle.
    func row(ofBlock i: Int) -> Int? {
        var low = 0, high = shownBlocks.count
        while low < high {
            let middle = (low + high) / 2
            if shownBlocks[middle] < i { low = middle + 1 } else { high = middle }
        }
        return low < shownBlocks.count && shownBlocks[low] == i ? low + 1 : nil
    }

    /// The block's cell, if its row is loaded.
    private func loadedCell(ofBlock i: Int) -> NSView? {
        row(ofBlock: i).flatMap { table.view(atColumn: 0, row: $0, makeIfNecessary: false) }
    }

    private func blocksToShow() -> [Int] {
        guard let blocks = state?.blocks else { return [] }
        let hidden = blocks.hiddenIndexes
        return hidden.isEmpty ? Array(blocks.indices) : blocks.indices.filter { !hidden.contains($0) }
    }

    private func reloadRows() {
        let previousEnd = endRow
        shownBlocks = blocksToShow()
        guard let view = activeTextView, view.hasMarkedText(), !view.isTitle else {
            table.reloadData()
            return
        }
        let oldRow = table.row(for: view)
        guard oldRow > 0, let i = state?.index(of: view.blockID), let row = row(ofBlock: i) else {
            // A deleted block has nowhere to save. Clear its candidate before reusing the view.
            view.finishComposition()
            table.reloadData()
            return
        }
        // Replacing the input method's row ends conversion, even when only a neighbour changed.
        var removed = IndexSet(integersIn: 1..<previousEnd)
        removed.remove(oldRow)
        var inserted = IndexSet(integersIn: 1..<endRow)
        inserted.remove(row)
        table.beginUpdates()
        table.removeRows(at: removed, withAnimation: [])
        table.insertRows(at: inserted, withAnimation: [])
        table.endUpdates()
        refreshSpacing(at: row)
        flushHeights()
    }

    /// Adds and removes the rows of blocks that a toggle now shows or hides. Every other row keeps its
    /// cell, and with it the caret or a playing figure.
    private func updateRows() {
        let now = blocksToShow()
        guard now != shownBlocks else { return }
        flushHeights()
        let before = IndexSet(shownBlocks), after = IndexSet(now)
        let removed = IndexSet(before.subtracting(after).compactMap(row(ofBlock:)))
        let waiting = pendingRows.compactMap(blockIndex(ofRow:))
        shownBlocks = now
        pendingRows = IndexSet(waiting.compactMap(row(ofBlock:)))
        // One group: on its own, each row resizes the table and tells every view in it.
        table.beginUpdates()
        table.removeRows(at: removed, withAnimation: [])
        table.insertRows(at: IndexSet(after.subtracting(before).compactMap(row(ofBlock:))), withAnimation: [])
        table.endUpdates()
        // At either edge of a folded range, the adjacent visible block just changed.
        for range in before.symmetricDifference(after).rangeView {
            if let i = after.integerLessThan(range.lowerBound), let row = row(ofBlock: i) { refreshSpacing(at: row) }
            if let i = after.integerGreaterThanOrEqualTo(range.upperBound), let row = row(ofBlock: i) { refreshSpacing(at: row) }
        }
        flushHeights()
        refreshNearRows()
    }

    // MARK: Space after the last block

    /// The row after the last block: empty space that can be scrolled into view and clicked to type.
    var endRow: Int { shownBlocks.count + 1 }
    private var lastEndSpace: CGFloat = 0

    /// Half the visible height, so the last line can sit mid-window while typing, as in Notion.
    /// (A scroll-view content inset would do the same, but AppKit replaces it with its own
    /// automatic insets under the toolbar, so the space is a real row instead.)
    var endSpaceHeight: CGFloat { max(Theme.minimumEndSpace, (scrollView.contentView.bounds.height / 2).rounded()) }

    private func viewportChanged() {
        let height = endSpaceHeight
        guard abs(height - lastEndSpace) > 0.5, state != nil else { return }
        lastEndSpace = height
        staleRows.insert(endRow)
        flushHeights()
    }

    /// Clicked below the last block.
    func focusEnd() {
        clearSelection()
        state?.focusEnd()
    }

    // MARK: Binding

    func show(_ state: EditorState, title: String, editedAt: Date?) {
        let interval = signposter.beginInterval("showPage")
        closeSlashMenu()
        clearDiagramSelection()
        linkField?.close(restore: false)
        self.state?.markedText?.commit()
        self.state?.onChange = nil
        self.state = state
        if table.window?.firstResponder === pageInput { table.window?.makeFirstResponder(table) }
        pageInput.rows = nil
        pageInput.slice = nil
        verticalColumn = nil
        selectionBeforeEdit = nil
        self.title = title
        self.editedAt = editedAt
        editedHere = false
        figureNumbers = nil
        heights.removeAll(keepingCapacity: true)
        pendingRows.removeAll()
        // The page opens at its top. Its first screenful is measured before it is drawn (no row is
        // shorter than 30 points); the rest of what the table asks about waits until it is on screen.
        nearRows = 0..<max(30, Int(scrollView.contentView.bounds.height / 30) + 2)
        busyUntil = CACurrentMediaTime() + 0.05
        state.onChange = { [weak self] change in self?.apply(change) }
        collectCellsForReuse()
        reloadRows()
        table.scrollRowToVisible(0)
        if title.isEmpty, state.blocks.count == 1, state.blocks[0].runs.isEmpty {
            focusTitle()
        }
        signposter.endInterval("showPage", interval)
    }

    func setTitle(_ newTitle: String) {
        guard newTitle != title else { return }
        title = newTitle
        if let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? TitleCell, cell.textView.string != newTitle {
            cell.configure(title: newTitle, edited: editedText, controller: self)
        }
        if !applyingChange { find?.update(afterEdit: true) }
    }

    // MARK: The line under the title

    func setEditedAt(_ date: Date?) {
        guard date != editedAt else { return }
        editedAt = date
        refreshEditedLine()
    }

    /// Called on every local edit, so it does nothing after the first.
    private func noteEdited() {
        guard !editedHere else { return }
        editedHere = true
        refreshEditedLine()
    }

    private func refreshEditedLine() {
        (table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? TitleCell)?.editedLabel.stringValue = editedText
    }

    var isSaveFailing = false {
        didSet {
            guard isSaveFailing != oldValue else { return }
            refreshEditedLine()
            if isSaveFailing, let window = table.window {
                NSAccessibility.post(element: window, notification: .announcementRequested,
                                     userInfo: [.announcement: editedText, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    var editedText: String {
        isSaveFailing ? "Not saved. Retrying…" : Self.editedText(editedAt, justNow: editedHere)
    }

    /// "Edited today at 14:02", "Edited yesterday at 18:40" or "Edited 3 Dec 2026", in the user's
    /// own date order and clock.
    static func editedText(_ date: Date?, justNow: Bool, now: Date = Date()) -> String {
        if justNow { return "Edited just now" }
        guard let date else { return "" }
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Edited today at \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Edited yesterday at \(time)"
        }
        return "Edited " + date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private func apply(_ change: EditorChange) {
        guard let state else { return }
        applyingChange = true
        linkField?.close(restore: false)
        defer { applyingChange = false; syncPageSelection() }
        if case .folding = change {} else { noteEdited() }
        figureNumbers = nil
        switch change {
        case .title(let title):
            setTitle(title)
            onTitleChange?(title)
            staleRows.insert(0)
            flushHeights()
        case .structure:
            clearSelection()
            closeSlashMenu()
            if let id = selectedDiagramID, !isDiagramBlock(id) { clearDiagramSelection() }
            // Row numbers change, and the table asks again for every height it needs.
            pendingRows.removeAll()
            keepDiagramCells()
            reloadRows()
        case .folding(let indexes):
            // Read first: removing the row that has the keyboard takes it away.
            let typing = table.window?.firstResponder as? BlockTextView
            for i in indexes {
                if let cell = loadedCell(ofBlock: i) { configure(cell, for: state.blocks[i], index: i) }
            }
            clearSelection()
            closeSlashMenu()
            updateRows()
            if let id = selectedDiagramID, let i = state.index(of: id), row(ofBlock: i) == nil { clearDiagramSelection() }
            // Only a caret that was inside has moved; otherwise the page and the keyboard stay where they are.
            if let typing, !typing.isTitle, state.focus?.blockID != typing.blockID { applyFocus() }
            return
        case .rows(let indexes):
            if let id = selectedDiagramID, !isDiagramBlock(id) { clearDiagramSelection() }
            updateRows()
            for i in indexes where state.blocks.indices.contains(i) {
                heights[state.blocks[i].id] = nil
                if let cell = loadedCell(ofBlock: i) { configure(cell, for: state.blocks[i], index: i) }
                if let row = row(ofBlock: i) {
                    staleRows.insert(row)
                    refreshSpacing(at: row - 1)
                    refreshSpacing(at: row + 1)
                }
            }
            //nested rows can separate two items in the same list
            if let first = indexes.min() {
                table.enumerateAvailableRowViews { rowView, row in
                    guard let i = self.blockIndex(ofRow: row), i > first, state.blocks[i].type == .numbered,
                          let cell = rowView.view(atColumn: 0) as? TextBlockCell else { return }
                    self.configure(cell, for: state.blocks[i], index: i)
                }
            }
            flushHeights()
        }
        if find?.editing != true { applyFocus() }
        find?.update(afterEdit: true)
    }

    func applyFocus() {
        guard let state, let focus = state.focus else { return }
        let row: Int
        if focus.isTitle {
            row = 0
        } else {
            guard let index = state.index(of: focus.blockID).flatMap(self.row(ofBlock:)) else { return }
            row = index
        }
        table.scrollRowToVisible(row)
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
        guard let tv = (cell as? TextBlockCell)?.blockTextView ?? (cell as? TitleCell)?.textView else { return }
        if table.window?.firstResponder !== tv { table.window?.makeFirstResponder(tv) }
        let count = tv.string.utf16.count
        let location = min(focus.offset, count)
        let range = NSRange(location: location, length: min(focus.length, count - location))
        if tv.selectedRange() != range { tv.setSelectedRange(range) }
        tv.scrollRangeToVisible(range)
    }

    private func focusTitle() {
        guard let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TitleCell else { return }
        DispatchQueue.main.async { [weak table] in table?.window?.makeFirstResponder(cell.textView) }
    }

    func toggleChecked(_ id: String) { state?.toggleChecked(id) }

    func toggleFolded(_ id: String) {
        if let tv = table.window?.firstResponder as? BlockTextView, tv.controller === self, !tv.isTitle {
            state?.focus = selection(in: tv)
            if pageInput.rows != nil { syncPageSelection() }
        }
        state?.toggleFolded(id)
    }

    /// The menu command: the toggle at the caret, or the one around it.
    func foldToggle(around id: String) {
        if let toggle = state?.toggleForCommand(at: id) { toggleFolded(toggle) }
    }

    // MARK: Diagram selection

    private func isDiagramBlock(_ id: String) -> Bool {
        guard let state, let i = state.index(of: id) else { return false }
        return state.blocks[i].type == .diagram
    }

    private func setDiagramSelection(_ id: String?) {
        let previous = selectedDiagramID
        guard id != previous else { return }
        selectedDiagramID = id
        for blockID in [previous, id].compactMap({ $0 }) {
            guard let i = state?.index(of: blockID),
                  let cell = loadedCell(ofBlock: i) as? DiagramBlockCell else { continue }
            cell.isBlockSelected = blockID == id
        }
    }

    func selectDiagram(_ id: String) -> Bool {
        guard let state, isDiagramBlock(id),
              table.window?.makeFirstResponder(table) == true else { return false }
        clearSelection()
        closeSlashMenu()
        state.focus = nil
        syncPageSelection()
        setDiagramSelection(id)
        return true
    }

    func clearDiagramSelection() { setDiagramSelection(nil) }

    func diagramMenu(for id: String) -> NSMenu? {
        guard selectDiagram(id) else { return nil }
        let menu = NSMenu()
        if let ai, ai.provider.supportsWorkspaceTools {
            let change = NSMenuItem(title: "Change with assistant", action: #selector(changeDiagramWithAssistant(_:)), keyEquivalent: "")
            change.target = self
            change.representedObject = id
            menu.addItem(change)
        }
        let delete = NSMenuItem(title: "Delete figure", action: #selector(deleteDiagramFromMenu(_:)), keyEquivalent: "")
        delete.target = self
        delete.representedObject = id
        menu.addItem(delete)
        return menu
    }

    @objc private func changeDiagramWithAssistant(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        ai?.compose("Change Fig. \(figureNumber(of: id)) so that ")
    }

    /// The diagram's place among the page's diagrams, from the top.
    func figureNumber(of blockID: String) -> Int {
        if figureNumbers == nil, let state {
            var numbers: [String: Int] = [:]
            for block in state.blocks where block.type == .diagram { numbers[block.id] = numbers.count + 1 }
            figureNumbers = numbers
        }
        return figureNumbers?[blockID] ?? 1
    }

    @objc private func deleteDiagramFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        deleteDiagram(id)
    }

    private func deleteDiagram(_ id: String) {
        guard isDiagramBlock(id) else { return }
        clearDiagramSelection()
        state?.delete(id)
    }

    func handleDiagramKey(_ event: NSEvent) -> Bool {
        guard let id = selectedDiagramID, let state,
              event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty else { return false }
        switch event.specialKey {
        case .backspace, .delete, .deleteForward:
            deleteDiagram(id)
        case .upArrow:
            moveFromBlock(id, direction: -1)
        case .downArrow:
            moveFromBlock(id, direction: 1)
        case _ where event.charactersIgnoringModifiers == "\u{1B}":
            clearDiagramSelection()
            if let next = state.neighbour(of: id, direction: -1) {
                focusBlock(next, direction: -1)
            } else if let next = state.neighbour(of: id, direction: 1) {
                focusBlock(next, direction: 1)
            } else {
                focusTitle()
            }
        default:
            return false
        }
        return true
    }

    @discardableResult
    private func moveFromBlock(_ id: String, direction: Int) -> Bool {
        if let next = state?.neighbour(of: id, direction: direction, where: { $0.hasText || $0 == .diagram }) {
            focusBlock(next, direction: direction)
        } else if direction < 0 {
            focusTitle()
        } else {
            return false
        }
        return true
    }

    private func focusBlock(_ id: String, direction: Int) {
        guard let state, let i = state.index(of: id) else { return }
        if state.blocks[i].type == .diagram {
            if selectDiagram(id), let row = row(ofBlock: i) { table.scrollRowToVisible(row) }
        } else {
            state.focus = Focus(blockID: id, offset: direction < 0 ? state.blocks[i].runs.utf16Count : 0)
            applyFocus()
        }
    }

    /// A diagram's content or height changed: refresh its rows in place.
    func reloadDiagrams() {
        defer { find?.update(afterEdit: true) }
        guard let state else { return }
        for (i, block) in state.blocks.enumerated() where block.type == .diagram {
            heights[block.id] = nil
            if let row = row(ofBlock: i) { staleRows.insert(row) }
            if let cell = loadedCell(ofBlock: i) { configure(cell, for: block, index: i) }
        }
        flushHeights()
    }

    // MARK: Heights

    private func textWidth(for block: Block) -> CGFloat {
        Theme.contentColumn(in: table.bounds.width).width - Theme.textInset(for: block) - (block.type == .code ? 16 : 0)
    }

    private func exactHeight(_ block: Block) -> CGFloat {
        let style = Theme.style(for: block.type)
        guard block.type.hasText else { return staticHeight(block) }
        return style.top + RichText.height(of: RichText.attributed(block), width: textWidth(for: block), lineHeight: style.lineHeight) + style.bottom
    }

    private func staticHeight(_ block: Block) -> CGFloat {
        switch block.type {
        case .divider: 2 * Theme.dividerPadding + 1
        case .diagram: DiagramBlockCell.rowHeight(for: block.props.diagramID.flatMap(diagram),
                                                  width: Theme.contentColumn(in: table.bounds.width).width - CGFloat(block.depth) * Theme.indentStep)
        default: 36
        }
    }

    private func estimatedHeight(_ block: Block) -> CGFloat {
        let style = Theme.style(for: block.type)
        guard block.type.hasText else { return staticHeight(block) }
        let perLine = max(12, textWidth(for: block) / (style.font.pointSize * 0.52))
        let text = block.plainText
        var lines = max(1, ceil(CGFloat(text.utf16.count) / perLine))
        if block.type == .code { lines = max(lines, CGFloat(text.split(separator: "\n", omittingEmptySubsequences: false).count)) }
        return style.top + lines * style.lineHeight + style.bottom
    }

    private var titleHeight: CGFloat {
        let style = Theme.titleStyle
        let text = NSAttributedString(string: title, attributes: RichText.attributes(style: style))
        let width = Theme.contentColumn(in: table.bounds.width).width
        return TitleCell.height(textHeight: RichText.height(of: text, width: width, lineHeight: style.lineHeight))
    }

    private func cachedHeight(_ block: Block) -> CGFloat? {
        guard let saved = heights[block.id], saved.block.type == block.type, saved.block.depth == block.depth,
              saved.block.runs == block.runs, saved.block.props.diagramID == block.props.diagramID else { return nil }
        return saved.height
    }

    /// Measures a block and remembers the result, counting the time against `measureSlice`.
    private func measuredHeight(_ block: Block) -> CGFloat {
        let start = CACurrentMediaTime()
        let exact = exactHeight(block)
        measureSpent += CACurrentMediaTime() - start
        heights[block.id] = (block, exact)
        return exact
    }

    /// Whether there is time left to measure a row away from the screen. When the table asks for
    /// hundreds of heights in one go (a page opening, the width changing), the rest get an estimate.
    private func canMeasureFarRow() -> Bool {
        let now = CACurrentMediaTime()
        guard now >= busyUntil else { return false }
        if now - measureWindowStart > Self.measureWindow {
            measureWindowStart = now
            measureSpent = 0
        }
        return measureSpent < Self.measureSlice
    }

    private func refreshNearRows() {
        let visible = table.rows(in: table.visibleRect)
        let margin = max(visible.length, 20)
        nearRows = max(0, visible.location - margin)..<(visible.location + visible.length + margin)
    }

    /// Measures the rows that were given an estimate, nearest the screen first, a slice at a time,
    /// so every row has its real height well before it can be scrolled into view.
    private func scheduleSettle() {
        guard !settleScheduled else { return }
        settleScheduled = true
        let wait = max(0, busyUntil - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.settlePendingRows() }
    }

    private func settlePendingRows() {
        settleScheduled = false
        guard let state, !pendingRows.isEmpty else { return }
        guard CACurrentMediaTime() >= busyUntil else { return scheduleSettle() }
        let visible = table.rows(in: table.visibleRect)
        let centre = visible.location + visible.length / 2
        let start = CACurrentMediaTime()
        var changed = IndexSet()
        while CACurrentMediaTime() - start < Self.measureSlice {
            let below = pendingRows.integerGreaterThanOrEqualTo(centre), above = pendingRows.integerLessThan(centre)
            guard let row = [below, above].compactMap({ $0 }).min(by: { abs($0 - centre) < abs($1 - centre) }) else { break }
            pendingRows.remove(row)
            guard let i = blockIndex(ofRow: row) else { continue }
            let block = state.blocks[i]
            guard cachedHeight(block) == nil else { continue }
            if abs(measuredHeight(block) - estimatedHeight(block)) > 0.5 { changed.insert(row) }
        }
        noteHeights(changed, holdingPosition: true)
        if !pendingRows.isEmpty { scheduleSettle() }
    }

    /// A row that is about to be shown with an estimate still standing (it came on screen before
    /// `settlePendingRows` reached it): measures it and corrects the table after this pass.
    private func settleHeight(_ block: Block, row: Int) {
        guard cachedHeight(block) == nil else { return }
        pendingRows.remove(row)
        if abs(measuredHeight(block) - estimatedHeight(block)) > 0.5 {
            staleRows.insert(row)
            holdPositionOnFlush = true
            guard !flushScheduled else { return }
            flushScheduled = true
            DispatchQueue.main.async { [weak self] in self?.flushHeights() }
        }
    }

    private func flushHeights() {
        flushScheduled = false
        let hold = holdPositionOnFlush
        holdPositionOnFlush = false
        guard !staleRows.isEmpty else { return }
        let rows = staleRows.filteredIndexSet { $0 < table.numberOfRows }
        staleRows.removeAll()
        noteHeights(rows, holdingPosition: hold)
    }

    /// Tells the table that these rows' heights changed, optionally `holdingPosition`.
    /// Not held for typing, where the edited row itself is the one that should stay put.
    private func noteHeights(_ rows: IndexSet, holdingPosition hold: Bool) {
        guard !rows.isEmpty else { return }
        let note = {
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            self.table.noteHeightOfRows(withIndexesChanged: rows)
            NSAnimationContext.endGrouping()
        }
        if hold { holdingPosition(changing: rows, note) } else { note() }
    }

    /// Runs `change`, which alters the heights of rows, and keeps what is being read where it is.
    /// The table keeps its scroll offset when a row changes height, so a change above the screen
    /// would move everything on it; here the offset moves by the same amount instead.
    private func holdingPosition(changing rows: IndexSet = [], _ change: () -> Void) {
        let clip = scrollView.contentView
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return change() }
        // The row nearest the middle of the screen that is not itself changing; if they all are, the top one.
        let middle = visible.location + visible.length / 2
        let row = (visible.location..<visible.location + visible.length).filter { !rows.contains($0) }
            .min { abs($0 - middle) < abs($1 - middle) } ?? visible.location
        let offset = table.rect(ofRow: row).minY - clip.bounds.minY
        change()
        let shift = table.rect(ofRow: row).minY - clip.bounds.minY - offset
        guard abs(shift) > 0.5 else { return }
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: shift)).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// The table works out row positions a block of about a hundred rows at a time, and only when
    /// the screen reaches a block. Done at that moment, the rows just scrolled into view land where
    /// its guess put them, a jump of up to a few lines. So after each scroll the blocks a little
    /// beyond the screen are worked out early, while nothing in them shows.
    private func scheduleResolveAhead() {
        guard !resolveAheadScheduled else { return }
        resolveAheadScheduled = true
        DispatchQueue.main.async { [weak self] in self?.resolveAhead() }
    }

    private func resolveAhead() {
        resolveAheadScheduled = false
        let visible = table.rows(in: table.visibleRect)
        guard state != nil, visible.length > 0 else { return }
        let last = table.numberOfRows - 1
        holdingPosition {
            _ = table.rect(ofRow: max(0, visible.location - Self.lookaheadRows))
            _ = table.rect(ofRow: min(last, visible.location + visible.length + Self.lookaheadRows))
        }
    }

    /// The table reports width changes from inside its own layout pass, where calling
    /// back into it is not allowed, so the re-measure runs on the next turn of the run loop.
    private func widthChanged() {
        guard !widthChangeScheduled else { return }
        widthChangeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            widthChangeScheduled = false
            slashMenu?.reposition()
            guard state != nil, table.numberOfRows > 0 else { return }
            // Every height is out of date. A window being dragged wider changes width on every
            // frame, so only the rows on screen are measured now; the rest get estimates and are
            // measured once the width has stopped changing.
            heights.removeAll(keepingCapacity: true)
            pendingRows.removeAll()
            let visible = table.rows(in: table.visibleRect)
            nearRows = max(0, visible.location - 4)..<(visible.location + visible.length + 4)
            busyUntil = CACurrentMediaTime() + 0.15
            noteHeights(IndexSet(integersIn: 0..<table.numberOfRows), holdingPosition: true)
        }
    }

    // MARK: Table data source and delegate

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        clearDiagramSelection()
        return true
    }

    /// The title, the blocks that have a row, then the space after the last block.
    func numberOfRows(in tableView: NSTableView) -> Int { state == nil ? 0 : shownBlocks.count + 2 }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard let state else { return 24 }
        if row == 0 { return titleHeight }
        if row == endRow {
            lastEndSpace = endSpaceHeight
            return lastEndSpace
        }
        guard let i = blockIndex(ofRow: row) else { return 24 }
        let block = state.blocks[i]
        let spacing = spacing(at: row)
        let adjustment = spacing.topChange + spacing.bottomChange
        if let known = cachedHeight(block) { return known + adjustment }
        // Measured here, the height is right before the row is ever laid out, so there is nothing to
        // correct once it shows.
        if !block.type.hasText || nearRows.contains(row) || canMeasureFarRow() { return measuredHeight(block) + adjustment }
        pendingRows.insert(row)
        scheduleSettle()
        return estimatedHeight(block) + adjustment
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let state else { return nil }
        if row == 0 {
            let cell: TitleCell = dequeue("title")
            cell.configure(title: title, edited: editedText, controller: self)
            find?.paint(cell, blockIndex: -1)
            return cell
        }
        if row == endRow {
            let cell: EndSpaceCell = dequeue("end")
            cell.controller = self
            return cell
        }
        guard let i = blockIndex(ofRow: row) else { return nil }
        let block = state.blocks[i]
        settleHeight(block, row: row)
        let cell: NSView = block.type.hasText ? dequeue("text") as TextBlockCell
            : block.type == .diagram ? diagramCells.removeValue(forKey: block.id) ?? dequeue("diagram") as DiagramBlockCell
            : dequeue("static") as StaticBlockCell
        configure(cell, for: block, index: i)
        return cell
    }

    /// Just before a page switch reloads the table: keeps the cells on screen for later pages' rows.
    /// `makeView(withIdentifier:)` gets none of them back after `reloadData`, so without this every
    /// page switch built its visible rows from scratch (about 20 ms, whatever the page's size).
    ///
    /// Only here, never while scrolling: a row view the table takes off screen can come back with
    /// its cell still expected inside, so the table alone decides when those cells are free.
    /// Each cell is detached as it is collected, so the table cannot recycle it as well: the pool
    /// only ever holds cells the table no longer has. Nothing draws before the reload refills the rows.
    /// Leftovers stay for later switches (pages need different kinds of cells, a diagram's being
    /// the costliest), up to a cap per kind.
    private func collectCellsForReuse() {
        diagramCells.values.forEach(spareDiagramCell)
        diagramCells.removeAll()
        for cell in loadedCells() {
            guard let id = cell.identifier, spareCells[id, default: []].count < Self.maxSpareCellsPerKind else { continue }
            cell.removeFromSuperview()
            spareCells[id, default: []].append(cell)
        }
    }

    /// Just before a structure change rebuilds the rows: takes the diagram cells on screen out of
    /// them, kept by block, for the same blocks' rows. Otherwise the table hands its diagram cells
    /// back in any order, and a drawing moved to another cell loads again, which restarts it.
    /// The same holds as for `collectCellsForReuse`: the rows are about to be rebuilt anyway.
    private func keepDiagramCells() {
        for case let cell as DiagramBlockCell in loadedCells() {
            cell.removeFromSuperview()
            diagramCells[cell.blockID] = cell
        }
        // Cells kept for blocks that are gone (a deleted diagram, in case of undo) are not kept forever.
        while diagramCells.count > 8, let (id, cell) = diagramCells.first {
            diagramCells[id] = nil
            spareDiagramCell(cell)
        }
    }

    /// The cells the table holds now, without asking it which rows are on screen: that can lay it out, and
    /// between a change to the blocks and `reloadData` it would ask for the heights of rows that are gone.
    private func loadedCells() -> [NSTableCellView] {
        var cells: [NSTableCellView] = []
        table.enumerateAvailableRowViews { rowView, _ in
            if let cell = rowView.view(atColumn: 0) as? NSTableCellView { cells.append(cell) }
        }
        return cells
    }

    private func spareDiagramCell(_ cell: DiagramBlockCell) {
        let id = NSUserInterfaceItemIdentifier("diagram")
        if spareCells[id, default: []].count < Self.maxSpareCellsPerKind { spareCells[id, default: []].append(cell) }
    }

    /// The previous page's cells first, then the table's own recycling (scrolling), then a new cell.
    private func dequeue<Cell: NSTableCellView>(_ name: String) -> Cell {
        let id = NSUserInterfaceItemIdentifier(name)
        if let cell = spareCells[id]?.popLast() as? Cell { return cell }
        if let cell = table.makeView(withIdentifier: id, owner: nil) as? Cell { return cell }
        cellsCreated += 1
        let cell = Cell(frame: NSRect(x: 0, y: 0, width: table.bounds.width, height: 30))
        cell.identifier = id
        return cell
    }

    private func configure(_ view: NSView, for block: Block, index: Int) {
        find?.paint(view, blockIndex: index)
        if let row = row(ofBlock: index), let cell = view as? FlippedCell {
            cell.spacing = spacing(at: row)
            cell.pageSelection = highlight(row: row)
        }
        if let cell = view as? TextBlockCell {
            cell.configure(block, number: block.type == .numbered ? (state?.listNumber(at: index) ?? 1) : 0, controller: self)
        } else if let cell = view as? DiagramBlockCell {
            cell.configure(block, diagram: block.props.diagramID.flatMap(diagram), number: figureNumber(of: block.id), controller: self)
        } else if let cell = view as? StaticBlockCell {
            let target = block.type == .pageLink ? block.props.targetPageID ?? "" : ""
            cell.configure(block, title: target.isEmpty ? "" : titleOfPage(target), icon: target.isEmpty ? nil : iconOfPage(target), controller: self)
        }
    }

    // Drag a row by the margin beside it to reorder.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let source = blockIndex(ofRow: row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(source), forType: Self.dragType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        // Dropping above the end space moves the block to the end of the page.
        dropOperation == .above && (1...endRow).contains(row) ? .move : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let source = info.draggingPasteboard.string(forType: Self.dragType).flatMap(Int.init) else { return false }
        drop(block: source, aboveRow: row)
        return true
    }

    func drop(block source: Int, aboveRow row: Int) {
        guard let state else { return }
        state.move(from: source, to: blockIndex(ofRow: row) ?? state.blocks.count)
    }

    // MARK: Text view delegate

    private func selection(in view: BlockTextView) -> Focus {
        let range = view.selectedRange()
        return Focus(blockID: view.blockID, offset: range.location, length: range.length)
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard let tv = textView as? BlockTextView else { return true }
        if !tv.isTitle {
            guard let state, let i = state.index(of: tv.blockID), state.blocks[i].type.hasText else { return false }
        }
        selectionBeforeEdit = selection(in: tv)
        typedSlashAt = !isPasting && replacementString == "/" ? range.location : nil
        return true
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = notification.object as? BlockTextView, !tv.hasMarkedText(), !tv.updatingComposition else { return }
        commitText(in: tv)
    }

    func commitText(in tv: BlockTextView) {
        defer { find?.update(afterEdit: true) }
        let typedSlash = typedSlashAt
        typedSlashAt = nil
        let after = selection(in: tv)
        // The input method selects the current candidate while converting it.
        let before = tv.compositionStart.map { Focus(blockID: tv.blockID, offset: $0.location, length: $0.length) }
            ?? selectionBeforeEdit ?? after
        //formatting updates the text storage directly and calls didChangeText
        let edit: TextEdit
        // A dead key can send an empty edit before setting marked text.
        if tv.replacingPageSelection {
            if let state, let i = state.index(of: tv.blockID), state.blocks[i].plainText == tv.string {
                selectionBeforeEdit = nil
                return
            }
            tv.replacingPageSelection = false
            edit = .finishRangeReplacement
        } else if tv.compositionStart != nil { edit = .composition }
        else if insertingBreak { edit = .lineBreak }
        else if isPasting { edit = .paste }
        else { edit = selectionBeforeEdit == nil ? .formatting : .typing }
        selectionBeforeEdit = nil
        if tv.isTitle {
            state?.editTitle(from: title, to: tv.string, replacing: before, after: after, edit: edit)
            title = tv.string
            noteEdited()
            onTitleChange?(tv.string)
            staleRows.insert(0)
            flushHeights()
            return
        }
        guard let state, state.index(of: tv.blockID) != nil else { return }
        noteEdited()
        let caret = after.offset
        // A Markdown shortcut may restyle the row; `apply(.rows)` has then already refreshed it.
        let converted = state.setRuns(RichText.runs(from: tv.attributedString()), for: tv.blockID, caret: caret,
                                      selectionLength: after.length, replacing: before, edit: edit)
        if !converted, let j = state.index(of: tv.blockID) {
            let previous = heights[tv.blockID]
            let height = measuredHeight(state.blocks[j])
            if let row = row(ofBlock: j) {
                if height != previous?.height { staleRows.insert(row) }
                if let next = blockIndex(ofRow: row + 1) {
                    let below = state.blocks[next]
                    if Theme.topPadding(for: below, after: previous?.block) != Theme.topPadding(for: below, after: state.blocks[j]) {
                        refreshSpacing(at: row + 1)
                    }
                }
                flushHeights()
            }
        }
        if slashMenu != nil {
            refreshSlashMenu(in: tv)
        } else if let at = typedSlash, caret == at + 1, let j = state.index(of: tv.blockID),
                  state.blocks[j].type.hasText, state.blocks[j].type != .code, SlashMenu.opens(in: tv.string, slashAt: at) {
            openSlashMenu(in: tv, anchor: at)
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let tv = notification.object as? BlockTextView else { return }
        verticalColumn = nil
        if !applyingChange, table.window?.firstResponder === tv {
            state?.focus = selection(in: tv)
            if pageInput.rows != nil { syncPageSelection() }
        }
        selectionChanged(in: tv)
        if slashMenu != nil { refreshSlashMenu(in: tv) }
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let tv = textView as? BlockTextView, let state else { return false }
        if tv.hasMarkedText() {
            // The input method saw the key first. AppKit's fallback would replace the candidate with a tab.
            return selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:))
        }
        let range = tv.selectedRange()
        state.focus = selection(in: tv)
        if slashMenu?.session.blockID == tv.blockID, let handled = slashMenuKey(selector) { return handled }
        if selector == #selector(NSResponder.cancelOperation(_:)), find?.isOpen == true { find?.finish(); return true }
        if navigate(from: tv, command: selector) { return true }

        if tv.isTitle {
            guard selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.insertTab(_:)) else { return false }
            if let first = state.blocks.first(where: { $0.type.hasText }) {
                state.focus = Focus(blockID: first.id, offset: 0)
                applyFocus()
            } else {
                state.insertBlock(Block(type: .paragraph), after: nil)
            }
            return true
        }

        let id = tv.blockID
        let isCode = state.index(of: id).map { state.blocks[$0].type == .code } ?? false
        switch selector {
        case #selector(NSResponder.insertLineBreak(_:)):
            insertingBreak = true
            defer { insertingBreak = false }
            tv.insertText("\n", replacementRange: range)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if isCode { return false }
            state.split(id, at: range.location, replacing: range.length)
            return true
        case #selector(NSResponder.deleteBackward(_:)):
            guard range.location == 0, range.length == 0 else { return false }
            state.deleteBackwardAtStart(id)
            return true
        case #selector(NSResponder.insertTab(_:)):
            if isCode { tv.insertText("    ", replacementRange: range); return true }
            state.indent(id)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            state.outdent(id)
            return true
        case #selector(NSResponder.deleteForward(_:)):
            guard range.length == 0, range.location == tv.string.utf16.count,
                  let row = state.index(of: id).flatMap(row(ofBlock:)), let next = blockIndex(ofRow: row + 1) else { return false }
            if state.blocks[next].type == .diagram { return selectDiagram(state.blocks[next].id) }
            state.deleteForwardAtEnd(id)
            return true
        default:
            return false
        }
    }

    // MARK: Slash menu

    private func openSlashMenu(in tv: BlockTextView, anchor: Int) {
        var session = SlashMenuSession(blockID: tv.blockID, anchor: anchor, commands: SlashMenu.commands(includingAI: ai != nil, figure: ai?.provider.supportsWorkspaceTools == true))
        guard session.update(text: tv.string, caret: tv.selectedRange().location) else { return }
        let menu = SlashMenuPresenter(session: session, textView: tv) { [weak self, weak tv] command in
            guard let self, let tv else { return }
            chooseSlashCommand(command, in: tv)
        }
        menu.model.onDismiss = { [weak self] in self?.closeSlashMenu() }
        slashMenu = menu
        menu.show()
    }

    /// Follows an edit or caret move in the menu's block; closes the menu when the "/" query ends.
    private func refreshSlashMenu(in tv: BlockTextView) {
        guard let menu = slashMenu, menu.session.blockID == tv.blockID else { return }
        var session = menu.session
        let selection = tv.selectedRange()
        guard selection.length == 0, session.update(text: tv.string, caret: selection.location) else {
            closeSlashMenu()
            return
        }
        if session != menu.session { menu.update(session) }
    }

    func closeSlashMenu() {
        slashMenu?.close()
        slashMenu = nil
    }

    /// Keys the menu takes while it is open; nil lets the editor handle the key as usual.
    private func slashMenuKey(_ selector: Selector) -> Bool? {
        guard let menu = slashMenu else { return nil }
        switch selector {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            var session = menu.session
            session.move(selector == #selector(NSResponder.moveUp(_:)) ? -1 : 1)
            menu.update(session)
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            // With nothing matching, Return closes the menu and does what it normally does.
            guard let command = menu.session.selectedCommand else {
                closeSlashMenu()
                return nil
            }
            menu.model.onChoose?(command)
            return true
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
            closeSlashMenu()
            return true
        default:
            return nil
        }
    }

    /// Removes the typed "/query", then turns the block into the chosen type or hands over to the assistant.
    func chooseSlashCommand(_ command: SlashCommand, in tv: BlockTextView) {
        guard let menu = slashMenu, let state else { return }
        let typed = menu.session.typedRange
        closeSlashMenu()
        let id = tv.blockID
        let length = (tv.string as NSString).length
        guard typed.lowerBound < length else { return }
        let query = typed.lowerBound..<min(typed.upperBound, length)
        switch command.action {
        case .turnInto(let type):
            state.focus = selection(in: tv)
            state.setType(type, for: id, removing: query)
        case .askAI:
            tv.insertText("", replacementRange: NSRange(query))
            beginInlineEdit(blockID: id, range: NSRange(location: typed.lowerBound, length: 0), text: "")
        case .figure:
            tv.insertText("", replacementRange: NSRange(query))
            ai?.compose("Add a figure to this page that shows ")
        }
    }
}

extension BlockTextView {
    //a paste can be one character, just like a keystroke
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        paste(from: pasteboard)
    }

    func paste(from board: NSPasteboard, matchingStyle: Bool = false) -> Bool {
        guard isEditable, let controller, let state = controller.state else { return false }
        controller.closeSlashMenu()
        controller.isPasting = true
        defer { controller.isPasting = false }
        let range = selectedRange()
        if isTitle {
            guard let text = board.string(forType: .string), !text.isEmpty else { return false }
            insertText(text, replacementRange: range)
            scrollRangeToVisible(selectedRange())
            return true
        }
        guard let i = state.index(of: blockID), let storage = textStorage else { return false }
        // A freshly configured row can still have the block's default typing
        // attributes. Match the selected text, or the run beside the caret.
        let index = range.length > 0 ? range.location : max(0, range.location - 1)
        let style = storage.length == 0 ? typingAttributes : storage.attributes(at: index, effectiveRange: nil)
        let marks = Marks(rawValue: style[RichText.marksKey] as? Int ?? 0)
        let link = storage.interiorLink(at: range)
        let literal = matchingStyle || state.blocks[i].type == .code
        if !literal, Clipboard.pasteAddress(from: board, into: state, at: Focus(blockID: blockID, offset: range.location, length: range.length), marks: marks) {
            return true
        }
        guard let blocks = Clipboard.blocks(from: board, startingAt: state.listNumber(at: i), literal: literal,
                                            marks: marks, link: link) else { return false }
        state.replaceText(in: blockID, range: range.location..<NSMaxRange(range), with: blocks, pasting: true)
        return true
    }
}
