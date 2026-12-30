import SwiftUI
import ContextWeaveCore

/// Loaded quota for one provider card. The same shape covers official accounts
/// (Claude, Codex, ...) and custom providers (balances, Token Plan credits).
struct ProviderQuotaState: Sendable {
    var loading = false
    var quota: AccountQuota?
    var checkedAt: Date?
    var error: String?
    var subtitle: String?
    var note: String?

    init(
        loading: Bool = false,
        quota: AccountQuota? = nil,
        checkedAt: Date? = nil,
        error: String? = nil,
        subtitle: String? = nil,
        note: String? = nil
    ) {
        self.loading = loading
        self.quota = quota
        self.checkedAt = checkedAt
        self.error = error
        self.subtitle = subtitle
        self.note = note
    }
}

@MainActor
enum ProviderQuotaLoader {
    private struct CacheEntry {
        let state: ProviderQuotaState
        let at: Date
    }

    private static var cache: [String: CacheEntry] = [:]
    private static var inFlight: [String: Task<ProviderQuotaState, Never>] = [:]
    private static var generations: [String: Int] = [:]
    private static let cacheTTL: TimeInterval = 30

    /// A fresh cached readout, if one exists. Lets a page paint instantly when
    /// switching tabs instead of flashing a spinner and re-querying every API.
    static func cached(providerID: String) -> ProviderQuotaState? {
        guard let entry = cache[providerID], Date().timeIntervalSince(entry.at) < cacheTTL else { return nil }
        return entry.state
    }

    /// Drops a cached readout and supersedes any in-flight fetch for this
    /// provider. Used when its config/key changes or it is deleted, so a late
    /// result from the old settings can never repopulate the card.
    static func invalidate(providerID: String) {
        cache.removeValue(forKey: providerID)
        generations[providerID, default: 0] += 1
        inFlight[providerID]?.cancel()
        inFlight.removeValue(forKey: providerID)
    }

    /// Loads one provider's quota off the main thread. Concurrent callers share
    /// one in-flight request; plain loads also reuse a fresh cached result.
    /// `force` bypasses the cache (explicit refresh) but still joins an
    /// in-flight request instead of firing a duplicate.
    static func load(provider: ModelProvider, force: Bool = false) async -> ProviderQuotaState {
        let id = provider.id
        if let running = inFlight[id] {
            return await running.value
        }
        if !force, let entry = cache[id], Date().timeIntervalSince(entry.at) < cacheTTL {
            return entry.state
        }
        // The Antigravity probe consults NSWorkspace, so resolve it before
        // leaving the main actor; the fetch itself runs on the cooperative pool.
        let antigravityExecutable = provider.officialAgent == "antigravity" ? Self.antigravityExecutable() : nil
        let generation = (generations[id] ?? 0) + 1
        generations[id] = generation
        let task = Task.detached(priority: .utility) {
            await ProviderQuotaFetch.fetch(provider: provider, antigravityExecutable: antigravityExecutable, interactive: force)
        }
        inFlight[id] = task
        let state = await task.value
        // A provider edit/delete may have superseded this fetch while it ran.
        guard generations[id] == generation else { return state }
        inFlight[id] = nil
        cache[id] = CacheEntry(state: state, at: Date())
        return state
    }

    private static func antigravityExecutable() -> String? {
        let installed = AgentAppCatalog.snapshot().first { $0.agent == "antigravity" }
        return installed?.path.flatMap { $0.hasSuffix(".app") ? nil : $0 }
    }
}

/// The actual quota fetch work: file reads and network calls, kept off the
/// main actor so a slow disk or API can never jank the UI.
enum ProviderQuotaFetch {
    static func fetch(provider: ModelProvider, antigravityExecutable: String?, interactive: Bool) async -> ProviderQuotaState {
        switch provider.kind {
        case .official:
            return await loadOfficial(provider, antigravityExecutable: antigravityExecutable, interactive: interactive)
        case .custom:
            return await loadCustom(provider, interactive: interactive)
        }
    }

