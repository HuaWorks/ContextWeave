import SwiftUI
import ContextWeaveCore

struct AgentQuotaBlock: View {
    let agent: String
    var showsUsage = true
    @EnvironmentObject private var model: HandoffModel
    @State private var account: LocalAccountSummary?
    @State private var results: [String: QuotaPresentation] = [:]
    @State private var loading: Set<String> = []
    @State private var usage: [AgentUsageRecord] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let account {
                HStack {
                    Text(Self.statusLine(account))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(AppLanguage.text("settings.accounts.query")) { queryLocal(account) }
                        .disabled(!account.canQuery || loading.contains(account.id))
                    if loading.contains(account.id) { ProgressView().controlSize(.small) }
                }
                QuotaReadout(presentation: results[account.id])
            }
            if showsUsage, let record = usage.first(where: { $0.agent == agent }) {
                Text(Self.usageLine(record))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            reloadLocal()
            if showsUsage { usage = await model.capturedUsage() }
        }
    }

    private func reloadLocal() {
        let paths = ClaudePaths()
        let claude = try? Data(contentsOf: paths.configuration)
        let claudeSettings = try? Data(contentsOf: paths.directory.appendingPathComponent("settings.json"))
        let codex = try? Data(contentsOf: AppPaths.codexHome.appendingPathComponent("auth.json"))
        switch agent {
        case "claude":
            account = LocalAccountCatalog.claude(config: claude, settings: claudeSettings, environment: ProcessInfo.processInfo.environment)
        case "codex":
            account = LocalAccountCatalog.codex(auth: codex)
        case "gemini":
            account = LocalAccountCatalog.gemini()
        case "grokbuild":
            let auth = try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok/auth.json"))
            account = LocalAccountCatalog.grok(auth: auth)
        case "antigravity":
            let installed = AgentAppCatalog.snapshot().first { $0.agent == "antigravity" }
            let executable = installed?.path.flatMap { $0.hasSuffix(".app") ? nil : $0 }
            let config = try? Data(contentsOf: AppPaths.antigravityConfigHome.appendingPathComponent("config.json"))
            account = LocalAccountCatalog.antigravity(executable: executable, config: config)
        default:
            account = nil
        }
    }

    private func queryLocal(_ account: LocalAccountSummary) {
        let id = account.id
        loading.insert(id)
        results[id] = nil
        Task {
            defer { loading.remove(id) }
            do {
                let quota: AccountQuota
                switch agent {
                case "claude": quota = try await AccountQuotaService.claude()
                case "gemini": quota = try await OfficialQuota.gemini()
                case "grokbuild":
                    quota = try await OfficialQuota.grok(home: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok"))
                case "antigravity":
                    guard let executable = AgentAppCatalog.snapshot().first(where: { $0.agent == "antigravity" })?.path, !executable.hasSuffix(".app") else {
                        throw AccountQuotaError.missingCredential
                    }
                    let config = try? Data(contentsOf: AppPaths.antigravityConfigHome.appendingPathComponent("config.json"))
                    quota = try await OfficialQuota.antigravity(executable: executable, config: config)
                default:
                    quota = try await AccountQuotaService.codex(home: AppPaths.codexHome)
                }
                results[id] = QuotaPresentation(quota: quota, checkedAt: Date())
            } catch {
                results[id] = QuotaPresentation(error: AccountQuotaCopy.message(error))
            }
        }
    }

    private static func statusLine(_ account: LocalAccountSummary) -> String {
        if account.usesAPIKey {
            let label = AppLanguage.text("settings.accounts.apiKey")
            return account.subtitle.isEmpty ? label : "\(label) · \(account.subtitle)"
        }
        if !account.signedIn { return AppLanguage.text("settings.accounts.signedOut") }
        if !account.canQuery { return AppLanguage.text("settings.accounts.expired") }
        return account.subtitle.isEmpty ? AppLanguage.text("settings.accounts.signedIn") : account.subtitle
    }

    private static func usageLine(_ record: AgentUsageRecord) -> String {
        String(format: AppLanguage.text("usage.row"), record.sessions, record.messages, record.characters)
    }
}

