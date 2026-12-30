import Foundation
import Security

public enum APIAccountProvider: String, Codable, CaseIterable, Sendable {
    case deepseek
    case openrouter
}

/// A saved API account. The key itself stays in the Keychain.
public struct ManagedAPIAccount: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var provider: APIAccountProvider

    public init(id: UUID = UUID(), name: String, provider: APIAccountProvider) {
        self.id = id
        self.name = name
        self.provider = provider
    }
}

public enum QuotaKind: String, Equatable, Sendable {
    case fiveHour
    case weekly
    case scopedWeekly
    case credits
    case balance
}

public struct QuotaLine: Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: QuotaKind
    public var scopeName: String?
    public var remainingPercent: Double?
    public var amount: String?
    public var unit: String?
    public var unlimited: Bool
    public var resetsAt: Date?

    public init(
        id: String,
        kind: QuotaKind,
        scopeName: String? = nil,
        remainingPercent: Double? = nil,
        amount: String? = nil,
        unit: String? = nil,
        unlimited: Bool = false,
        resetsAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.scopeName = scopeName
        self.remainingPercent = remainingPercent
        self.amount = amount
        self.unit = unit
        self.unlimited = unlimited
        self.resetsAt = resetsAt
    }
}

public struct AccountQuota: Equatable, Sendable {
    public var plan: String?
    public var lines: [QuotaLine]

    public init(plan: String? = nil, lines: [QuotaLine]) {
        self.plan = plan
        self.lines = lines
    }
}

public enum AccountQuotaError: Error, Equatable {
    case missingCredential
    case loginExpired
    case missingAPIKey
    case invalidResponse
    case httpStatus(Int)
}

public struct LocalAccountSummary: Equatable, Sendable, Identifiable {
    public var id: String
    public var agent: String
    public var title: String
    public var subtitle: String
    public var signedIn: Bool
    public var canQuery: Bool
    /// Claude Code is configured with an API key or auth token, so the OAuth login is not the active credential.
    public var usesAPIKey: Bool

    public init(id: String, agent: String, title: String, subtitle: String, signedIn: Bool, canQuery: Bool, usesAPIKey: Bool = false) {
        self.id = id
        self.agent = agent
        self.title = title
        self.subtitle = subtitle
        self.signedIn = signedIn
        self.canQuery = canQuery
        self.usesAPIKey = usesAPIKey
    }
}

public enum LocalAccountCatalog {
    public static func claude(config: Data?, settings: Data? = nil, environment: [String: String] = [:]) -> LocalAccountSummary {
        let apiKey = claudeAPIKeyMode(settings: settings, environment: environment)
        if apiKey.active {
            return LocalAccountSummary(
                id: "claude",
                agent: "claude",
                title: "Claude Code",
                subtitle: apiKey.host ?? "",
                signedIn: false,
                canQuery: false,
                usesAPIKey: true
            )
        }
        let account = config.flatMap { jsonObject($0)?["oauthAccount"] as? [String: Any] }
        let email = trimmed(account?["emailAddress"])
        let displayName = trimmed(account?["displayName"])
        let organization = trimmed(account?["organizationName"])
        let plan = trimmed(account?["seatTier"]) ?? trimmed(account?["organizationRateLimitTier"]) ?? trimmed(account?["billingType"])
        let signedIn = email != nil || trimmed(account?["accountUuid"]) != nil
        let title = displayName ?? email ?? "Claude Code"
        return LocalAccountSummary(
            id: "claude",
            agent: "claude",
            title: title,
            subtitle: joined([email == title ? nil : email, organization, plan]),
            signedIn: signedIn,
            canQuery: signedIn
        )
    }

    /// Claude Code prefers `ANTHROPIC_API_KEY` / `ANTHROPIC_AUTH_TOKEN` over a saved login.
    static func claudeAPIKeyMode(settings: Data?, environment: [String: String]) -> (active: Bool, host: String?) {
        var values = environment
        if let env = settings.flatMap({ jsonObject($0)?["env"] as? [String: Any] }) {
            for (key, value) in env {
                if let text = value as? String { values[key] = text }
            }
        }
        let active = trimmed(values["ANTHROPIC_API_KEY"]) != nil || trimmed(values["ANTHROPIC_AUTH_TOKEN"]) != nil
        let host = trimmed(values["ANTHROPIC_BASE_URL"]).flatMap { URL(string: $0)?.host }
        return (active, host)
    }