    private static func loadOfficial(_ provider: ModelProvider, antigravityExecutable: String?, interactive: Bool) async -> ProviderQuotaState {
        guard let agent = provider.officialAgent, !agent.isEmpty,
              let account = localAccount(agent: agent, antigravityExecutable: antigravityExecutable) else {
            return ProviderQuotaState(note: AppLanguage.text("settings.quota.unsupported"))
        }
        let subtitle = account.subtitle.isEmpty ? nil : account.subtitle
        if account.usesAPIKey {
            // API-key mode has no subscription quota; fall back to the matching
            // provider balance when the key points at a supported host.
            if let credential = apiKeyCredential(agent: agent),
               BalanceService.detect(baseURL: credential.baseURL) != nil,
               let quota = try? await OfficialQuota.balance(baseURL: credential.baseURL, apiKey: credential.apiKey) {
                return ProviderQuotaState(quota: quota, checkedAt: Date(), subtitle: subtitle)
            }
            return ProviderQuotaState(subtitle: subtitle, note: AppLanguage.text("settings.quota.apiKeyMode"))
        }
        if !account.signedIn {
            return ProviderQuotaState(note: AppLanguage.text("settings.accounts.signedOut"))
        }
        if !account.canQuery {
            return ProviderQuotaState(
                subtitle: subtitle,
                note: AppLanguage.text("settings.accounts.expired")
            )
        }
        do {
            let quota = try await officialQuota(agent: agent, antigravityExecutable: antigravityExecutable, interactive: interactive)
            return ProviderQuotaState(quota: quota, checkedAt: Date(), subtitle: subtitle)
        } catch is KeychainError {
            return ProviderQuotaState(error: AppLanguage.text("settings.models.keyLocked"), subtitle: subtitle)
        } catch {
            return ProviderQuotaState(error: AccountQuotaCopy.message(error), subtitle: subtitle)
        }
    }

    private static func loadCustom(_ provider: ModelProvider, interactive: Bool) async -> ProviderQuotaState {
        guard let endpoint = provider.endpoints.first(where: { BalanceService.detect(baseURL: $0.baseURL) != nil }) else {
            return ProviderQuotaState(note: AppLanguage.text("settings.quota.unsupported"))
        }
        let stored: String?
        do {
            stored = try ModelProviderKeychain.load(provider: provider, endpoint: endpoint, interactive: interactive)
        } catch {
            return ProviderQuotaState(error: AppLanguage.text("settings.models.keyLocked"))
        }
        guard let key = stored, !key.isEmpty else {
            return ProviderQuotaState(error: AccountQuotaCopy.message(AccountQuotaError.missingAPIKey))
        }
        do {
            let quota = try await OfficialQuota.balance(baseURL: endpoint.baseURL, apiKey: key)
            return ProviderQuotaState(quota: quota, checkedAt: Date())
        } catch {
            return ProviderQuotaState(error: AccountQuotaCopy.message(error))
        }
    }

    private static func localAccount(agent: String, antigravityExecutable: String?) -> LocalAccountSummary? {
        switch agent {
        case "claude":
            return LocalAccountCatalog.claude(config: claudeConfig(), settings: claudeSettings(), environment: ProcessInfo.processInfo.environment)
        case "codex":
            return LocalAccountCatalog.codex(auth: try? Data(contentsOf: AppPaths.codexHome.appendingPathComponent("auth.json")))
        case "gemini":
            return LocalAccountCatalog.gemini()
        case "grokbuild":
            let auth = try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok/auth.json"))
            return LocalAccountCatalog.grok(auth: auth)
        case "antigravity":
            let config = try? Data(contentsOf: AppPaths.antigravityConfigHome.appendingPathComponent("config.json"))
            return LocalAccountCatalog.antigravity(executable: antigravityExecutable, config: config)
        default:
            return nil
        }
    }

    private static func apiKeyCredential(agent: String) -> LiveBalanceCredential? {
        switch agent {
        case "claude":
            return LiveBalanceCredentialReader.claude(settings: claudeSettings())
        case "codex":
            guard let config = try? String(contentsOf: AppPaths.codexHome.appendingPathComponent("config.toml"), encoding: .utf8) else { return nil }
            return LiveBalanceCredentialReader.codex(config: config)
        case "gemini":
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/.env")
            guard let env = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return LiveBalanceCredentialReader.gemini(env: env)
        case "antigravity":
            let config = try? Data(contentsOf: AppPaths.antigravityConfigHome.appendingPathComponent("config.json"))
            return LiveBalanceCredentialReader.antigravity(config: config)
        default:
            return nil
        }
    }

