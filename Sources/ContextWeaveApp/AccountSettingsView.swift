import SwiftUI
import ContextWeaveCore

struct AgentQuotaBlock: View {
    let agent: String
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
            if let record = usage.first(where: { $0.agent == agent }) {
                Text(Self.usageLine(record))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            reloadLocal()
            usage = await model.capturedUsage()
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
    @State private var kind: AgentProviderKind = .builtin
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var liveCredential: LiveBalanceCredential?
    @State private var feedback: String?
    @State private var failed = false
    @State private var editing: AgentProviderKind?
    @State private var balanceText: String?
    @State private var loading = false

    private let cards: [AgentProviderKind] = [.builtin, .deepseek, .openrouter, .custom]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(cards, id: \.self) { card in
                providerCard(card)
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
            load()
            refreshBalance()
        }
    }

    private func providerCard(_ card: AgentProviderKind) -> some View {
        let active = card == shownKind
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(cardTitle(card))
                            .font(.body.weight(.semibold))
                        if card == .builtin {
                            Text(AppLanguage.text("settings.provider.officialBadge"))
                                .font(.caption2)
                                .foregroundStyle(Weave.muted)
                        }
                    }
                    Text(cardSubtitle(card))
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if active, loading {
                    ProgressView().controlSize(.small)
                } else if active, let balanceText {
                    Text(String(format: AppLanguage.text("settings.provider.balance"), balanceText))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.green)
                }
                if active {
                    HStack(spacing: 4) {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                        Text(AppLanguage.text("settings.provider.inUse"))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(Color.accentColor)
                }
                if card != .builtin {
                    Button {
                        apiKey = ""
                        editing = editing == card ? nil : card
                        if editing == card, card != .custom {
                            baseURL = AgentProviderProfile(kind: card).resolvedBaseURL(agent: agent)
                        }
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { select(card) }
            if editing == card {
                TextField(AppLanguage.text("settings.provider.baseURL"), text: $baseURL)
                    .textFieldStyle(.roundedBorder)
                SecureField(storedKey(card, endpoint: baseURL) == nil ? AppLanguage.text("settings.provider.keyMissing") : AppLanguage.text("settings.provider.keySaved"), text: $apiKey)
                    .textFieldStyle(.roundedBorder)
                Button(AppLanguage.text("settings.provider.save")) {
                    kind = card
                    save()
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(active ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(active ? Color.accentColor.opacity(0.45) : Weave.line))
    }

    private func load() {
        let profile = store.settings.agentProviders[agent] ?? AgentProviderProfile()
        kind = profile.kind
        baseURL = profile.resolvedBaseURL(agent: agent)
        liveCredential = Self.liveCredential(agent)
    }

    private var shownKind: AgentProviderKind {
        if kind != .builtin { return kind }
        guard let url = liveCredential?.baseURL, let matched = providerKind(url) else { return .builtin }
        return matched
    }

    private func cardTitle(_ card: AgentProviderKind) -> String {
        switch card {
        case .builtin:
            switch agent {
            case "claude": return "Claude Official"
            case "codex": return "Codex"
            case "gemini": return "Gemini"
            case "grokbuild": return "Grok"
            default: return HandoffModel.agentName(agent)
            }
        case .deepseek: return "DeepSeek"
        case .openrouter: return "OpenRouter"
        case .custom: return AppLanguage.text("settings.provider.custom")
        }
    }

    private func cardSubtitle(_ card: AgentProviderKind) -> String {
        switch card {
        case .builtin:
            switch agent {
            case "claude": return "https://www.anthropic.com/claude-code"
            case "codex": return "https://chatgpt.com"
            case "gemini": return "https://aistudio.google.com"
            case "grokbuild": return "https://grok.com"
            case "antigravity": return "https://antigravity.google"
            default: return AppLanguage.text("settings.provider.builtin")
            }
        case .deepseek, .openrouter:
            return AgentProviderProfile(kind: card).resolvedBaseURL(agent: agent)
        case .custom:
            if kind == .custom, !baseURL.isEmpty { return baseURL }
            if let url = liveCredential?.baseURL, providerKind(url) == .custom { return url }
            return AppLanguage.text("settings.provider.baseURL")
        }
    }

    private func providerKind(_ url: String) -> AgentProviderKind? {
        switch BalanceService.detect(baseURL: url) {
        case .deepseek: return .deepseek
        case .openrouter: return .openrouter
        case .stepfun, .siliconFlow, .novita, .mimo: return .custom
        case nil: return nil
        }
    }

    // Reuse a credential only for the endpoint it was saved for. The editor's
    // kind and URL may already refer to a different, unsaved selection.
    private func storedKey(_ card: AgentProviderKind, endpoint: String? = nil) -> String? {
        guard card != .builtin else { return nil }
        let profile = store.settings.agentProviders[agent]
        let target = endpoint ?? (card == .custom ? customURL : AgentProviderProfile(kind: card).resolvedBaseURL(agent: agent))
        guard let target, !target.isEmpty else { return nil }
        if let live = liveCredential, live.baseURL == target { return live.apiKey }
        if let key = try? AgentProviderKeychain.load(agent: agent, kind: card, endpoint: target) { return key }
        if let profile, profile.kind == card, profile.resolvedBaseURL(agent: agent) == target {
            return try? AgentProviderKeychain.load(agent: agent, kind: card)
        }
        return nil
    }

    private func select(_ card: AgentProviderKind) {
        apiKey = ""
        if card == shownKind {
            guard card != .builtin else { return }
            editing = editing == card ? nil : card
            return
        }
        if card == .builtin {
            kind = .builtin
            editing = nil
            baseURL = ""
            apiKey = ""
            save()
            return
        }
        guard let key = storedKey(card) else {
            editing = card
            if card != .custom { baseURL = AgentProviderProfile(kind: card).resolvedBaseURL(agent: agent) }
            else if let url = liveCredential?.baseURL, providerKind(url) == .custom { baseURL = url }
            return
        }
        let url = card == .custom ? customURL : AgentProviderProfile(kind: card).resolvedBaseURL(agent: agent)
        guard let url, url.hasPrefix("http") else {
            editing = card
            return
        }
        kind = card
        editing = nil
        baseURL = url
        apiKey = key
        save()
    }

    private var customURL: String? {
        if kind == .custom, baseURL.hasPrefix("http") { return baseURL }
        if let url = liveCredential?.baseURL, providerKind(url) == .custom { return url }
        return nil
    }

    private func refreshBalance() {
        let card = shownKind
        guard card != .builtin, let key = storedKey(card) else {
            balanceText = nil
            return
        }
        let url = cardSubtitle(card)
        guard BalanceService.detect(baseURL: url) != nil else { balanceText = nil; return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let quota = try await OfficialQuota.balance(baseURL: url, apiKey: key)
                if let line = quota.lines.first(where: { $0.amount != nil }) {
                    balanceText = [line.amount, line.unit].compactMap { $0 }.joined(separator: " ")
                }
            } catch {
                balanceText = nil
                feedback = AccountQuotaCopy.message(error)
                failed = true
            }
        }
    }

    private static func liveCredential(_ agent: String) -> LiveBalanceCredential? {
        switch agent {
        case "claude":
            let settings = try? Data(contentsOf: ClaudePaths().directory.appendingPathComponent("settings.json"))
            return LiveBalanceCredentialReader.claude(settings: settings)
        case "codex":
            let text = try? String(contentsOf: AppPaths.codexHome.appendingPathComponent("config.toml"), encoding: .utf8)
            return text.flatMap(LiveBalanceCredentialReader.codex)
        case "gemini":
            let text = try? String(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/.env"), encoding: .utf8)
            return text.flatMap(LiveBalanceCredentialReader.gemini)
        case "antigravity":
            let config = try? Data(contentsOf: AppPaths.antigravityConfigHome.appendingPathComponent("config.json"))
            return LiveBalanceCredentialReader.antigravity(config: config)
        default:
            return nil
        }
    }

    private func save() {
        let profile = AgentProviderProfile(kind: kind, baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
        do {
            let endpoint = profile.resolvedBaseURL(agent: agent)
            if kind != .builtin {
                guard let parts = URLComponents(string: endpoint), let host = parts.host, !host.isEmpty,
                      ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
                      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                      !endpoint.contains(where: { $0.isNewline }), !apiKey.contains(where: { $0.isNewline })
                else { throw AccountQuotaError.invalidResponse }
            }
            let existing = storedKey(kind, endpoint: endpoint)
            let typed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = typed.isEmpty ? existing : typed
            if kind == .builtin {
                try AgentProviderKeychain.remove(agent: agent)
            } else {
                guard let key, !key.isEmpty else { throw AccountQuotaError.missingAPIKey }
                try AgentProviderKeychain.save(key, agent: agent, kind: kind, endpoint: endpoint)
            }
            if AgentLiveConfig.supports(agent) {
                try AgentLiveConfigFile.apply(agent: agent, profile: profile, apiKey: kind == .builtin ? nil : key)
            }
            store.update { $0.agentProviders[agent] = profile }
            apiKey = ""
            liveCredential = Self.liveCredential(agent)
            editing = nil
            feedback = AppLanguage.text(AgentLiveConfig.supports(agent) ? "settings.provider.savedLive" : "settings.provider.saved")
            failed = false
            refreshBalance()
        } catch {
            feedback = AccountQuotaCopy.message(error)
            failed = true
        }
    }
}

enum AgentLiveConfigFile {
    static func apply(agent: String, profile: AgentProviderProfile, apiKey: String?) throws {
        switch agent {
        case "claude":
            let url = ClaudePaths().directory.appendingPathComponent("settings.json")
            let old = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            let updated = try ClaudeProviderSettings.applying(old, kind: profile.kind, baseURL: profile.resolvedBaseURL(agent: agent), apiKey: apiKey ?? "")
            try write(updated, to: url, replacing: old)
        case "codex":
            try rewrite(AppPaths.codexHome.appendingPathComponent("config.toml")) { text in
                try AgentLiveConfig.codex(text, kind: profile.kind, baseURL: profile.resolvedBaseURL(agent: agent), apiKey: apiKey ?? "")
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
            let updated = try AgentLiveConfig.antigravity(old, kind: profile.kind, baseURL: profile.resolvedBaseURL(agent: agent), apiKey: apiKey ?? "")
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

struct APIAccountsBlock: View {
    @EnvironmentObject private var store: SettingsStore
    @State private var results: [String: QuotaPresentation] = [:]
    @State private var loading: Set<String> = []
    @State private var adding = false
    @State private var draftName = ""
    @State private var draftProvider: APIAccountProvider = .deepseek
    @State private var draftKey = ""
    @State private var draftError: String?
    @State private var pendingRemoval: ManagedAPIAccount?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AppLanguage.text("settings.accounts.apiHeading")).font(.headline)
            Text(AppLanguage.text("settings.accounts.intro"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    if store.settings.apiAccounts.isEmpty {
                        Text(AppLanguage.text("settings.accounts.empty"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(10)
                    }
                    ForEach(store.settings.apiAccounts) { account in
                        if account.id != store.settings.apiAccounts.first?.id { Divider() }
                        apiRow(account)
                    }
                }
                .padding(6)
            }
            HStack {
                Button(AppLanguage.text("settings.accounts.add")) { adding = true }
                    .buttonStyle(.borderedProminent)
                Spacer()
            }
            Text(AppLanguage.text("settings.accounts.privacy"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $adding) { addSheet }
        .confirmationDialog(
            Text(AppLanguage.text("settings.accounts.removeTitle")),
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button(AppLanguage.text("settings.accounts.remove"), role: .destructive) { removePending() }
            Button(AppLanguage.text("settings.cancel"), role: .cancel) {}
        } message: {
            Text(AppLanguage.text("settings.accounts.removeMessage"))
        }
    }

    private var addSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(AppLanguage.text("settings.accounts.addTitle")).font(.title3.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text(AppLanguage.text("settings.accounts.name")).font(.caption.weight(.semibold))
                TextField(AppLanguage.text("settings.accounts.nameHint"), text: $draftName)
                    .textFieldStyle(.roundedBorder)
            }
            Picker(AppLanguage.text("settings.accounts.provider"), selection: $draftProvider) {
                Text("DeepSeek").tag(APIAccountProvider.deepseek)
                Text("OpenRouter").tag(APIAccountProvider.openrouter)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("API Key").font(.caption.weight(.semibold))
                SecureField(AppLanguage.text("settings.accounts.keyHint"), text: $draftKey)
                    .textFieldStyle(.roundedBorder)
            }
            Text(AppLanguage.text("settings.accounts.keyPrivacy"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let draftError {
                Text(draftError).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(AppLanguage.text("settings.cancel")) { adding = false }
                Button(AppLanguage.text("settings.accounts.save")) { saveDraft() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private func apiRow(_ account: ManagedAPIAccount) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name).font(.headline)
                    Text(providerName(account.provider)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(AppLanguage.text("settings.accounts.query")) { queryAPI(account) }
                    .disabled(loading.contains(account.id.uuidString))
                Button(AppLanguage.text("settings.accounts.remove"), role: .destructive) { pendingRemoval = account }
                if loading.contains(account.id.uuidString) { ProgressView().controlSize(.small) }
            }
            QuotaReadout(presentation: results[account.id.uuidString])
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func providerName(_ provider: APIAccountProvider) -> String {
        switch provider {
        case .deepseek: "DeepSeek"
        case .openrouter: "OpenRouter"
        }
    }

    private func queryAPI(_ account: ManagedAPIAccount) {
        let id = account.id.uuidString
        loading.insert(id)
        results[id] = nil
        Task {
            defer { loading.remove(id) }
            do {
                guard let key = try APIAccountKeychain.load(id: account.id) else { throw AccountQuotaError.missingAPIKey }
                let quota = try await AccountQuotaService.apiAccount(account, apiKey: key)
                results[id] = QuotaPresentation(quota: quota, checkedAt: Date())
            } catch {
                results[id] = QuotaPresentation(error: AccountQuotaCopy.message(error))
            }
        }
    }

    private func saveDraft() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { draftError = AppLanguage.text("settings.accounts.nameRequired"); return }
        guard !key.isEmpty else { draftError = AppLanguage.text("settings.accounts.keyRequired"); return }
        let account = ManagedAPIAccount(name: name, provider: draftProvider)
        do {
            try APIAccountKeychain.save(key, id: account.id)
            store.update { $0.apiAccounts.append(account) }
            draftName = ""
            draftKey = ""
            draftError = nil
            adding = false
        } catch {
            draftError = error.localizedDescription
        }
    }

    private func removePending() {
        guard let account = pendingRemoval else { return }
        try? APIAccountKeychain.remove(id: account.id)
        store.update { $0.apiAccounts.removeAll { $0.id == account.id } }
        results[account.id.uuidString] = nil
        pendingRemoval = nil
    }

}

private enum AccountQuotaCopy {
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