    public static func codex(auth: Data?, now: Date = Date()) -> LocalAccountSummary {
        guard let root = auth.flatMap(jsonObject) else {
            return unsigned(id: "codex", agent: "codex", title: "Codex")
        }
        let tokens = root["tokens"] as? [String: Any]
        let token = trimmed(tokens?["access_token"])
        let payload = token.flatMap(jwtPayload)
        let email = trimmed(payload?["email"])
        let expired = token.map { jwtExpired($0, now: now) } ?? true
        let signedIn = token != nil
        return LocalAccountSummary(
            id: "codex",
            agent: "codex",
            title: email ?? "Codex",
            subtitle: signedIn ? (expired ? "" : "ChatGPT") : "",
            signedIn: signedIn,
            canQuery: signedIn && !expired && trimmed(tokens?["account_id"]) != nil
        )
    }

    private static func unsigned(id: String, agent: String, title: String) -> LocalAccountSummary {
        LocalAccountSummary(id: id, agent: agent, title: title, subtitle: "", signedIn: false, canQuery: false)
    }
}

public enum AccountQuotaParser {
    public static func claudeUsage(_ data: Data) throws -> AccountQuota {
        guard let json = jsonObject(data) else { throw AccountQuotaError.invalidResponse }
        var lines: [QuotaLine] = []
        if let limits = json["limits"] as? [Any] {
            for (index, item) in limits.enumerated() {
                guard let object = item as? [String: Any], let used = number(object["percent"]) else { continue }
                let kindName = object["kind"] as? String ?? ""
                let scope = ((object["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                let kind: QuotaKind = kindName == "weekly_scoped" ? .scopedWeekly : (kindName.contains("week") ? .weekly : .fiveHour)
                lines.append(QuotaLine(
                    id: "limit-\(index)",
                    kind: kind,
                    scopeName: trimmed(scope),
                    remainingPercent: remaining(used: used),
                    resetsAt: date(object["resets_at"])
                ))
            }
        }
        if lines.isEmpty {
            appendWindow(json["five_hour"], id: "five-hour", kind: .fiveHour, into: &lines)
            appendWindow(json["seven_day"], id: "seven-day", kind: .weekly, into: &lines)
            appendWindow(json["seven_day_opus"], id: "seven-day-opus", kind: .scopedWeekly, scope: "Opus", into: &lines)
            appendWindow(json["seven_day_sonnet"], id: "seven-day-sonnet", kind: .scopedWeekly, scope: "Sonnet", into: &lines)
        }
        if let spend = json["spend"] as? [String: Any], let balance = money(spend["balance"]) {
            lines.append(QuotaLine(id: "spend", kind: .balance, amount: balance.amount, unit: balance.unit))
        }
        guard !lines.isEmpty else { throw AccountQuotaError.invalidResponse }
        return AccountQuota(lines: lines)
    }

    public static func codexUsage(_ data: Data) throws -> AccountQuota {
        guard let json = jsonObject(data) else { throw AccountQuotaError.invalidResponse }
        let plan = trimmed(json["plan_type"])
        var lines: [QuotaLine] = []
        if let rate = json["rate_limit"] as? [String: Any] {
            appendCodexWindow(rate["primary_window"], id: "primary", into: &lines)
            appendCodexWindow(rate["secondary_window"], id: "secondary", into: &lines)
        }
        if let credits = json["credits"] as? [String: Any] {
            let unlimited = credits["unlimited"] as? Bool ?? false
            let balance = trimmed(credits["balance"]) ?? (credits["balance"] as? NSNumber).map { $0.stringValue }
            if unlimited || balance != nil || (credits["has_credits"] as? Bool == true) {
                lines.append(QuotaLine(id: "credits", kind: .credits, amount: balance, unit: "Credits", unlimited: unlimited))
            }
        }
        guard plan != nil || !lines.isEmpty else { throw AccountQuotaError.invalidResponse }
        return AccountQuota(plan: plan, lines: lines)
    }

    /// Counts still-available Codex limit-reset credits. An unreadable expiry counts as available.
    public static func codexResetCredits(_ data: Data, now: Date = Date()) -> QuotaLine? {
        guard let credits = jsonObject(data)?["credits"] as? [Any] else { return nil }
        var count = 0
        var soonest: Date?
        for item in credits {
            guard let credit = item as? [String: Any], credit["status"] as? String == "available" else { continue }
            if let expiry = date(credit["expires_at"]), expiry <= now { continue }
            count += 1
            if let expiry = date(credit["expires_at"]), soonest == nil || expiry < soonest! { soonest = expiry }
        }
        guard count > 0 else { return nil }
        return QuotaLine(id: "reset-credits", kind: .credits, amount: String(count), resetsAt: soonest)
    }

    public static func geminiQuota(load: Data, quota: Data) throws -> AccountQuota {
        guard let body = jsonObject(quota) else { throw AccountQuotaError.invalidResponse }
        var lowest: [String: (remaining: Double, reset: Date?)] = [:]
        for item in body["buckets"] as? [Any] ?? [] {
            guard let bucket = item as? [String: Any] else { continue }
            let model = (bucket["modelId"] as? String) ?? "unknown"
            let name = geminiTier(model)
            let fraction = min(1, max(0, number(bucket["remainingFraction"]) ?? 1))
            let reset = date(bucket["resetTime"])
            if let current = lowest[name] {
                if fraction < current.remaining { lowest[name] = (fraction, reset ?? current.reset) }
            } else {
                lowest[name] = (fraction, reset)
            }
        }
        let order = ["Pro", "Flash", "Flash Lite"]
        let lines = lowest.keys.sorted { lhs, rhs in
            (order.firstIndex(of: lhs) ?? 9, lhs) < (order.firstIndex(of: rhs) ?? 9, rhs)
        }.map { name in
            QuotaLine(id: "gemini-\(name)", kind: .scopedWeekly, scopeName: name, remainingPercent: lowest[name]!.remaining * 100, resetsAt: lowest[name]!.reset)
        }
        guard !lines.isEmpty else { throw AccountQuotaError.invalidResponse }
        return AccountQuota(plan: geminiPlan(load), lines: lines)
    }

    public static func antigravityUsage(_ data: Data) throws -> AccountQuota {
        guard let root = jsonObject(data), root["status"] as? String == "SUCCESS",
              let groups = ((root["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [Any] else {
            throw AccountQuotaError.invalidResponse
        }
        let names = [
            "gemini-5h": ("five-hour", QuotaKind.fiveHour, nil as String?),
            "gemini-weekly": ("weekly", .weekly, nil),
            "gemini-argon-wtu-weekly": ("argon", .scopedWeekly, "Argon"),
            "3p-5h": ("third-five", .scopedWeekly, "Claude / GPT"),
            "3p-weekly": ("third-week", .scopedWeekly, "Claude / GPT")
        ]
        var lines: [QuotaLine] = []
        for group in groups {
            for bucket in (group as? [String: Any])?["buckets"] as? [Any] ?? [] {
                guard let object = bucket as? [String: Any],
                      let id = object["id"] as? String,
                      let mapped = names[id],
                      let fraction = number(object["remaining_fraction"]) else { continue }
                lines.append(QuotaLine(
                    id: mapped.0,
                    kind: mapped.1,
                    scopeName: mapped.2,
                    remainingPercent: min(100, max(0, fraction * 100)),
                    resetsAt: date(object["reset_time"])
                ))
            }
        }
        guard !lines.isEmpty else { throw AccountQuotaError.invalidResponse }
        return AccountQuota(lines: lines)
    }

    public static func stepFunBalance(_ data: Data) throws -> AccountQuota {
        guard let balance = number(jsonObject(data)?["balance"]) else { throw AccountQuotaError.invalidResponse }
        return AccountQuota(plan: "StepFun", lines: [QuotaLine(id: "balance", kind: .balance, amount: formatAmount(balance), unit: "CNY")])
    }

    public static func siliconFlowBalance(_ data: Data, china: Bool) throws -> AccountQuota {
        guard let payload = jsonObject(data)?["data"] as? [String: Any], let balance = number(payload["totalBalance"]) else {
            throw AccountQuotaError.invalidResponse
        }
        return AccountQuota(plan: china ? "SiliconFlow" : "SiliconFlow (EN)", lines: [QuotaLine(id: "balance", kind: .balance, amount: formatAmount(balance), unit: china ? "CNY" : "USD")])
    }

    public static func novitaBalance(_ data: Data) throws -> AccountQuota {
        guard let available = number(jsonObject(data)?["availableBalance"]) else { throw AccountQuotaError.invalidResponse }
        return AccountQuota(plan: "Novita AI", lines: [QuotaLine(id: "balance", kind: .balance, amount: formatAmount(available / 10_000), unit: "USD")])
    }

    public static func mimoBalance(_ data: Data) throws -> AccountQuota {
        guard let infos = jsonObject(data)?["balance_infos"] as? [Any] else { throw AccountQuotaError.invalidResponse }
        let lines: [QuotaLine] = infos.enumerated().compactMap { index, item in
            guard let info = item as? [String: Any], let total = number(info["total_available"]) else { return nil }
            let frozen = number(info["frozen_balance"]) ?? 0
            return QuotaLine(id: "balance-\(index)", kind: .balance, amount: formatAmount(total - frozen), unit: trimmed(info["currency"]) ?? "CNY")
        }
        guard !lines.isEmpty else { throw AccountQuotaError.invalidResponse }
        return AccountQuota(plan: "Xiaomi MiMo", lines: lines)
    }

    /// Token Plan (`tp-` / `ttp-` keys) uses its own credit quota instead of a
    /// cash balance: GET /v1/platform/token_plan.
    public static func mimoTokenPlan(_ data: Data) throws -> AccountQuota {
        guard let root = jsonObject(data),
              let quota = root["quota"] as? [String: Any],
              let total = number(quota["total_credits"]) else {
            throw AccountQuotaError.invalidResponse
        }
        let used = number(quota["used_credits"]) ?? 0
        let remaining = max(0, number(quota["remaining_credits"]) ?? (total - used))
        let percent = total > 0 ? min(100, max(0, remaining / total * 100)) : nil
        let planCode = trimmed(root["plan_code"])
        let endAt = tokenPlanDate((root["period"] as? [String: Any])?["end_at"])
        return AccountQuota(
            plan: planCode,
            lines: [
                QuotaLine(
                    id: "token-plan",
                    kind: .credits,
                    scopeName: planCode,
                    remainingPercent: percent,
                    amount: formatCredits(remaining),
                    unit: "Credits",
                    resetsAt: endAt
                )
            ]
        )
    }

    private static func geminiTier(_ model: String) -> String {
        if model.contains("flash-lite") { return "Flash Lite" }
        if model.contains("flash") { return "Flash" }
        if model.contains("pro") { return "Pro" }
        return model
    }

    private static func geminiPlan(_ data: Data) -> String? {
        guard let root = jsonObject(data) else { return nil }
        for key in ["currentTier", "paidTier", "tier"] {
            if let object = root[key] as? [String: Any], let name = trimmed(object["name"]) ?? trimmed(object["id"]) { return name }
            if let name = trimmed(root[key]) { return name }
        }
        return nil
    }

    private static func formatAmount(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private static func formatCredits(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = value.rounded() == value ? 0 : 2
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)
    }

    /// Token Plan period timestamps are UTC without a zone suffix:
    /// `YYYY-MM-DD HH:mm:ss`.
    private static func tokenPlanDate(_ value: Any?) -> Date? {
        guard let text = trimmed(value) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text)
    }

    public static func deepSeekBalance(_ data: Data) throws -> AccountQuota {
        guard let json = jsonObject(data), let infos = json["balance_infos"] as? [Any] else { throw AccountQuotaError.invalidResponse }
        let lines: [QuotaLine] = infos.enumerated().compactMap { index, item in
            guard let info = item as? [String: Any], let amount = trimmed(info["total_balance"]) ?? (info["total_balance"] as? NSNumber).map(\.stringValue) else { return nil }
            return QuotaLine(id: "balance-\(index)", kind: .balance, amount: amount, unit: trimmed(info["currency"]))
        }
        guard !lines.isEmpty else { throw AccountQuotaError.invalidResponse }
        return AccountQuota(lines: lines)
    }

    public static func openRouterCredits(_ data: Data) throws -> AccountQuota {
        guard let json = jsonObject(data), let payload = json["data"] as? [String: Any],
              let credits = number(payload["total_credits"]), let usage = number(payload["total_usage"]) else {
            throw AccountQuotaError.invalidResponse
        }
        let remaining = max(0, credits - usage)
        return AccountQuota(lines: [QuotaLine(id: "credits", kind: .balance, amount: String(format: "%.2f", remaining), unit: "USD")])
    }

    private static func appendWindow(_ value: Any?, id: String, kind: QuotaKind, scope: String? = nil, into lines: inout [QuotaLine]) {
        guard let object = value as? [String: Any], let used = number(object["utilization"]) else { return }
        lines.append(QuotaLine(id: id, kind: kind, scopeName: scope, remainingPercent: remaining(used: used), resetsAt: date(object["resets_at"])))
    }

    private static func appendCodexWindow(_ value: Any?, id: String, into lines: inout [QuotaLine]) {
        guard let object = value as? [String: Any], let used = number(object["used_percent"]) else { return }
        let seconds = number(object["limit_window_seconds"]).map { Int($0) } ?? 0
        let kind: QuotaKind = seconds >= 86_400 ? .weekly : .fiveHour
        lines.append(QuotaLine(
            id: "\(id)-\(seconds)",
            kind: kind,
            remainingPercent: remaining(used: used),
            resetsAt: date(object["reset_at"])
        ))
    }

    private static func remaining(used: Double) -> Double {
        min(100, max(0, 100 - used))
    }

    private static func money(_ value: Any?) -> (amount: String, unit: String?)? {
        guard let object = value as? [String: Any], let minor = number(object["amount_minor"]) else { return nil }
        let exponent = Int(number(object["exponent"]) ?? 2)
        let major = minor / pow(10, Double(exponent))
        return (String(format: "%.\(max(0, exponent))f", major), trimmed(object["currency"]))
    }
}

public enum APIAccountKeychain {
    private static let service = "local.contextweave.api-account"

    public static func load(id: UUID) throws -> String? {
        try copy(account: id.uuidString)
    }

    public static func save(_ key: String, id: UUID) throws {
        let account = id.uuidString
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        let data = Data(key.utf8)
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(added) }
        } else if updated != errSecSuccess {
            throw KeychainError(updated)
        }
    }

    public static func remove(id: UUID) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }

    private static func copy(account: String) throws -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError(status)
        }
        return value
    }
}