struct AgentProviderEditor: View {
    let agent: String
    @EnvironmentObject private var store: SettingsStore
    @State private var feedback: String?
    @State private var failed = false

    private var providers: [ModelProvider] { store.settings.modelProviders.filter { $0.kind == .custom } }
    private var selection: String? {
        guard let id = store.settings.agentProviderSelections[agent], !id.isEmpty else { return nil }
        return providers.contains { $0.id == id } ? id : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            officialCard
            ForEach(providers) { provider in
                providerCard(provider)
            }
            if providers.isEmpty {
                Text(AppLanguage.text("settings.provider.empty"))
                    .font(.caption)
                    .foregroundStyle(Weave.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(AppLanguage.text(AgentLiveConfig.supports(agent) ? "settings.provider.live" : "settings.provider.stored"))
                .font(.caption)
                .foregroundStyle(Weave.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let feedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(failed ? Color.red : Weave.muted)
                    .textSelection(.enabled)
            }
        }
        .onAppear {
            feedback = nil
            failed = false
        }
    }

    private var officialCard: some View {
        let active = selection == nil
        return card(active: active) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(officialTitle)
                            .font(.body.weight(.semibold))
                        Text(AppLanguage.text("settings.provider.officialBadge"))
                            .font(.caption2)
                            .foregroundStyle(Weave.muted)
                    }
                    Text(officialSubtitle)
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if active { inUseBadge }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { select(nil) }
    }

    private func providerCard(_ provider: ModelProvider) -> some View {
        let active = selection == provider.id
        return card(active: active) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(provider.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(formatTitle(provider.format))
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Weave.line))
                            .foregroundStyle(Weave.muted)
                    }
                    Text(provider.baseURL)
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if active { inUseBadge }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { select(provider) }
    }

    private func card<Content: View>(active: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(active ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(active ? Color.accentColor.opacity(0.45) : Weave.line))
    }

    private var inUseBadge: some View {
        HStack(spacing: 4) {
            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
            Text(AppLanguage.text("settings.provider.inUse"))
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(Color.accentColor)
    }

    private var officialTitle: String {
        switch agent {
        case "claude": return "Claude Official"
        case "codex": return "Codex"
        case "gemini": return "Gemini"
        case "grokbuild": return "Grok"
        default: return HandoffModel.agentName(agent)
        }
    }

    private var officialSubtitle: String {
        switch agent {
        case "claude": return "https://www.anthropic.com/claude-code"
        case "codex": return "https://chatgpt.com"
        case "gemini": return "https://aistudio.google.com"
        case "grokbuild": return "https://grok.com"
        case "antigravity": return "https://antigravity.google"
        default: return AppLanguage.text("settings.provider.builtin")
        }
    }

    private func formatTitle(_ format: ModelProviderFormat) -> String {
        switch format {
        case .anthropic: AppLanguage.text("settings.models.format.anthropic")
        case .openAIChat: AppLanguage.text("settings.models.format.openaiChat")
        case .openAIResponses: AppLanguage.text("settings.models.format.openaiResponses")
        case .geminiNative: AppLanguage.text("settings.models.format.geminiNative")
        }
    }

    /// Our writers talk each agent's native protocol; without a local router
    /// only matching endpoint formats can serve each agent.
    private func formatMismatch(_ format: ModelProviderFormat) -> String? {
        switch agent {
        case "claude":
            return format == .anthropic ? nil : AppLanguage.text("settings.provider.formatAnthropicRequired")
        case "codex":
            return format == .openAIChat || format == .openAIResponses ? nil : AppLanguage.text("settings.provider.formatOpenAIRequired")
        case "gemini":
            return format == .geminiNative ? nil : AppLanguage.text("settings.provider.formatGeminiRequired")
        case "antigravity":
            return format == .anthropic ? AppLanguage.text("settings.provider.formatOpenAIOrGeminiRequired") : nil
        default:
            return nil
        }
    }

    private func previousModel() -> String? {
        guard let id = selection, let provider = providers.first(where: { $0.id == id }) else { return nil }
        return provider.defaultModel
    }

    private func select(_ provider: ModelProvider?) {
        do {
            let previousModel = self.previousModel()
            if let provider {
                guard let key = try ModelProviderKeychain.load(id: provider.id), !key.isEmpty else {
                    feedback = AppLanguage.text("settings.provider.noKey")
                    failed = true
                    return
                }
                if AgentLiveConfig.supports(agent), let mismatch = formatMismatch(provider.format) {
                    feedback = mismatch
                    failed = true
                    return
                }
                if AgentLiveConfig.supports(agent) {
                    try AgentLiveConfigFile.apply(
                        agent: agent,
                        profile: AgentProviderProfile(kind: .custom, baseURL: provider.baseURL),
                        apiKey: key,
                        model: provider.defaultModel,
                        previousModel: previousModel,
                        format: provider.format
                    )
                }
                store.update { $0.agentProviderSelections[agent] = provider.id }
            } else {
                if AgentLiveConfig.supports(agent) {
                    try AgentLiveConfigFile.apply(
                        agent: agent,
                        profile: AgentProviderProfile(kind: .builtin, baseURL: ""),
                        apiKey: nil,
                        model: nil,
                        previousModel: previousModel
                    )
                }
                store.update { $0.agentProviderSelections.removeValue(forKey: agent) }
            }
            feedback = AppLanguage.text(AgentLiveConfig.supports(agent) ? "settings.provider.savedLive" : "settings.provider.saved")
            failed = false
        } catch {
            feedback = AccountQuotaCopy.message(error)
            failed = true
        }
    }
}

