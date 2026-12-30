import Foundation
import Combine
import ContextWeaveCore

struct SessionFocus: Equatable {
    let id: SessionID
    let token: UUID
}

@MainActor
final class HandoffModel: ObservableObject {
    @Published var sessions: [SessionSummary] = []
    @Published var archivedSessions: [SessionSummary] = []
    @Published var projects: [String] = []
    @Published var workspaces: [WorkspaceBinding] = []
    @Published var report = CaptureReport()
    @Published var stats: StoreStats?
    /// True only while a scan the user started is still running. Background scans stay quiet.
    @Published private(set) var isManualScanning = false
    @Published var error: String?
    @Published private(set) var revision = 0
    /// Set when the user opens an ended-session notification. The token changes on every click.
    @Published private(set) var sessionFocus: SessionFocus?

    private let settingsStore: SettingsStore
    private var configuration: CaptureConfiguration
    private var service: HandoffService?
    private var watcher: SourceWatcher?
    @Published private(set) var exchanges: [SessionID: [AnswerExchange]] = [:]
    @Published private(set) var answerErrors: [SessionID: String] = [:]
    @Published private var answering: [SessionID: Task<Void, Never>] = [:]
    private var liveCheck: Task<Void, Never>?
    private var cadence: Task<Void, Never>?
    private var active = false
    private var draining = false
    private var queuedSources: Set<String> = []
    private var busySources: Set<String> = []
    private var appliedWatchAutomatically = true
    private var appliedScanIntervalSeconds = AppSettings.defaultScanIntervalSeconds
    private var appliedDisabledAgents: Set<String> = []
    private var subscription: AnyCancellable?
    private var observedRuns: [SessionID: SessionRunState] = [:]
    private var serviceGeneration = 0

    init(settings: SettingsStore) {
        settingsStore = settings
        RunNotifier.shared.setEnabled(settings.settings.notificationsEnabled)
        configuration = settings.settings.captureConfiguration()
        appliedWatchAutomatically = settings.settings.watchAutomatically
        appliedScanIntervalSeconds = settings.settings.scanIntervalSeconds
        appliedDisabledAgents = settings.settings.disabledAgents
        configureService(configuration)
        RunNotifier.shared.onOpen = { [weak self] agent, externalID in
            Task { @MainActor in self?.focus(agent: agent, externalID: externalID) }
        }
        subscription = settings.$settings
            .dropFirst()
            .sink { [weak self] value in
                Task { @MainActor in self?.apply(value) }
            }
    }

    func focus(agent: String, externalID: String) {
        guard let id = try? SessionID(agent: agent, externalID: externalID) else { return }
        sessionFocus = SessionFocus(id: id, token: UUID())
    }

    @Published private(set) var missingSources: Set<SessionID> = []

    func setArchive(_ id: SessionID, archived: Bool) async {
        guard let service else { return }
        do {
            try await service.setArchive(id, archived: archived)
            while publishingScan { await Task.yield() }
            await publishScanProgress(service)
        } catch { self.error = error.localizedDescription }
    }

    func tokenUsage() async throws -> [TokenRecord] { try await service?.tokenUsage() ?? [] }

    func capturedUsage() async -> [AgentUsageRecord] {
        guard let service else { return [] }
        return (try? await service.usageByAgent()) ?? []
    }

    func capturedUsageTrends(agent: String) async -> AgentUsageTrends? {
        guard let service else { return nil }
        return try? await service.usageTrends(agent: agent)
    }

    /// Starts capture once and refreshes; safe to call again when a window reappears.
    func start() {
        if !active {
            active = true
            restartCapture()
        }
        Task { await refresh() }
    }