public enum AccountQuotaService {
    public static func claude(now: Date = Date(), interactive: Bool = true) async throws -> AccountQuota {
        guard let data = try ClaudeLoginKeychain.load(interactive: interactive) else { throw AccountQuotaError.missingCredential }
        let token = try claudeAccessToken(data, now: now)
        return try await AccountQuotaClient.claude(accessToken: token)
    }

    public static func codex(home: URL, now: Date = Date()) async throws -> AccountQuota {
        let data = try Data(contentsOf: home.appendingPathComponent("auth.json"))
        let session = try codexSession(data, now: now)
        return try await AccountQuotaClient.codex(accessToken: session.token, accountID: session.accountID)
    }

    public static func apiAccount(_ account: ManagedAPIAccount, apiKey: String) async throws -> AccountQuota {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AccountQuotaError.missingAPIKey }
        switch account.provider {
        case .deepseek: return try await AccountQuotaClient.deepSeek(apiKey: key)
        case .openrouter: return try await AccountQuotaClient.openRouter(apiKey: key)
        }
    }
}

enum AccountQuotaClient {
    static func claude(accessToken: String) async throws -> AccountQuota {
        let data = try await get(URL(string: "https://api.anthropic.com/api/oauth/usage")!, headers: [
            "Authorization": "Bearer \(accessToken)",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "claude-code/2.0.0"
        ])
        return try AccountQuotaParser.claudeUsage(data)
    }