enum AgentLiveConfigFile {
    static func apply(
        agent: String,
        profile: AgentProviderProfile,
        apiKey: String?,
        model: String? = nil,
        previousModel: String? = nil,
        format: ModelProviderFormat? = nil
    ) throws {
        switch agent {
        case "claude":
            let url = ClaudePaths().directory.appendingPathComponent("settings.json")
            let old = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            let updated = try ClaudeProviderSettings.applying(
                old,
                kind: profile.kind,
                baseURL: profile.resolvedBaseURL(agent: agent),
                apiKey: apiKey ?? "",
                model: model,
                previousModel: previousModel
            )
            try write(updated, to: url, replacing: old)
        case "codex":
            try rewrite(AppPaths.codexHome.appendingPathComponent("config.toml")) { text in
                try AgentLiveConfig.codex(
                    text,
                    kind: profile.kind,
                    baseURL: profile.resolvedBaseURL(agent: agent),
                    apiKey: apiKey ?? "",
                    model: model,
                    previousModel: previousModel,
                    format: format
                )
            }
        case "gemini":
            let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
            let settingsURL = home.appendingPathComponent("settings.json")
            let old = FileManager.default.fileExists(atPath: settingsURL.path) ? try Data(contentsOf: settingsURL) : nil
            let updated = try AgentLiveConfig.geminiSettings(old, kind: profile.kind)
            try rewrite(home.appendingPathComponent(".env")) { text in
                try AgentLiveConfig.geminiEnv(text, kind: profile.kind, baseURL: profile.resolvedBaseURL(agent: agent), apiKey: apiKey ?? "")
            }
            try write(updated, to: settingsURL, replacing: old)
        case "antigravity":
            let url = AppPaths.antigravityConfigHome.appendingPathComponent("config.json")
            let old = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            let updated = try AgentLiveConfig.antigravity(
                old,
                kind: profile.kind,
                baseURL: profile.resolvedBaseURL(agent: agent),
                apiKey: apiKey ?? "",
                format: format
            )
            try write(updated, to: url, replacing: old)
        default:
            break
        }
    }

