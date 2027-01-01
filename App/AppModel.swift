import AppKit
import FlotionAI
import FlotionCore
import FlotionEditor
import Observation
import os

let signposter = OSSignposter(subsystem: "app.flotion.Flotion", category: "Performance")

/// App-wide state: the workspace, the page tree and the open page's editor.
/// Database work happens off the main actor; this type only ever holds value snapshots.
@MainActor @Observable
final class AppModel {
    let workspace: Workspace?
    var startupError: String?

    var pages: [Page] = []
    var trash: [Page] = []
    var selectedPageID: String?
    var title: String = ""
    var expanded: Set<String> = []
    var showQuickFind = false
    /// Text selected in the editor; the AI panel and "Edit with assistant" act on it.
    var selection: EditorSelection?
    @ObservationIgnored private(set) var ai: AIController?

    /// Not observed: the AppKit editor listens to it directly.
    @ObservationIgnored private(set) var editor: EditorState? {
        // The outgoing editor can still accept keystrokes while the next page loads.
        willSet { collectChanges(from: editor) }
    }
    /// Bumped whenever `editor` is replaced, so the editor view knows to rebind.
    var editorGeneration = 0
    /// Diagrams used by the open page, and a counter bumped when any of them changes.
    @ObservationIgnored private(set) var diagrams: [String: Diagram] = [:]
    var diagramGeneration = 0

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var pending: [String: PendingPage] = [:]
    private var saveFailures = 0
    var isSaveFailing: Bool { saveFailures >= 2 }
    @ObservationIgnored private var saveGeneration = 0
    @ObservationIgnored private var openRequest = 0
    private let writes = DispatchQueue(label: "app.flotion.editor.saves")
    @ObservationIgnored private var changeToken: ChangeNotifier.ObservationToken?

    init() {
        let url = ProcessInfo.processInfo.environment["FLOTION_DB"].map { URL(fileURLWithPath: $0) } ?? Flotion.defaultDatabaseURL
        do {
            workspace = try Workspace(url: url)
        } catch {
            workspace = nil
            startupError = "Flotion could not open its database at \(url.path): \(error.localizedDescription)"
        }
        ai = workspace.map { AIController(workspace: $0) }
    }

    // MARK: Navigation and export

    /// Opens a page and expands its ancestors so it is visible in the sidebar.
    func reveal(_ pageID: String) async {
        var cursor = pages.first { $0.id == pageID }?.parentID
        while let id = cursor {
            expanded.insert(id)
            cursor = pages.first { $0.id == id }?.parentID
        }
        await open(pageID)
    }