    static func codex(accessToken: String, accountID: String, now: Date = Date()) async throws -> AccountQuota {
        let headers = [
            "Authorization": "Bearer \(accessToken)",
            "ChatGPT-Account-Id": accountID,
            "User-Agent": "codex-cli",
            "Accept": "application/json"
        ]
        let data = try await get(URL(string: "https://chatgpt.com/backend-api/wham/usage")!, headers: headers)
        var quota = try AccountQuotaParser.codexUsage(data)
        if let extra = try? await get(URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!, headers: headers),
           let line = AccountQuotaParser.codexResetCredits(extra, now: now) {
            quota.lines.append(line)
        }
        return quota
    }

    static func deepSeek(apiKey: String) async throws -> AccountQuota {
        let data = try await get(URL(string: "https://api.deepseek.com/user/balance")!, headers: ["Authorization": "Bearer \(apiKey)"])
        return try AccountQuotaParser.deepSeekBalance(data)
    }

    static func openRouter(apiKey: String) async throws -> AccountQuota {
        let data = try await get(URL(string: "https://openrouter.ai/api/v1/credits")!, headers: ["Authorization": "Bearer \(apiKey)"])
        return try AccountQuotaParser.openRouterCredits(data)
    }

    static func get(_ url: URL, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "GET"
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, http) = try await send(request)
        guard (200..<300).contains(http.statusCode) else { throw AccountQuotaError.httpStatus(http.statusCode) }
        return data
    }

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: .ephemeral, delegate: QuotaNoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountQuotaError.invalidResponse }
        return (data, http)
    }
}

