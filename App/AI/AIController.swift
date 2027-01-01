import AppKit
import FlotionAI
import FlotionCore
import Observation

/// The text the user has selected in the editor, kept so the AI can act on it.
struct EditorSelection: Equatable {
    var blockID: String
    var range: NSRange
    var text: String
}

/// App-level AI state: the provider, its sign-in status, and the chat conversation.
@MainActor @Observable
final class AIController {
    @ObservationIgnored let workspace: Workspace
    /// The MCP server shipped inside the app bundle; the in-app AI uses the same one external clients use.
    @ObservationIgnored let serverURL: URL
    @ObservationIgnored private let usesFakeProviders: Bool
    @ObservationIgnored private let usesInjectedProviders: Bool
    @ObservationIgnored private var providers: [AssistantService: any AIProvider] = [:]
    @ObservationIgnored private let scratch: URL
    @ObservationIgnored private var inFlightRefresh: (generation: Int, token: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var cacheGeneration = 0
    @ObservationIgnored private var lastCompletedGeneration: Int?
    @ObservationIgnored private var lastRefreshCompletedAt: ContinuousClock.Instant?
    @ObservationIgnored private var configuredModel: AssistantModel?
    @ObservationIgnored private var knownCatalogIDs: Set<String>
    private static let refreshCooldown: Duration = .seconds(45)

    private struct CachedModel: Decodable {
        let service: String
        let alias: String
        let name: String
    }

    private(set) var statuses: [AssistantService: AIProviderStatus] = [:]
    private(set) var modelCatalogs: [AssistantService: [AssistantModel]] = [:]
    /// Services whose cached model catalog was hydrated from disk and not yet verified by a live probe.
    private(set) var unverifiedCatalogServices: Set<AssistantService> = []
    private(set) var loadingModelCatalogs: Set<AssistantService> = []
    /// Providers whose last status check timed out or failed before reporting a state.
    private(set) var failedStatusChecks: Set<AssistantService> = []
    private(set) var enabledIDs: Set<String>
    private(set) var customModels: [AssistantModel]
    private(set) var selectedModelID: String
    let chat: ChatSession

    var isPanelOpen: Bool = AppDefaults.store.bool(forKey: "aiPanelOpen") {
        didSet {
            if !isPanelOpen { composeRequest = 0 }
            AppDefaults.store.set(isPanelOpen, forKey: "aiPanelOpen")
            prewarm()
        }
    }
    /// What is typed in the composer, not yet sent. Kept here so it survives the panel closing.
    var draft = ""
    /// Bumped by `compose`, so the panel focuses its composer.
    private(set) var composeRequest = 0

    var allModels: [AssistantModel] {
        var seen = Set<String>()
        let discovered = AssistantService.allCases.flatMap { modelCatalogs[$0] ?? [] }
        return (AssistantModel.suggested + customModels + discovered).filter { seen.insert($0.id).inserted }
    }
    var visibleModels: [AssistantModel] {
        let visible = allModels.filter { enabledIDs.contains($0.id) }
        return visible.isEmpty ? [.claudeDefault] : visible
    }
    var selectedModel: AssistantModel {
        let visible = visibleModels
        return visible.first { $0.id == selectedModelID } ?? visible[0]
    }
    var status: AIProviderStatus? { statuses[selectedModel.service] }
    var isReady: Bool {
        if case .ready = status { return true }
        return false
    }

    var provider: any AIProvider { providers[selectedModel.service]! }

    convenience init(workspace: Workspace) {
        self.init(workspace: workspace, injectedProviders: nil)
    }

    init(workspace: Workspace, injectedProviders: [AssistantService: any AIProvider]?) {
        self.workspace = workspace
        serverURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/flotion-mcp")
        scratch = workspace.url.deletingLastPathComponent().appendingPathComponent("ai-workdir", isDirectory: true)
        usesInjectedProviders = injectedProviders != nil
        #if DEBUG || SELFTEST
        usesFakeProviders = !usesInjectedProviders && ProcessInfo.processInfo.environment["FLOTION_FAKE_AI"] == "1"
        #else
        usesFakeProviders = false
        #endif

        let defaults = AppDefaults.store
        let savedModels = defaults.data(forKey: "assistantCustomModels")
            .flatMap { try? JSONDecoder().decode([AssistantModel].self, from: $0) } ?? []
        let legacyAlias = defaults.string(forKey: "aiModel") ?? ""
        let legacy = AssistantModel(service: .claude, alias: legacyAlias, name: legacyAlias)
        func migratedID(_ id: String) -> String {
            id.hasPrefix("gemini:") ? "antigravity:" : id
        }
        let previousID = migratedID(defaults.string(forKey: "assistantModel") ?? legacy.id)
        var models = savedModels.filter { !AssistantModel.suggested.contains($0) }
        if defaults.string(forKey: "assistantModel") == nil,
           !(AssistantModel.suggested + models).contains(where: { $0.id == legacy.id }) {
            models.append(legacy)
        }
        let cachedCatalogs = Self.decodeCachedCatalogs(from: defaults.data(forKey: "assistantCachedCatalogs"))
        let discovered = AssistantService.allCases.flatMap { cachedCatalogs[$0] ?? [] }
        let allModels = AssistantModel.suggested + models + discovered
        let enabled = Set((defaults.stringArray(forKey: "assistantEnabledModels") ?? allModels.filter { $0.service == .claude }.map(\.id)).map(migratedID))
        let visible = allModels.filter { enabled.contains($0.id) }
        let initialID = enabled.contains(previousID) ? previousID : (visible.first ?? .claudeDefault).id
        knownCatalogIDs = Set((defaults.stringArray(forKey: "assistantKnownCatalogIDs") ?? []).filter { !$0.hasPrefix("gemini:") })
        modelCatalogs = cachedCatalogs
        unverifiedCatalogServices = Set(cachedCatalogs.keys)
        customModels = models
        enabledIDs = enabled.isEmpty ? [initialID] : enabled
        selectedModelID = initialID
        let claude: any AIProvider = injectedProviders?[.claude]
            ?? (usesFakeProviders
                ? Self.fakeProvider(workspace: workspace, sessionID: "fake-session")
                : ClaudeCodeProvider(workingDirectory: scratch))
        chat = ChatSession(provider: claude, workspace: workspace, server: serverURL)
        providers[.claude] = claude
        for (service, cli) in [(AssistantService.openAI, AccountCLIProvider.CLI.codex), (.antigravity, .agy)] {
            providers[service] = injectedProviders?[service]
                ?? (usesFakeProviders
                    ? Self.fakeProvider(workspace: workspace, sessionID: nil)
                    : AccountCLIProvider(cli, directory: scratch))
        }
        selectCurrentProvider()
        persistModels()
    }

    // decode each provider entry independently so one corrupt catalog never drops the others
    private static func decodeCachedCatalogs(from data: Data?) -> [AssistantService: [AssistantModel]] {
        guard let data,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var catalogs: [AssistantService: [AssistantModel]] = [:]
        for (key, value) in raw {
            guard let service = AssistantService(rawValue: key),
                  let array = value as? [Any],
                  let entryData = try? JSONSerialization.data(withJSONObject: array),
                  let entries = try? JSONDecoder().decode([CachedModel].self, from: entryData) else { continue }
            var seen = Set<String>()
            let items = entries.compactMap { entry -> AssistantModel? in
                guard entry.service == key, !entry.alias.isEmpty else { return nil }
                let item = AssistantModel(service: service, alias: entry.alias,
                                          name: entry.name.isEmpty ? entry.alias : entry.name)
                return seen.insert(item.id).inserted ? item : nil
            }
            if !items.isEmpty {
                catalogs[service] = items
            }
        }
        return catalogs
    }

    func invalidateModelCaches() {
        cacheGeneration += 1
        lastRefreshCompletedAt = nil
        if let current = inFlightRefresh, current.generation < cacheGeneration {
            current.task.cancel()
        }
    }

    func refreshStatus(force: Bool = false) async {
        if force {
            invalidateModelCaches()
            //the UI shows Checking… until the new probe fails again
            if !failedStatusChecks.isEmpty { failedStatusChecks.removeAll() }
        }

        while let current = inFlightRefresh {
            if current.generation >= cacheGeneration {
                await current.task.value
                return
            }
            current.task.cancel()
            await current.task.value
        }

        guard !Task.isCancelled else { return }
        let generation = cacheGeneration
        if !force, !usesFakeProviders,
           lastCompletedGeneration == generation,
           let last = lastRefreshCompletedAt,
           last.duration(to: ContinuousClock().now) < Self.refreshCooldown {
            return
        }

        let token = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefresh(token: token, generation: generation)
        }
        inFlightRefresh = (generation: generation, token: token, task: task)
        await task.value
    }