    func exportMarkdown() {
        guard let editor else { return }
        let name = title.isEmpty ? "Untitled" : title
        let markdown = "# \(name)\n\n" + MarkdownCodec.render(editor.blocks) + "\n"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-") + ".md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    // MARK: Assistant

    /// What the assistant is told about the user's current view.
    func pageContext() -> PageContext? {
        guard let editor, let pageID = selectedPageID else { return nil }
        return PageContext(pageID: pageID, title: title, markdown: MarkdownCodec.render(editor.blocks), selection: selection?.text)
    }

    /// Sends a chat message. Pending edits are saved first, so the model reads what the user sees.
    func sendChat(_ text: String) async {
        guard let ai else { return }
        await flush()
        ai.send(text, context: pageContext())
    }

    /// Opens the panel and sends (used by "Turn into a figure").
    func askChat(_ text: String) {
        ai?.isPanelOpen = true
        Task { await sendChat(text) }
    }

    func start() async {
        guard let workspace, pages.isEmpty else { return }
        let state = signposter.beginInterval("launch")
        await reloadPages()
        if pages.isEmpty {
            _ = try? await Task.detached { try Self.createWelcome(in: workspace) }.value
            await reloadPages()
        }
        let last = AppDefaults.store.string(forKey: "lastPageID")
        let target = pages.first { $0.id == last } ?? pages.first { $0.parentID == nil }
        if let target { await open(target.id) }
        signposter.endInterval("launch", state)

        changeToken = ChangeNotifier.observe { [weak self] in
            Task { @MainActor in await self?.refreshFromDisk() }
        }
    }

    // MARK: Page tree

    func children(of parentID: String?) -> [Page] {
        pages.filter { $0.parentID == parentID }.sorted { $0.position < $1.position }
    }

    func title(of pageID: String) -> String {
        let t = pages.first { $0.id == pageID }?.title ?? ""
        return t.isEmpty ? "Untitled" : t
    }

    func reloadPages() async {
        guard let workspace else { return }
        while true {
            let generation = saveGeneration
            guard var (live, archived) = try? await Task.detached(operation: {
                (try workspace.pages(), try workspace.archivedPages())
            }).value else { return }
            guard generation == saveGeneration else { continue }
            for i in live.indices {
                if let title = pending[live[i].id]?.title { live[i].title = title }
            }
            for i in archived.indices {
                if let title = pending[archived[i].id]?.title { archived[i].title = title }
            }
            pages = live
            trash = archived
            return
        }
    }

    /// If a save committed during a read, its pending overlay may already be gone.
    private func loadPage(_ id: String) async -> (blocks: [Block], diagrams: [String: Diagram])? {
        guard let workspace else { return nil }
        while true {
            let generation = saveGeneration
            guard let blocks = try? await Task.detached(operation: { try workspace.blocks(pageID: id) }).value else { return nil }
            let diagrams = await loadDiagrams(for: blocks)
            guard generation == saveGeneration else { continue }
            return (pending[id]?.applying(to: blocks) ?? blocks, diagrams)
        }
    }

    func open(_ pageID: String) async {
        openRequest += 1
        let request = openRequest
        guard pageID != selectedPageID || editor == nil else { return }
        let state = signposter.beginInterval("openPage")
        defer { signposter.endInterval("openPage", state) }
        await flush()
        guard request == openRequest, let page = await loadPage(pageID), request == openRequest else { return }
        diagrams = page.diagrams
        let editor = EditorState(pageID: pageID, blocks: page.blocks)
        editor.onDirty = { [weak self, weak editor] in
            guard let self else { return }
            if self.editor !== editor { self.collectChanges(from: editor) }
            self.scheduleSave()
        }
        self.editor = editor
        selectedPageID = pageID
        title = pending[pageID]?.title ?? pages.first { $0.id == pageID }?.title ?? ""
        editorGeneration += 1
        AppDefaults.store.set(pageID, forKey: "lastPageID")
        if editor.hasPendingChanges { scheduleSave() }
    }

    func newPage(under parentID: String? = nil) async {
        guard let workspace else { return }
        guard let page = try? await Task.detached(operation: { try workspace.createPage(title: "", parentID: parentID) }).value else { return }
        if let parentID { expanded.insert(parentID) }
        await reloadPages()
        await open(page.id)
    }

    func setTitle(_ newTitle: String) {
        guard let id = selectedPageID, newTitle != title else { return }
        title = newTitle
        if let i = pages.firstIndex(where: { $0.id == id }) { pages[i].title = newTitle }
        pending[id, default: PendingPage()].title = newTitle
        scheduleSave()
    }

    func archive(_ pageID: String) async {
        guard let workspace else { return }
        if pageID == selectedPageID { await flush() }
        _ = try? await Task.detached { try workspace.archivePage(id: pageID) }.value
        await reloadPages()
        if !pages.contains(where: { $0.id == selectedPageID }) {
            editor = nil
            selectedPageID = nil
            editorGeneration += 1
            if let next = pages.first(where: { $0.parentID == nil }) { await open(next.id) }
        }
    }

    func restore(_ pageID: String) async {
        guard let workspace else { return }
        _ = try? await Task.detached { try workspace.restorePage(id: pageID) }.value
        await reloadPages()
        await open(pageID)
    }

    func deleteForever(_ pageID: String) async {
        guard let workspace else { return }
        guard let deleted = try? await Task.detached(operation: { try workspace.deletePagePermanently(id: pageID) }).value else { return }
        if let selectedPageID, deleted.contains(selectedPageID) {
            editor = nil
            self.selectedPageID = nil
            editorGeneration += 1
        }
        for id in deleted { pending[id] = nil }
        if pending.isEmpty && editor?.hasPendingChanges != true { saveFailures = 0 }
        await reloadPages()
    }

    // MARK: Saving

    /// A page keeps its latest value for each block until SQLite commits that revision.
    /// A deletion replaces an upsert and undoing the deletion replaces it again.
    private struct PendingPage: Sendable {
        var title: String? { didSet { revision = UUID() } }
        var upserts: [String: Block] = [:]
        var deletes: Set<String> = []
        var isEdit = false
        var revision = UUID()

        @MainActor mutating func collect(_ editor: EditorState) {
            let changes = editor.takePendingChanges()
            for block in changes.upserts {
                deletes.remove(block.id)
                upserts[block.id] = block
            }
            for id in changes.deletes {
                upserts[id] = nil
                deletes.insert(id)
            }
            isEdit = isEdit || changes.isEdit
            revision = UUID()
        }

        func applying(to blocks: [Block]) -> [Block] {
            guard !upserts.isEmpty || !deletes.isEmpty else { return blocks }
            var result = blocks.filter { upserts[$0.id] == nil && !deletes.contains($0.id) }
            result.append(contentsOf: upserts.values)
            return result.sorted { $0.position < $1.position }
        }
    }

    private func collectChanges(from editor: EditorState?) {
        guard let editor, editor.hasPendingChanges else { return }
        pending[editor.pageID, default: PendingPage()].collect(editor)
    }

    private func scheduleSave(after delay: Duration = .milliseconds(300)) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.flush()
        }
    }

    nonisolated private static func write(_ batch: [String: PendingPage], to workspace: Workspace) -> Set<String> {
        var resolved = Set<String>()
        for (id, page) in batch {
            do {
                try workspace.saveEditorChanges(pageID: id, upserts: Array(page.upserts.values), deletes: Array(page.deletes),
                                                isEdit: page.isEdit, title: page.title)
            } catch FlotionError.notFound {
                // A permanent deletion by another writer ends retries for this page.
            } catch {
                continue
            }
            resolved.insert(id)
        }
        return resolved
    }

    private func finish(_ batch: [String: PendingPage], resolved: Set<String>, quitting: Bool = false) {
        if !resolved.isEmpty { saveGeneration += 1 }
        for id in resolved where pending[id]?.revision == batch[id]?.revision {
            pending[id] = nil
        }
        guard !pending.isEmpty else {
            if editor?.hasPendingChanges != true { saveFailures = 0 }
            return
        }
        guard batch.keys.contains(where: { pending[$0] != nil && !resolved.contains($0) }) else { return }
        let wasFailing = isSaveFailing
        if !wasFailing { saveFailures += 1 }
        guard !quitting else { return }
        scheduleSave(after: .seconds(1))
        if !wasFailing && isSaveFailing, let window = AppDelegate.mainWindow(in: NSApp.windows, currentMain: NSApp.mainWindow) {
            let alert = NSAlert()
            alert.messageText = "Save failed. Retrying…"
            alert.beginSheetModal(for: window)
        }
    }

    /// Submit in main-actor order, including when quit overtakes an asynchronous save.
    func flush() async {
        guard let workspace else { return }
        collectChanges(from: editor)
        guard !pending.isEmpty else { return }
        let batch = pending
        let state = signposter.beginInterval("save")
        let resolved: Set<String> = await withCheckedContinuation { continuation in
            writes.async { continuation.resume(returning: Self.write(batch, to: workspace)) }
        }
        finish(batch, resolved: resolved)
        signposter.endInterval("save", state)
    }

    /// Termination cannot wait for the next timer. Only an explicit choice abandons a failed write.
    func flushNow(retry: @MainActor (NSAlert) -> Bool = { $0.runModal() == .alertFirstButtonReturn }) {
        guard let workspace else { return }
        saveTask?.cancel()
        while true {
            collectChanges(from: editor)
            guard !pending.isEmpty else { return }
            let batch = pending
            let resolved = writes.sync { Self.write(batch, to: workspace) }
            finish(batch, resolved: resolved, quitting: true)
            guard !pending.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = "Changes couldn’t be saved."
            alert.addButton(withTitle: "Try Again")
            alert.addButton(withTitle: "Quit Without Saving").hasDestructiveAction = true
            if !retry(alert) { return }
        }
    }

    // MARK: Changes made by another process (MCP clients, the in-app AI)

    func refreshFromDisk() async {
        await reloadPages()
        guard let editor, let pageID = selectedPageID else { return }
        guard pages.contains(where: { $0.id == pageID }) else {
            self.editor = nil
            selectedPageID = nil
            editorGeneration += 1
            return
        }
        title = pages.first { $0.id == pageID }?.title ?? title
        if let fresh = await loadPage(pageID), self.editor === editor {
            let diagramsChanged = fresh.diagrams != diagrams
            diagrams = fresh.diagrams
            editor.applyRemote(fresh.blocks)
            if diagramsChanged { diagramGeneration += 1 }
        }
    }

    private func loadDiagrams(for blocks: [Block]) async -> [String: Diagram] {
        guard let workspace else { return [:] }
        let ids = blocks.compactMap { $0.type == .diagram ? $0.props.diagramID : nil }
        guard !ids.isEmpty else { return [:] }
        return await Task.detached {
            var out: [String: Diagram] = [:]
            for id in ids { if let d = try? workspace.diagram(id: id) { out[id] = d } }
            return out
        }.value
    }

    // MARK: First run

    nonisolated static func createWelcome(in workspace: Workspace) throws {
        let markdown = """
            A few things to try:

            - Type `/` to pick a block type
            - Or use Markdown: `#` for a heading, `-` for a list, `[]` for a to-do, `>` for a quote
            - **Tab** and **Shift-Tab** indent and outdent list items
            - Drag a block by the space to its left to reorder it

            ## Connect the assistant

            - [ ] Open Settings and sign in to Claude, ChatGPT or Antigravity
            - [ ] Ask the assistant to add a figure to a page, or type `/figure`

            ---

            Everything is saved as you type.
            """
        try workspace.createPage(title: "Getting started", blocks: MarkdownCodec.parse(markdown))
    }
}