    private static func rewrite(_ url: URL, transform: (String) throws -> String) throws {
        let old = FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : ""
        let updated = try transform(old)
        try write(Data(updated.utf8), to: url, replacing: old.isEmpty ? nil : Data(old.utf8))
    }

    private static func write(_ data: Data, to url: URL, replacing old: Data?) throws {
        guard old != data else { return }
        if let old {
            try AgentLiveConfig.writePrivate(old, to: url.appendingPathExtension("contextweave-bak"))
        }
        try AgentLiveConfig.writePrivate(data, to: url)
    }
}

enum AccountQuotaCopy {
    static func message(_ error: Error) -> String {
        guard let error = error as? AccountQuotaError else { return error.localizedDescription }
        switch error {
        case .missingCredential: return AppLanguage.text("settings.accounts.error.credential")
        case .loginExpired: return AppLanguage.text("settings.accounts.error.expired")
        case .missingAPIKey: return AppLanguage.text("settings.accounts.error.key")
        case .invalidResponse: return AppLanguage.text("settings.accounts.error.response")
        case .httpStatus(let code): return String(format: AppLanguage.text("settings.accounts.error.http"), code)
        }
    }
}

private struct QuotaReadout: View {
    let presentation: QuotaPresentation?

    var body: some View {
        if let presentation {
            if let quota = presentation.quota {
                if let plan = quota.plan, !plan.isEmpty {
                    Text(plan).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                ForEach(quota.lines) { line in
                    lineView(line)
                }
                if let checkedAt = presentation.checkedAt {
                    Text(String(format: AppLanguage.text("settings.accounts.updated"), checkedAt.formatted(date: .abbreviated, time: .shortened)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = presentation.error {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        }
    }

    private func lineView(_ line: QuotaLine) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(lineTitle(line)).font(.caption)
                Spacer()
                Text(lineValue(line))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(lineColor(line))
            }
            if let remaining = line.remainingPercent {
                ProgressView(value: remaining, total: 100)
                    .tint(lineColor(line))
            }
            if let resetsAt = line.resetsAt {
                Text(String(format: AppLanguage.text("settings.accounts.resets"), resetsAt.formatted(date: .abbreviated, time: .shortened)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func lineTitle(_ line: QuotaLine) -> String {
        switch line.kind {
        case .fiveHour: return AppLanguage.text("settings.accounts.window.fiveHour")
        case .weekly: return AppLanguage.text("settings.accounts.window.weekly")
        case .scopedWeekly:
            let name = line.scopeName ?? ""
            return String(format: AppLanguage.text("settings.accounts.window.scoped"), name)
        case .credits: return AppLanguage.text("settings.accounts.window.credits")
        case .balance: return AppLanguage.text("settings.accounts.window.balance")
        }
    }

    private func lineValue(_ line: QuotaLine) -> String {
        if line.unlimited { return AppLanguage.text("settings.accounts.unlimited") }
        if let remaining = line.remainingPercent {
            return String(format: AppLanguage.text("settings.accounts.remainingPercent"), formatPercent(remaining))
        }
        let amount = line.amount ?? "—"
        if let unit = line.unit, !unit.isEmpty { return "\(amount) \(unit)" }
        return amount
    }

    private func lineColor(_ line: QuotaLine) -> Color {
        guard let remaining = line.remainingPercent else { return .primary }
        if remaining <= 0 { return .red }
        if remaining < 10 { return .orange }
        return .primary
    }

    private func formatPercent(_ value: Double) -> String {
        value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }
}

private struct QuotaPresentation {
    var quota: AccountQuota?
    var checkedAt: Date?
    var error: String?

    init(quota: AccountQuota? = nil, checkedAt: Date? = nil, error: String? = nil) {
        self.quota = quota
        self.checkedAt = checkedAt
        self.error = error
    }
}