    private func isCurrentRefresh(token: UUID, generation: Int) -> Bool {
        inFlightRefresh?.token == token && cacheGeneration == generation && !Task.isCancelled
    }

    private func performRefresh(token: UUID, generation: Int) async {
        //one timed-out provider is reason enough to retry before the cooldown ends
        var everyStatusDefinitive = false
        defer {
            if inFlightRefresh?.token == token {
                inFlightRefresh = nil
            }
            if everyStatusDefinitive, cacheGeneration == generation, !Task.isCancelled {
                lastRefreshCompletedAt = ContinuousClock().now
                lastCompletedGeneration = generation
            }
        }
        if !usesFakeProviders && !usesInjectedProviders && !chat.isRunning {
            let claude = ClaudeCLI.locate()
            if (providers[.claude] as? ClaudeCodeProvider)?.executable != claude {
                providers[.claude] = ClaudeCodeProvider(executable: claude, workingDirectory: scratch)
                if selectedModel.service == .claude { selectCurrentProvider() }
            }
            for (service, cli) in [(AssistantService.openAI, AccountCLIProvider.CLI.codex), (.antigravity, .agy)] {
                if (providers[service] as? AccountCLIProvider)?.executable != AccountCLIProvider.locate(cli) {
                    providers[service] = AccountCLIProvider(cli, directory: scratch)
                    if selectedModel.service == service { selectCurrentProvider() }
                }
            }
        }

        let snapshot = providers
        if usesFakeProviders {
            let allDefinitive = await withTaskGroup(of: (AssistantService, AIProviderStatus?).self) { group in
                for (service, provider) in snapshot {
                    group.addTask { (service, await provider.probeStatus()) }
                }
                var allDefinitive = true
                for await (service, status) in group {
                    guard isCurrentRefresh(token: token, generation: generation) else { return false }
                    if let status {
                        setStatus(status, for: service)
                    } else {
                        allDefinitive = false
                        markStatusCheckFailed(for: service)
                    }
                }
                return allDefinitive
            }
            guard isCurrentRefresh(token: token, generation: generation) else { return }
            everyStatusDefinitive = allDefinitive
            prewarm()
            applyCatalog([AccountModel(id: "codex-test", name: "Codex Test")], for: .openAI)
            applyCatalog([AccountModel(id: "agy-test", name: "Antigravity Test")], for: .antigravity)
            return
        }

        everyStatusDefinitive = await withTaskGroup(of: Bool.self) { group in
            for (service, provider) in snapshot {
                group.addTask { [weak self] in
                    guard let self else { return false }
                    return await self.refreshProvider(service: service, provider: provider, token: token, generation: generation)
                }
            }
            var allDefinitive = true
            for await definitive in group where !definitive {
                allDefinitive = false
            }
            return allDefinitive
        }
    }