    /// Applies path/cadence changes made in Settings.
    func apply(_ newSettings: AppSettings) {
        RunNotifier.shared.setEnabled(newSettings.notificationsEnabled)
        let newConfiguration = newSettings.captureConfiguration()
        let cadenceChanged = appliedWatchAutomatically != newSettings.watchAutomatically
            || appliedScanIntervalSeconds != newSettings.scanIntervalSeconds
        let agentsChanged = appliedDisabledAgents != newSettings.disabledAgents
        appliedWatchAutomatically = newSettings.watchAutomatically
        appliedScanIntervalSeconds = newSettings.scanIntervalSeconds
        appliedDisabledAgents = newSettings.disabledAgents
        guard newConfiguration != configuration else {
            // Appearance-only changes must not tear down the file watcher or scan timer.
            if active && (cadenceChanged || agentsChanged) {
                restartCapture()
                if agentsChanged { Task { await refresh() } }
            }
            return
        }
        answering.values.forEach { $0.cancel() }
        answering.removeAll()
        exchanges.removeAll()
        answerErrors.removeAll()
        configuration = newConfiguration
        service = nil
        configureService(newConfiguration)
        sessions = []
        archivedSessions = []
        projects = []
        workspaces = []
        report = CaptureReport()
        stats = nil
        revision += 1
        if active {
            restartCapture()
        }
    }

    private func configureService(_ configuration: CaptureConfiguration) {
        serviceGeneration += 1
        let generation = serviceGeneration
        Task { [weak self] in
            do {
                let opened = try await Task.detached(priority: .utility) {
                    try HandoffService(configuration: configuration)
                }.value
                guard let self, self.serviceGeneration == generation else { return }
                self.service = opened
                self.error = nil
                if self.active { await self.refresh() }
            } catch {
                guard let self, self.serviceGeneration == generation else { return }
                self.service = nil
                self.error = error.localizedDescription
            }
        }
    }

    func refresh(manual: Bool = false, sources requested: Set<String>? = nil) async {
        if manual { isManualScanning = true }
        queuedSources.formUnion(requested ?? captureSources)
        guard service != nil else {
            if manual, !draining, busySources.isEmpty { isManualScanning = false }
            return
        }
        guard !draining else { return }
        draining = true
        defer {
            draining = false
            if busySources.isEmpty { isManualScanning = false }
        }
        while true {
            let ready = queuedSources.subtracting(busySources)
            if ready.isEmpty { break }
            queuedSources.subtract(ready)
            busySources.formUnion(ready)
            guard let service else { busySources.subtract(ready); break }
            let scanned = await service.scan(only: ready) { [weak self] in
                await self?.publishScanProgress(service)
            }
            busySources.subtract(ready)
            guard self.service === service else {
                queuedSources.formUnion(ready)
                continue
            }
            report = scanned
            await publishScanProgress(service)
        }
    }

    private var publishingScan = false

    private func publishScanProgress(_ source: HandoffService) async {
        guard service === source, !publishingScan else { return }
        publishingScan = true
        defer { publishingScan = false }
        do {
            let loaded = try await source.displaySessions()
            let loadedArchived = try await source.displayArchivedSessions()
            let loadedProjects = try await source.projects()
            let loadedWorkspaces = try await source.workspaceBindings()
            let missing = try await source.missingSources()
            let loadedStats = try await source.stats()
            guard service === source else { return }
            projects = loadedProjects
            workspaces = loadedWorkspaces
            missingSources = missing
            stats = loadedStats
            noteFinishedRuns(from: loaded)
            sessions = loaded
            archivedSessions = loadedArchived
            error = nil
            revision += 1
        } catch {
            guard service === source else { return }
            self.error = error.localizedDescription
        }
    }