enum ClaudeLoginKeychain {
    static func load(interactive: Bool) throws -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if !interactive { preventKeychainInteraction(&query) }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status) }
        return data
    }
}

func claudeAccessToken(_ data: Data, now: Date) throws -> String {
    guard let oauth = jsonObject(data)?["claudeAiOauth"] as? [String: Any], let token = trimmed(oauth["accessToken"]) else {
        throw AccountQuotaError.missingCredential
    }
    if let expires = number(oauth["expiresAt"]) {
        let date = expires > 1_000_000_000_000 ? Date(timeIntervalSince1970: expires / 1000) : Date(timeIntervalSince1970: expires)
        if date <= now { throw AccountQuotaError.loginExpired }
    }
    return token
}

struct CodexSession {
    var token: String
    var accountID: String
}

func codexSession(_ data: Data, now: Date) throws -> CodexSession {
    guard let tokens = jsonObject(data)?["tokens"] as? [String: Any],
          let token = trimmed(tokens["access_token"]),
          let accountID = trimmed(tokens["account_id"]) else {
        throw AccountQuotaError.missingCredential
    }
    if jwtExpired(token, now: now) { throw AccountQuotaError.loginExpired }
    return CodexSession(token: token, accountID: accountID)
}

final class QuotaNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

func jsonObject(_ data: Data) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

func trimmed(_ value: Any?) -> String? {
    guard let text = value as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

func number(_ value: Any?) -> Double? {
    if let number = value as? NSNumber { return number.doubleValue }
    if let text = value as? String { return Double(text) }
    return nil
}

func date(_ value: Any?) -> Date? {
    if let number = number(value) {
        if number > 1_000_000_000_000 { return Date(timeIntervalSince1970: number / 1000) }
        if number > 1_000_000_000 { return Date(timeIntervalSince1970: number) }
        return nil
    }
    guard let text = value as? String else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let parsed = fractional.date(from: text) { return parsed }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: text)
}

private func jwtPayload(_ token: String) -> [String: Any]? {
    let parts = token.split(separator: ".")
    guard parts.count >= 2 else { return nil }
    var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    guard let data = Data(base64Encoded: base64) else { return nil }
    return jsonObject(data)
}

private func jwtExpired(_ token: String, now: Date) -> Bool {
    guard let exp = number(jwtPayload(token)?["exp"]) else { return false }
    return Date(timeIntervalSince1970: exp) <= now
}

private func joined(_ parts: [String?]) -> String {
    parts.compactMap { $0 }.joined(separator: " · ")
}