    private func refreshProvider(service: AssistantService, provider: any AIProvider, token: UUID, generation: Int) async -> Bool {
        defer {
            if inFlightRefresh?.token == token {
                setLoadingCatalog(false, for: service)
            }
        }
        if let account = provider as? AccountCLIProvider {
            if statuses[service] != nil && modelCatalogs[service] == nil {
                setLoadingCatalog(true, for: service)
            }
            if account.cli == .agy {
                let inspection = await account.inspect()
                guard isCurrentRefresh(token: token, generation: generation) else { return false }
                applyInspection(inspection, for: service)
                return inspection.status != nil
            }
            let status = await account.probeStatus()
            guard isCurrentRefresh(token: token, generation: generation) else { return false }
            guard let status else {
                markStatusCheckFailed(for: service)
                return false
            }
            setStatus(status, for: service)
            guard case .ready = status else {
                clearCatalog(for: service)
                return true
            }
            if selectedModel.service == service { prewarm() }
            if modelCatalogs[service] == nil {
                setLoadingCatalog(true, for: service)
            }
            let models = await account.availableModels()
            guard isCurrentRefresh(token: token, generation: generation) else { return false }
            applyCatalog(models, for: service)
            return true
        }

        let status = await provider.probeStatus()
        guard isCurrentRefresh(token: token, generation: generation) else { return false }
        guard let status else {
            markStatusCheckFailed(for: service)
            return false
        }
        setStatus(status, for: service)
        if case .ready = status {
            if service == .claude, unverifiedCatalogServices.contains(service) {
                unverifiedCatalogServices.remove(service)
            }
            if selectedModel.service == service { prewarm() }
        } else {
            clearCatalog(for: service)
        }
        return true
    }