    private func noteFinishedRuns(from loaded: [SessionSummary]) {
        var ended: [SessionSummary] = []
        var waiting: [SessionSummary] = []
        for session in loaded {
            guard let state = session.runState else { continue }
            let previous = observedRuns[session.id]
            if previous == .running || previous == .awaitingApproval, state == .finished || state == .aborted {
                ended.append(session)
            }
            // An approval that is still open on the first look is current work, not old history.
            if previous != .awaitingApproval, state == .awaitingApproval {
                waiting.append(session)
            }
        }
        observedRuns = Dictionary(uniqueKeysWithValues: loaded.compactMap { session in
            session.runState.map { (session.id, $0) }
        })
        for session in waiting {
            let agent = Self.agentName(session.id.agent)
            RunNotifier.shared.deliver(
                title: String(format: AppLanguage.text("handoff.run.approvalTitle"), agent),
                subtitle: projectName(session),
                body: Self.noticeSubject(session),
                session: session.id
            )
        }
        for session in ended {
            let agent = Self.agentName(session.id.agent)
            RunNotifier.shared.deliver(
                title: String(format: AppLanguage.text("handoff.run.endedTitle"), agent),
                subtitle: projectName(session),
                body: Self.noticeSubject(session),
                session: session.id
            )
        }
    }

    private func projectName(_ session: SessionSummary) -> String? {
        let path = workspaces.first { $0.projectID == session.stableProjectID }?.path ?? session.projectID
        guard let path, !path.isEmpty else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? nil : name
    }

    private static func noticeSubject(_ session: SessionSummary) -> String {
        let collapsed = session.title.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = collapsed.isEmpty ? session.id.externalID : collapsed
        guard subject.count > 80 else { return subject }
        return String(subject.prefix(79)) + "…"
    }

    static func agentName(_ agent: String) -> String {
        AgentAppCatalog.name(agent)
    }

    func load(_ id: SessionID, before: Int? = nil, limit: Int = 30) async -> DisplaySessionPage? {
        do { return try await service?.displaySessionPage(id, before: before, limit: limit) } catch { self.error = error.localizedDescription; return nil }
    }

    func context(project: String, target: String) async -> String? {
        do { return try await service?.context(project: project, targetAgent: target) } catch { self.error = error.localizedDescription; return nil }
    }

    /// Clipboard text naming the open conversation so another agent can read it through MCP.
    func handoff(project: String, session: SessionID, direct: Bool) async throws -> (String, String) {
        guard let service else { throw CaptureError.invalid("Storage unavailable") }
        let chinese = AppLanguage.locale(for: settingsStore.settings.language).identifier.hasPrefix("zh")
        let prompt = try await MCPHandler.continuationPrompt(service: service, project: project, id: session,
                                                             direct: direct, chinese: chinese)
        let path = try await service.resolveProjectReference(project)
        guard self.service === service else { throw CancellationError() }
        return (path, direct ? prompt : HandoffLaunch.mask(prompt))
    }

    func isAnswering(_ id: SessionID) -> Bool { answering[id] != nil }

    func cancelAnswer(_ id: SessionID) { answering[id]?.cancel() }

    func sendQuestion(question: String, agent: String, project: String, session id: SessionID,
                      providerID: String?, model: String?) -> Bool {
        guard let service, answering[id] == nil else { return false }
        let pending = AnswerExchange(question: question, agent: agent)
        exchanges[id, default: []].append(pending)
        let chinese = AppLanguage.locale(for: settingsStore.settings.language).identifier.hasPrefix("zh")
        answering[id] = Task {
            defer { if self.service === service { answering[id] = nil } }
            var exchange = pending
            var failure = "ask.contextFailed"
            do {
                let context = try await service.context(
                    project: project, targetAgent: agent, budget: 8_000, task: question, sessionID: id
                )
                try Task.checkCancellation()
                failure = "settings.models.endpointKeyRequired"
                let route = try await providerRoute(providerID: providerID, model: model, agent: agent)
                failure = "ask.failed"
                let prompt = AnswerPrompt.build(context: context, question: question, chinese: chinese)
                exchange.answer = try await AnswerRunner.run(agent: agent, prompt: prompt, provider: route).text
            } catch is KeychainError {
                exchange.failure = AppLanguage.text("settings.models.keyLocked")
            } catch {
                exchange.failure = AppLanguage.text(failure)
            }
            guard self.service === service else { return }
            if Task.isCancelled {
                exchanges[id]?.removeAll { $0.id == pending.id }
                return
            }
            exchange.finishedAt = Date()
            if let index = exchanges[id]?.firstIndex(where: { $0.id == pending.id }) {
                exchanges[id]?[index] = exchange
            }
            do { try await service.saveAnswer(exchange, for: id) }
            catch {
                if self.service === service { answerErrors[id] = AppLanguage.text("ask.saveFailed") }
            }
        }
        return true
    }