    private static func officialQuota(agent: String, antigravityExecutable: String?, interactive: Bool) async throws -> AccountQuota {
        switch agent {
        case "claude":
            return try await AccountQuotaService.claude(interactive: interactive)
        case "codex":
            return try await AccountQuotaService.codex(home: AppPaths.codexHome)
        case "gemini":
            return try await OfficialQuota.gemini()
        case "grokbuild":
            let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok")
            return try await OfficialQuota.grok(home: home)
        case "antigravity":
            guard let executable = antigravityExecutable else {
                throw AccountQuotaError.missingCredential
            }
            let config = try? Data(contentsOf: AppPaths.antigravityConfigHome.appendingPathComponent("config.json"))
            return try await OfficialQuota.antigravity(executable: executable, config: config)
        default:
            throw AccountQuotaError.missingCredential
        }
    }

    private static func claudeConfig() -> Data? {
        try? Data(contentsOf: ClaudePaths().configuration)
    }

    private static func claudeSettings() -> Data? {
        try? Data(contentsOf: ClaudePaths().directory.appendingPathComponent("settings.json"))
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

    /// Human-friendly plan labels for raw plan codes returned by quota APIs.
    static func planLabel(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = value.split(whereSeparator: { $0 == ":" || $0 == "_" || $0 == " " }).map { word -> String in
            switch word.lowercased() {
            case "prolite", "pro-lite": return "Pro Lite"
            case "pro": return "Pro"
            case "plus": return "Plus"
            case "max": return "Max"
            case "lite": return "Lite"
            case "standard": return "Standard"
            case "free": return "Free"
            case "team": return "Team"
            case "business": return "Business"
            case "enterprise": return "Enterprise"
            case "edu": return "Edu"
            case "year", "yearly", "annual": return "Yearly"
            case "month", "monthly": return "Monthly"
            default: return String(word)
            }
        }
        return words.isEmpty ? value : words.joined(separator: " · ")
    }
}

/// Unified quota panel placed inside every provider card. Official windows,
/// Token Plan credits and cash balances all render through the same tiles.
struct ProviderQuotaPanel: View {
    let state: ProviderQuotaState?
    var onRefresh: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text(AppLanguage.text("settings.quota.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Weave.muted)
                if let plan = state?.quota?.plan, !plan.isEmpty {
                    Text(AccountQuotaCopy.planLabel(plan))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Weave.muted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .overlay(Capsule().strokeBorder(Weave.line))
                }
                Spacer(minLength: 6)
                if let onRefresh {
                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .disabled(state?.loading == true)
                    .help(AppLanguage.text("settings.models.refreshBalances"))
                }
                if state?.loading == true {
                    ProgressView().controlSize(.mini)
                }
                if let checkedAt = state?.checkedAt {
                    Text(String(
                        format: AppLanguage.text("settings.accounts.updated"),
                        checkedAt.formatted(date: .omitted, time: .shortened)
                    ))
                    .font(.caption2)
                    .foregroundStyle(Weave.muted)
                    .help(checkedAt.formatted(date: .abbreviated, time: .shortened))
                }
            }
            content
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Weave.canvas.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Weave.line))
    }

    @ViewBuilder
    private var content: some View {
        if let state {
            let lines = Self.visibleLines(state.quota)
            if !lines.isEmpty {
                VStack(spacing: 8) {
                    ForEach(lines) { line in
                        QuotaLineTile(line: line)
                    }
                }
                if let error = state.error {
                    QuotaMessage(text: error, symbol: "exclamationmark.triangle", color: .red)
                } else if let note = state.note {
                    QuotaMessage(text: note, symbol: "info.circle", color: Weave.muted)
                }
            } else if let error = state.error {
                QuotaMessage(text: error, symbol: "exclamationmark.triangle", color: .red, selectable: true)
            } else if let note = state.note {
                QuotaMessage(text: note, symbol: "info.circle", color: Weave.muted)
            } else if state.loading {
                loadingLabel
            } else {
                Text("—").font(.caption).foregroundStyle(Weave.muted)
            }
        } else {
            loadingLabel
        }
    }

    /// Raw purchase-credit counts (Codex extra credits) stay hidden: users care
    /// about remaining percentage and balances, not credit counts. Token Plan
    /// keeps its percentage tile, and free rate-limit resets stay visible.
    static func visibleLines(_ quota: AccountQuota?) -> [QuotaLine] {
        guard let quota else { return [] }
        return quota.lines.filter { line in
            line.kind != .credits
                || line.remainingPercent != nil
                || line.id == "reset-credits"
        }
    }

    private var loadingLabel: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(AppLanguage.text("settings.quota.loading"))
                .font(.caption)
                .foregroundStyle(Weave.muted)
        }
    }
}