    /// Applies one provider inspection. A missing status is transient: the last known status and catalog stay.
    func applyInspection(_ inspection: AccountInspection, for service: AssistantService) {
        guard let status = inspection.status else { return markStatusCheckFailed(for: service) }
        setStatus(status, for: service)
        guard case .ready = status else {
            clearCatalog(for: service)
            return
        }
        applyCatalog(inspection.models, for: service)
        if selectedModel.service == service { prewarm() }
    }

    /// Replaces a provider's discovered models. `nil` or empty is non-authoritative, so any cached catalog stays.
    func applyCatalog(_ models: [AccountModel]?, for service: AssistantService) {
        guard let models else { return }
        let previousModel = selectedModel
        let existingIDs = Set((AssistantModel.suggested + customModels).map(\.id))
        var seen = Set<String>()
        let discovered = models.compactMap { model -> AssistantModel? in
            guard !model.id.isEmpty else { return nil }
            let item = AssistantModel(service: service, alias: model.id, name: model.name)
            return seen.insert(item.id).inserted ? item : nil
        }
        guard !discovered.isEmpty else { return }
        if unverifiedCatalogServices.contains(service) { unverifiedCatalogServices.remove(service) }
        if failedStatusChecks.contains(service) { failedStatusChecks.remove(service) }
        let catalogChanged = modelCatalogs[service] != discovered
        if catalogChanged {
            modelCatalogs[service] = discovered
        }
        var updatedEnabled = enabledIDs
        var knownChanged = false
        for model in discovered where knownCatalogIDs.insert(model.id).inserted {
            knownChanged = true
            if !existingIDs.contains(model.id) { updatedEnabled.insert(model.id) }
        }
        let enabledChanged = updatedEnabled != enabledIDs
        if enabledChanged {
            enabledIDs = updatedEnabled
        }
        if catalogChanged || enabledChanged || knownChanged {
            persistModels()
        }
        if selectedModel != previousModel { selectCurrentProvider() }
    }

    private func clearCatalog(for service: AssistantService) {
        if unverifiedCatalogServices.contains(service) { unverifiedCatalogServices.remove(service) }
        guard modelCatalogs[service] != nil else { return }
        let previousModel = selectedModel
        modelCatalogs.removeValue(forKey: service)
        persistModels()
        if selectedModel != previousModel { selectCurrentProvider() }
    }

    private func setStatus(_ status: AIProviderStatus, for service: AssistantService) {
        if failedStatusChecks.contains(service) { failedStatusChecks.remove(service) }
        guard statuses[service] != status else { return }
        statuses[service] = status
    }

    private func markStatusCheckFailed(for service: AssistantService) {
        if !failedStatusChecks.contains(service) { failedStatusChecks.insert(service) }
    }

    private func setLoadingCatalog(_ loading: Bool, for service: AssistantService) {
        if loading {
            guard !loadingModelCatalogs.contains(service) else { return }
            loadingModelCatalogs.insert(service)
        } else {
            guard loadingModelCatalogs.contains(service) else { return }
            loadingModelCatalogs.remove(service)
        }
    }

    func selectModel(_ id: String) {
        guard !chat.isRunning, id != selectedModelID, visibleModels.contains(where: { $0.id == id }) else { return }
        if !enabledIDs.contains(id) { enabledIDs.insert(id) }
        selectedModelID = id
        selectCurrentProvider()
        persistModels()
    }

    func setEnabled(_ enabled: Bool, for model: AssistantModel) {
        guard !chat.isRunning else { return }
        if enabled {
            guard !enabledIDs.contains(model.id) else { return }
            enabledIDs.insert(model.id)
        } else {
            guard enabledIDs.contains(model.id), visibleModels.count > 1 else { return }
            enabledIDs.remove(model.id)
            if model.id == selectedModelID, let first = visibleModels.first { selectModel(first.id) }
        }
        persistModels()
    }