    /// Builds the per-invocation provider override for a direct answer. No
    /// agent config is read or written; the profile only feeds this one run.
    private func providerRoute(providerID: String?, model: String?, agent: String) async throws -> AnswerProviderRoute? {
        guard let providerID, !providerID.isEmpty else { return nil }
        guard settingsStore.settings.enabledProviderIDs(for: agent).contains(providerID),
              let provider = settingsStore.settings.modelProviders.first(where: {
            $0.id == providerID && $0.kind == .custom
        }) else {
            throw AnswerEngineError.failed("The selected model provider is no longer available")
        }
        guard let format = provider.endpoints.map(\.format).first(where: { AnswerAgent.supports(format: $0, for: agent) }),
              let endpoint = provider.endpoint(for: format) else {
            throw AnswerEngineError.failed("This model provider is not compatible with \(agent)")
        }
        let stored = try await Task.detached(priority: .userInitiated) {
            try ModelProviderKeychain.load(provider: provider, endpoint: endpoint)
        }.value
        try Task.checkCancellation()
        guard settingsStore.settings.enabledProviderIDs(for: agent).contains(providerID),
              settingsStore.settings.modelProviders.contains(provider),
              let key = stored, !key.isEmpty else {
            throw AnswerEngineError.failed("This model provider has no saved API key")
        }
        let resolved = provider.resolvedModel(for: AgentModelSelection(providerID: provider.id, format: format, model: model))
        guard let resolved, !resolved.isEmpty else {
            throw AnswerEngineError.failed("Pick a model for this provider first")
        }
        return AnswerProviderRoute(
            name: provider.name,
            format: format,
            baseURL: endpoint.baseURL,
            apiKey: key,
            model: resolved
        )
    }

    func loadAnswers(for id: SessionID) async {
        guard let service else { return }
        do {
            var saved = try await service.answers(for: id)
            guard self.service === service, !Task.isCancelled else { return }
            for index in saved.indices where saved[index].failure != nil {
                saved[index].failure = AppLanguage.text("ask.failed")
            }
            exchanges[id] = AnswerExchange.merging(saved: saved, local: exchanges[id] ?? [])
            if answerErrors[id] == AppLanguage.text("ask.loadFailed") { answerErrors[id] = nil }
        } catch {
            if self.service === service, !Task.isCancelled { answerErrors[id] = AppLanguage.text("ask.loadFailed") }
        }
    }

    private var enabledAgents: Set<String> {
        Set(HandoffService.supportedAgents.filter { settingsStore.settings.agentEnabled($0) })
    }

    private var captureSources: Set<String> {
        var sources: Set<String> = ["codex", "dsh"]
        if configuration.cursorUserRoot != nil { sources.insert("cursor") }
        if configuration.claudeRoot != nil { sources.insert("claude") }
        if configuration.antigravityRoot != nil { sources.insert("antigravity") }
        sources.formUnion(configuration.additionalRoots.keys)
        return sources.intersection(enabledAgents)
    }