private struct QuotaMessage: View {
    let text: String
    let symbol: String
    let color: Color
    var selectable = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol)
                .font(.caption2)
            messageText
        }
        .foregroundStyle(color)
    }

    @ViewBuilder
    private var messageText: some View {
        if selectable {
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else {
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One metric tile: a remaining window (percentage + bar + reset), a credit
/// package (percentage + remaining credits), or a cash/credit balance.
private struct QuotaLineTile: View {
    let line: QuotaLine

    private var percent: Double? {
        guard let value = line.remainingPercent else { return nil }
        return min(100, max(0, value))
    }

    private var isPlanPackage: Bool {
        line.kind == .credits && line.remainingPercent != nil
    }

    private var tone: Color {
        guard let percent else { return Weave.thread }
        if percent <= 10 { return .red }
        if percent < 30 { return .orange }
        return Weave.thread
    }

    private var amountText: String? {
        guard let amount = line.amount, !amount.isEmpty else { return nil }
        if line.id == "reset-credits" {
            return "\(amount) \(AppLanguage.text("settings.quota.times"))"
        }
        if let unit = line.unit, !unit.isEmpty { return "\(amount) \(unit)" }
        return amount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(Weave.muted)
                .lineLimit(1)
                .help(title)
            if let percent {
                Text(remainingText(percent))
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(tone)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                quotaBar(percent: percent)
            } else {
                Text(valueText)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(line.unlimited ? Weave.muted : Weave.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .help(valueText)
            }
            if let resetsAt = line.resetsAt {
                Text(String(
                    format: AppLanguage.text(isPlanPackage ? "settings.quota.periodEnds" : "settings.accounts.resets"),
                    resetsAt.formatted(date: .abbreviated, time: .shortened)
                ))
                .font(.caption2)
                .foregroundStyle(Weave.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Weave.line))
    }

    private var title: String {
        if line.id == "reset-credits" {
            return AppLanguage.text("settings.quota.resetCredits")
        }
        switch line.kind {
        case .fiveHour:
            return AppLanguage.text("settings.accounts.window.fiveHour")
        case .weekly:
            return AppLanguage.text("settings.accounts.window.weekly")
        case .scopedWeekly:
            let name = line.scopeName ?? ""
            return name.isEmpty
                ? AppLanguage.text("settings.accounts.window.weekly")
                : String(format: AppLanguage.text("settings.accounts.window.scoped"), name)
        case .credits:
            return isPlanPackage
                ? AppLanguage.text("settings.quota.tokenPlan")
                : AppLanguage.text("settings.accounts.window.credits")
        case .balance:
            return AppLanguage.text("settings.accounts.window.balance")
        }
    }

    private var valueText: String {
        if line.unlimited { return AppLanguage.text("settings.accounts.unlimited") }
        return amountText ?? "—"
    }

    private func remainingText(_ value: Double) -> String {
        String(
            format: AppLanguage.text("settings.accounts.remainingPercent"),
            Self.percentNumber(value)
        )
    }

    private static func percentNumber(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.05 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }

    private func quotaBar(percent: Double) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(tone)
                    .frame(width: max(percent > 0 ? 3 : 0, geometry.size.width * percent / 100))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