    func addModel(alias: String, service: AssistantService) -> Bool {
        let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chat.isRunning, alias.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:/-]{0,119}$"#, options: .regularExpression) != nil else { return false }
        let model = AssistantModel(service: service, alias: alias, name: alias)
        guard !allModels.contains(where: { $0.id == model.id }) else { return false }
        customModels.append(model)
        setEnabled(true, for: model)
        return true
    }

    func removeModel(_ model: AssistantModel) {
        guard !chat.isRunning, !enabledIDs.contains(model.id) || visibleModels.count > 1 else { return }
        setEnabled(false, for: model)
        customModels.removeAll { $0.id == model.id }
        persistModels()
    }

    private func persistModels() {
        let defaults = AppDefaults.store
        defaults.set(Array(enabledIDs).sorted(), forKey: "assistantEnabledModels")
        defaults.set(Array(knownCatalogIDs).sorted(), forKey: "assistantKnownCatalogIDs")
        defaults.set(selectedModelID, forKey: "assistantModel")
        defaults.set(try? JSONEncoder().encode(customModels), forKey: "assistantCustomModels")
        let catalogs = Dictionary(uniqueKeysWithValues: modelCatalogs.map { ($0.key.rawValue, $0.value) })
        defaults.set(try? JSONEncoder().encode(catalogs), forKey: "assistantCachedCatalogs")
    }

    private func selectCurrentProvider() {
        guard !chat.isRunning else { return }
        let model = selectedModel
        configuredModel = model
        chat.configure(provider: provider, model: model.alias.isEmpty ? nil : model.alias, label: model.label)
        prewarm()
    }

    private func prewarm() {
        if isPanelOpen, isReady, configuredModel == selectedModel { chat.prewarm() }
    }

    func send(_ text: String, context: PageContext?) {
        if configuredModel != selectedModel { selectCurrentProvider() }
        chat.send(text, context: context)
    }

    /// Opens the panel with `text` in the composer for the user to finish, and focuses it. Nothing is
    /// sent. A draft already typed is kept, with `text` on a new line after it.
    func compose(_ text: String) {
        var kept = draft
        while kept.last?.isWhitespace == true { kept.removeLast() }
        draft = kept.isEmpty ? text : kept + "\n" + text
        isPanelOpen = true
        composeRequest += 1
    }

    func newChat() {
        chat.clear()
        prewarm()
    }

    /// One-shot, tool-free request for an inline edit: low effort, no session left behind.
    func inlineRequest(prompt: String) -> AIRequest {
        let model = selectedModel
        return AIRequest(prompt: prompt, systemPrompt: AIPrompts.inlineSystem, model: model.alias.isEmpty ? nil : model.alias,
                         effort: "low", tools: .none, keepSession: false)
    }

    /// Terminal runs the CLI's interactive browser sign-in. Flotion handles no credentials.
    func openSignIn(_ service: AssistantService) {
        do {
            let command: AICommand?
            if let executable = (providers[service] as? ClaudeCodeProvider)?.executable {
                command = AICommand(executable: executable, arguments: ["auth", "login"], directory: scratch,
                                    environment: AICommand.loginEnvironment(executable: executable))
            } else {
                command = try (providers[service] as? AccountCLIProvider)?.signInCommand()
            }
            guard let command else { return }
            let script = scratch.appendingPathComponent("Sign in to \(service.label).command")
            func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            let environment = command.environment.sorted(by: { $0.key < $1.key }).map { quote("\($0.key)=\($0.value)") }
            let invocation = (["/usr/bin/env", "-i"] + environment + [quote(command.executable.path)] + command.arguments.map(quote))
                .joined(separator: " ")
            let body = """
                #!/bin/zsh
                cd -- \(quote(command.directory.path)) || exit 1
                \(invocation)
                echo
                echo "Return to Flotion and click Check again after signing in."
                """
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
            invalidateModelCaches()
        } catch {
            NSSound.beep()
        }
    }

    /// The command that connects an external MCP client (Claude Code) to this workspace.
    var externalConnectCommand: String {
        "claude mcp add flotion -- \"\(serverURL.path)\""
    }

    /// Simulates an MCP edit in the self-test. A tool-free inline edit returns a preview.
    private static func fakeProvider(workspace: Workspace, sessionID: String?) -> FakeProvider {
        FakeProvider { request in
            guard case .flotion(_, _, let actor) = request.tools else {
                return [.started(sessionID: "", model: "fake"), .text("A shorter "), .text("**sentence**."),
                        .finished(AIResult(text: "A shorter **sentence**."))]
            }
            var events: [AIEvent] = [.started(sessionID: sessionID ?? "", model: "fake")]
            if let range = request.prompt.range(of: "page_id: ") {
                let pageID = String(request.prompt[range.upperBound...].prefix { $0 != ")" })
                events.append(.toolStarted(id: "t1", name: "append_blocks"))
                _ = try? workspace.insertBlocks(pageID: pageID, MarkdownCodec.parse("Summary added by the assistant."),
                                                context: ChangeContext(actor: actor))
                events.append(.toolFinished(id: "t1", isError: false))
            }
            events += [.text("Added a summary "), .text("to the end of the page."),
                       .finished(AIResult(text: "Added a summary to the end of the page.", sessionID: sessionID))]
            return events
        }
    }
}