    /// Session logs, plus the agent files that hold the live conversation name and project path.
    private var watchPaths: [String] {
        let codexHome = configuration.codexRoot.deletingLastPathComponent()
        let dshHome = configuration.dshRoot.deletingLastPathComponent()
        var paths: [String] = []
        if enabledAgents.contains("codex") {
            paths.append(configuration.codexRoot.path)
            paths.append(codexHome.appendingPathComponent("session_index.jsonl").path)
            if let files = try? FileManager.default.contentsOfDirectory(at: codexHome, includingPropertiesForKeys: nil) {
                for file in files where file.lastPathComponent.range(of: #"^state_\d+\.sqlite(-wal)?$"#, options: .regularExpression) != nil {
                    paths.append(file.path)
                }
            }
        }
        if enabledAgents.contains("dsh") {
            paths.append(configuration.dshRoot.path)
            paths.append(dshHome.appendingPathComponent("storages").path)
        }
        if enabledAgents.contains("claude"), let claude = configuration.claudeRoot { paths.append(claude.path) }
        if enabledAgents.contains("cursor"), let cursor = configuration.cursorUserRoot {
            paths.append(cursor.appendingPathComponent("globalStorage").path)
        }
        if enabledAgents.contains("antigravity"), let antigravity = configuration.antigravityRoot {
            paths.append(antigravity.appendingPathComponent("brain").path)
            paths.append(antigravity.appendingPathComponent("conversation_summaries.db").path)
            paths.append(antigravity.appendingPathComponent("conversation_summaries.db-wal").path)
            paths.append(antigravity.deletingLastPathComponent().appendingPathComponent("config/projects").path)
        }
        for (agent,url) in configuration.additionalRoots where enabledAgents.contains(agent) {
            paths.append(agent == "grokbuild" ? url.path : url.deletingLastPathComponent().path)
        }
        return paths.filter { FileManager.default.fileExists(atPath: $0) }
    }

    private func sources(for changed: [String]) -> Set<String> {
        let codexHome = configuration.codexRoot.deletingLastPathComponent().standardizedFileURL.path
        let dshHome = configuration.dshRoot.deletingLastPathComponent().standardizedFileURL.path
        let claudeRoot = configuration.claudeRoot?.standardizedFileURL.path
        let cursorHome = configuration.cursorUserRoot?.standardizedFileURL.path
        let antigravityHome = configuration.antigravityRoot?.standardizedFileURL.path
        let antigravityProjects = configuration.antigravityRoot?.deletingLastPathComponent().appendingPathComponent("config/projects").standardizedFileURL.path
        var matched: Set<String> = []
        for raw in changed {
            let path = URL(fileURLWithPath: raw).standardizedFileURL.path
            if path.hasPrefix(codexHome) { matched.insert("codex") }
            if path.hasPrefix(dshHome) { matched.insert("dsh") }
            if let claudeRoot, path == claudeRoot || path.hasPrefix(claudeRoot + "/") { matched.insert("claude") }
            if let cursorHome, path.hasPrefix(cursorHome) { matched.insert("cursor") }
            if let antigravityHome, path.hasPrefix(antigravityHome) { matched.insert("antigravity") }
            if let antigravityProjects, path.hasPrefix(antigravityProjects) { matched.insert("antigravity") }
        }
        for (agent,url) in configuration.additionalRoots {
            let root = agent == "grokbuild" ? url.path : url.deletingLastPathComponent().path
            if changed.contains(where: { $0.hasPrefix(root) }) { matched.insert(agent) }
        }
        let allowed = enabledAgents
        let chosen = matched.isEmpty ? captureSources : matched.intersection(allowed)
        return chosen
    }

    private func restartCapture() {
        watcher?.stop()
        watcher = nil
        liveCheck?.cancel()
        liveCheck = nil
        cadence?.cancel()
        cadence = nil
        guard active, settingsStore.settings.watchAutomatically else { return }
        let paths = watchPaths
        let watcher = SourceWatcher(paths: paths) { [weak self] changed in
            Task { @MainActor in
                guard let self else { return }
                await self.refresh(sources: self.sources(for: changed))
            }
        }
        self.watcher = watcher
        let interval = max(15, settingsStore.settings.scanIntervalSeconds)
        cadence = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
        // Approval changes may not produce a filesystem event.
        liveCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard !self.draining else { continue }
                let live = self.sessions.filter { !self.missingSources.contains($0.id) && ($0.runState == .running || $0.runState == .awaitingApproval) }
                let sources = Set(live.map { $0.id.agent }).intersection(self.enabledAgents)
                if !sources.isEmpty { await self.refresh(sources: sources) }
            }
        }
    }
}
