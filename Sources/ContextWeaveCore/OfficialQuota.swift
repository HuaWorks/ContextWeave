import Foundation

public enum BalanceService: Equatable, Sendable {
    case deepseek
    case openrouter
    case stepfun
    case siliconFlow(china: Bool)
    case novita
    case mimo
    case mimoTokenPlan(host: String)

    /// Matches the official balance host, not a lookalike buried in the path.
    public static func detect(baseURL: String) -> BalanceService? {
        guard let host = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else { return nil }
        switch host {
        case "api.deepseek.com", "eu.api.deepseek.com": return .deepseek
        case "openrouter.ai": return .openrouter
        case "api.stepfun.com", "api.stepfun.ai": return .stepfun
        case "api.siliconflow.cn": return .siliconFlow(china: true)
        case "api.siliconflow.com": return .siliconFlow(china: false)
        case "api.novita.ai": return .novita
        case "api.xiaomimimo.com": return .mimo
        case "token-plan-cn.xiaomimimo.com",
             "token-plan-sgp.xiaomimimo.com",
             "token-plan-ams.xiaomimimo.com":
            return .mimoTokenPlan(host: host)
        default: return nil
        }
    }
}

public struct LiveBalanceCredential: Equatable, Sendable {
    public var baseURL: String
    public var apiKey: String

    public init(baseURL: String, apiKey: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
    }
}

public enum LiveBalanceCredentialReader {
    public static func claude(settings: Data?) -> LiveBalanceCredential? {
        guard let env = settings.flatMap({ jsonObject($0)?["env"] as? [String: Any] }) else { return nil }
        return pair(url: trimmed(env["ANTHROPIC_BASE_URL"]), key: trimmed(env["ANTHROPIC_AUTH_TOKEN"]) ?? trimmed(env["ANTHROPIC_API_KEY"]))
    }

    public static func codex(config: String) -> LiveBalanceCredential? {
        var url: String?
        var key: String?
        var inside = false
        for raw in config.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inside = line == "[model_providers.custom]"
                continue
            }
            guard inside, !line.hasPrefix("#"), let separator = line.firstIndex(of: "=") else { continue }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = tomlString(line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces))
            if name == "base_url" { url = value }
            if name == "experimental_bearer_token" { key = value }
        }
        return pair(url: url, key: key)
    }

    public static func gemini(env: String) -> LiveBalanceCredential? {
        var url: String?
        var key: String?
        for raw in env.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let separator = line.firstIndex(of: "=") else { continue }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if name == "GOOGLE_GEMINI_BASE_URL" { url = value }
            if name == "GEMINI_API_KEY" { key = value }
        }
        return pair(url: url, key: key)
    }

    public static func antigravity(config: Data?) -> LiveBalanceCredential? {
        guard let gateway = config.flatMap({ jsonObject($0)?["gateway"] as? [String: Any] }),
              gateway["enabled"] as? Bool == true else { return nil }
        return pair(url: trimmed(gateway["url"]), key: trimmed(gateway["apiKey"]))
    }

    private static func pair(url: String?, key: String?) -> LiveBalanceCredential? {
        guard let url, let key, BalanceService.detect(baseURL: url) != nil else { return nil }
        return LiveBalanceCredential(baseURL: url, apiKey: key)
    }

    private static func tomlString(_ raw: String) -> String {
        guard raw.count >= 2, raw.hasPrefix("\""), raw.hasSuffix("\"") else { return raw }
        var result = ""
        var escaped = false
        for character in raw.dropFirst().dropLast() {
            if escaped {
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        return result
    }
}

public enum OfficialQuota {
    public static func gemini(now: Date = Date()) async throws -> AccountQuota {
        let credentials = try GeminiLogin.load(now: now)
        let token = try await geminiToken(credentials)
        return try await geminiQuota(accessToken: token)
    }

    public static func grok(home: URL, now: Date = Date()) async throws -> AccountQuota {
        let data = try Data(contentsOf: home.appendingPathComponent("auth.json"))
        let token = try GrokLogin.token(data, now: now)
        return try await grokQuota(accessToken: token, now: now)
    }

    public static func antigravity(executable: String, config: Data?) async throws -> AccountQuota {
        if AntigravityGateway.enabled(config) { throw AccountQuotaError.missingCredential }
        guard executable.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: executable) else {
            throw AccountQuotaError.missingCredential
        }
        let output = try await run(executable: executable, arguments: ["--print", "/usage", "--output-format", "json"], timeout: 30) {
            $0.removeValue(forKey: "GEMINI_API_KEY")
            $0.removeValue(forKey: "GOOGLE_GEMINI_BASE_URL")
        }
        return try AccountQuotaParser.antigravityUsage(output)
    }

    public static func balance(baseURL: String, apiKey: String) async throws -> AccountQuota {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let service = BalanceService.detect(baseURL: baseURL) else { throw AccountQuotaError.missingAPIKey }
        let headers = ["Authorization": "Bearer \(key)", "Accept": "application/json"]
        switch service {
        case .deepseek:
            return try AccountQuotaParser.deepSeekBalance(try await AccountQuotaClient.get(URL(string: "https://api.deepseek.com/user/balance")!, headers: headers))
        case .openrouter:
            return try AccountQuotaParser.openRouterCredits(try await AccountQuotaClient.get(URL(string: "https://openrouter.ai/api/v1/credits")!, headers: headers))
        case .stepfun:
            return try AccountQuotaParser.stepFunBalance(try await AccountQuotaClient.get(URL(string: "https://api.stepfun.com/v1/accounts")!, headers: headers))
        case .siliconFlow(let china):
            let host = china ? "api.siliconflow.cn" : "api.siliconflow.com"
            return try AccountQuotaParser.siliconFlowBalance(try await AccountQuotaClient.get(URL(string: "https://\(host)/v1/user/info")!, headers: headers), china: china)
        case .novita:
            return try AccountQuotaParser.novitaBalance(try await AccountQuotaClient.get(URL(string: "https://api.novita.ai/v3/user/balance")!, headers: headers))
        case .mimo:
            return try AccountQuotaParser.mimoBalance(try await AccountQuotaClient.get(URL(string: "https://api.xiaomimimo.com/v1/platform/balance")!, headers: headers))
        case .mimoTokenPlan(let host):
            return try AccountQuotaParser.mimoTokenPlan(try await AccountQuotaClient.get(URL(string: "https://\(host)/v1/platform/token_plan")!, headers: headers))
        }
    }
}

enum GeminiLogin {
    struct Credentials {
        var accessToken: String
        var refreshToken: String?
        var expired: Bool
    }

    static func load(now: Date = Date()) throws -> Credentials {
        if let json = keychainJSON(), let credentials = parse(json, now: now) { return credentials }
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/oauth_creds.json")
        if let data = try? Data(contentsOf: file), let credentials = parse(String(decoding: data, as: UTF8.self), now: now) {
            return credentials
        }
        throw AccountQuotaError.missingCredential
    }

    static func parse(_ text: String, now: Date) -> Credentials? {
        guard let data = text.data(using: .utf8), let root = jsonObject(data) else { return nil }
        let token = root["token"] as? [String: Any] ?? root
        guard let access = trimmed(token["accessToken"]) ?? trimmed(token["access_token"]) else { return nil }
        let refresh = trimmed(token["refreshToken"]) ?? trimmed(token["refresh_token"])
        let expiry = number(token["expiresAt"]) ?? number(token["expiry_date"])
        let expired = expiry.map { Date(timeIntervalSince1970: $0 > 1_000_000_000_000 ? $0 / 1000 : $0) <= now } ?? false
        return Credentials(accessToken: access, refreshToken: refresh, expired: expired)
    }

    private static func keychainJSON() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "gemini-cli-oauth", "-a", "main-account", "-w"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }
}

enum GrokLogin {
    static func token(_ data: Data, now: Date) throws -> String {
        guard let root = jsonObject(data) else { throw AccountQuotaError.invalidResponse }
        let entry = preferred(root)
        guard let token = entry.flatMap({ trimmed($0["key"]) }) else { throw AccountQuotaError.missingCredential }
        if let expiry = entry.flatMap({ date($0["expires_at"]) }), expiry <= now,
           trimmed(entry?["refresh_token"]) == nil {
            throw AccountQuotaError.loginExpired
        }
        return token
    }

    private static func preferred(_ root: [String: Any]) -> [String: Any]? {
        var oidc: [String: Any]?
        var legacy: [String: Any]?
        for (scope, value) in root {
            guard let entry = value as? [String: Any], trimmed(entry["key"]) != nil else { continue }
            if scope.hasPrefix("https://auth.x.ai::") { oidc = entry }
            else if scope == "https://accounts.x.ai/sign-in" || scope.contains("/sign-in") { legacy = entry }
        }
        return oidc ?? legacy
    }
}

enum AntigravityGateway {
    static func enabled(_ data: Data?) -> Bool {
        guard let gateway = data.flatMap(jsonObject)?["gateway"] as? [String: Any] else { return false }
        return gateway["enabled"] as? Bool == true
    }
}

extension AccountQuotaParser {
    public static func grokBilling(_ data: Data, now: Date) throws -> AccountQuota {
        let frames = grpcFrames(data)
        let payloads = frames.filter { !$0.trailer }.map(\.body)
        let messages = payloads.isEmpty && looksLikeProtobuf(data) ? [data] : payloads
        guard !messages.isEmpty else { throw AccountQuotaError.invalidResponse }
        var floats: [(path: [UInt64], value: Float, order: Int)] = []
        var varints: [(path: [UInt64], value: UInt64)] = []
        for message in messages {
            _ = scanProtobuf(message, depth: 0, path: [], order: 0, floats: &floats, varints: &varints)
        }
        let percent = floats
            .filter { $0.path.last == 1 && $0.value.isFinite && (0...100).contains(Double($0.value)) }
            .min { lhs, rhs in lhs.path.count == rhs.path.count ? lhs.order < rhs.order : lhs.path.count < rhs.path.count }?
            .value
        let nowSeconds = Int64(now.timeIntervalSince1970)
        let resets = varints.compactMap { item -> (path: [UInt64], time: Int64)? in
            let time = Int64(item.value)
            guard (1_700_000_000...2_100_000_000).contains(time), time > nowSeconds else { return nil }
            return (item.path, time)
        }
        let reset = resets.first { $0.path == [1, 5, 1] }?.time ?? resets.map(\.time).min()
        let period = varints.contains { $0.path.starts(with: [1, 6]) || ($0.path == [1, 8, 1] && ($0.value == 1 || $0.value == 2)) }
        let used = percent.map(Double.init) ?? (reset != nil && period && floats.isEmpty ? 0 : nil)
        guard let used else { throw AccountQuotaError.invalidResponse }
        let remaining = min(100, max(0, 100 - used))
        let kind: QuotaKind = reset.map { $0 - nowSeconds >= 86_400 } == true ? .weekly : .fiveHour
        return AccountQuota(lines: [QuotaLine(id: "grok", kind: kind, remainingPercent: remaining, resetsAt: reset.map { Date(timeIntervalSince1970: TimeInterval($0)) })])
    }
}

private struct GRPCFrame {
    var trailer: Bool
    var body: Data
}

private func geminiToken(_ credentials: GeminiLogin.Credentials) async throws -> String {
    if !credentials.expired { return credentials.accessToken }
    if let refresh = credentials.refreshToken, let refreshed = try? await refreshGemini(refresh) { return refreshed }
    return credentials.accessToken
}

private func refreshGemini(_ refreshToken: String) async throws -> String {
    let environment = ProcessInfo.processInfo.environment
    guard let clientID = environment["GEMINI_OAUTH_CLIENT_ID"], !clientID.isEmpty,
          let clientSecret = environment["GEMINI_OAUTH_CLIENT_SECRET"], !clientSecret.isEmpty else {
        throw AccountQuotaError.loginExpired
    }
    var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    let fields = [
        "client_id": clientID,
        "client_secret": clientSecret,
        "refresh_token": refreshToken,
        "grant_type": "refresh_token"
    ]
    request.httpBody = fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }.joined(separator: "&").data(using: .utf8)
    let (data, http) = try await AccountQuotaClient.send(request)
    guard (200..<300).contains(http.statusCode), let token = trimmed(jsonObject(data)?["access_token"]) else {
        throw AccountQuotaError.loginExpired
    }
    return token
}

private func geminiQuota(accessToken: String) async throws -> AccountQuota {
    let headers = ["Authorization": "Bearer \(accessToken)", "Content-Type": "application/json"]
    let loadBody = #"{"metadata":{"ideType":"GEMINI_CLI","pluginType":"GEMINI"}}"#.data(using: .utf8)!
    let load = try await post(URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!, headers: headers, body: loadBody)
    var quotaBody: [String: Any] = [:]
    if let project = jsonObject(load)?["cloudaicompanionProject"], let identifier = projectIdentifier(project) {
        quotaBody["project"] = identifier
    }
    let quota = try await post(URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!, headers: headers, body: try JSONSerialization.data(withJSONObject: quotaBody))
    return try AccountQuotaParser.geminiQuota(load: load, quota: quota)
}

private func projectIdentifier(_ value: Any) -> String? {
    if let text = trimmed(value) { return text }
    guard let object = value as? [String: Any] else { return nil }
    return trimmed(object["id"]) ?? trimmed(object["projectId"])
}

private func grokQuota(accessToken: String, now: Date) async throws -> AccountQuota {
    var request = URLRequest(url: URL(string: "https://grok.com/grok_api_v2.GrokBuildBilling/GetGrokCreditsConfig")!, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.httpBody = Data(repeating: 0, count: 5)
    let headers = [
        "Authorization": "Bearer \(accessToken)",
        "Origin": "https://grok.com",
        "Referer": "https://grok.com/?_s=usage",
        "Accept": "*/*",
        "Content-Type": "application/grpc-web+proto",
        "x-grpc-web": "1",
        "x-user-agent": "connect-es/2.1.1"
    ]
    headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
    let (data, http) = try await AccountQuotaClient.send(request)
    if http.statusCode == 401 || http.statusCode == 403 { throw AccountQuotaError.loginExpired }
    guard (200..<300).contains(http.statusCode) else { throw AccountQuotaError.httpStatus(http.statusCode) }
    if let status = http.value(forHTTPHeaderField: "grpc-status"), status != "0" { throw AccountQuotaError.invalidResponse }
    var quota = try AccountQuotaParser.grokBilling(data, now: now)
    if let plan = try? await grokPlan(accessToken) { quota.plan = plan }
    return quota
}

private func grokPlan(_ accessToken: String) async throws -> String? {
    let data = try await AccountQuotaClient.get(URL(string: "https://cli-chat-proxy.grok.com/v1/settings")!, headers: [
        "Authorization": "Bearer \(accessToken)",
        "Accept": "application/json"
    ])
    let root = jsonObject(data)
    let settings = root?["settings"] as? [String: Any] ?? root
    return trimmed(settings?["subscription_tier_display"]) ?? trimmed(settings?["subscription_tier"])
}

private func post(_ url: URL, headers: [String: String], body: Data) async throws -> Data {
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.httpBody = body
    headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
    let (data, http) = try await AccountQuotaClient.send(request)
    if http.statusCode == 401 || http.statusCode == 403 { throw AccountQuotaError.loginExpired }
    guard (200..<300).contains(http.statusCode) else { throw AccountQuotaError.httpStatus(http.statusCode) }
    return data
}

private func run(executable: String, arguments: [String], timeout: TimeInterval, environment: (inout [String: String]) -> Void) async throws -> Data {
    var env = ProcessInfo.processInfo.environment
    environment(&env)
    let captured = env
    return try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = captured
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: AccountQuotaError.missingCredential)
                return
            }
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
            if process.isRunning {
                process.terminate()
                continuation.resume(throwing: AccountQuotaError.invalidResponse)
                return
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            guard process.terminationStatus == 0 else {
                continuation.resume(throwing: AccountQuotaError.invalidResponse)
                return
            }
            continuation.resume(returning: data)
        }
    }
}

private func grpcFrames(_ data: Data) -> [GRPCFrame] {
    var frames: [GRPCFrame] = []
    var index = 0
    let bytes = [UInt8](data)
    while index < bytes.count {
        guard index + 5 <= bytes.count else { return [] }
        let length = Int(UInt32(bytes[index + 1]) << 24 | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 8 | UInt32(bytes[index + 4]))
        let start = index + 5
        let end = start + length
        guard end <= bytes.count else { return [] }
        frames.append(GRPCFrame(trailer: bytes[index] & 0x80 != 0, body: Data(bytes[start..<end])))
        index = end
    }
    return frames
}

private func looksLikeProtobuf(_ data: Data) -> Bool {
    guard let first = data.first else { return false }
    let field = first >> 3
    let wire = first & 0x07
    return field > 0 && [0, 1, 2, 5].contains(wire)
}

private func scanProtobuf(_ data: Data, depth: Int, path: [UInt64], order: Int, floats: inout [(path: [UInt64], value: Float, order: Int)], varints: inout [(path: [UInt64], value: UInt64)]) -> Int {
    let bytes = [UInt8](data)
    var index = 0
    var next = order
    while index < bytes.count {
        let start = index
        guard let key = readVarint(bytes, &index), key != 0 else {
            index = min(bytes.count, start + 1)
            continue
        }
        let field = key >> 3
        let wire = key & 0x07
        let fieldPath = path + [field]
        switch wire {
        case 0:
            if let value = readVarint(bytes, &index) { varints.append((fieldPath, value)) }
            else { index = min(bytes.count, start + 1) }
        case 1:
            guard index + 8 <= bytes.count else { return next }
            index += 8
        case 2:
            guard let length = readVarint(bytes, &index), length <= UInt64(bytes.count - index) else {
                index = min(bytes.count, start + 1)
                continue
            }
            let end = index + Int(length)
            if depth < 4 {
                next = scanProtobuf(Data(bytes[index..<end]), depth: depth + 1, path: fieldPath, order: next, floats: &floats, varints: &varints)
            }
            index = end
        case 5:
            guard index + 4 <= bytes.count else { return next }
            let bits = UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
            floats.append((fieldPath, Float(bitPattern: bits), next))
            next += 1
            index += 4
        default:
            index = min(bytes.count, start + 1)
        }
    }
    return next
}

extension LocalAccountCatalog {
    public static func gemini(now: Date = Date()) -> LocalAccountSummary {
        guard (try? GeminiLogin.load(now: now)) != nil else {
            return LocalAccountSummary(id: "gemini", agent: "gemini", title: "Gemini", subtitle: "", signedIn: false, canQuery: false)
        }
        return LocalAccountSummary(id: "gemini", agent: "gemini", title: "Gemini", subtitle: "Gemini", signedIn: true, canQuery: true)
    }

    public static func grok(auth: Data?, now: Date = Date()) -> LocalAccountSummary {
        let signedIn = (try? auth.map { try GrokLogin.token($0, now: now) }) != nil
        return LocalAccountSummary(id: "grokbuild", agent: "grokbuild", title: "Grok", subtitle: signedIn ? "Grok" : "", signedIn: signedIn, canQuery: signedIn)
    }

    public static func antigravity(executable: String?, config: Data?) -> LocalAccountSummary {
        let ready = executable?.hasPrefix("/") == true
            && FileManager.default.isExecutableFile(atPath: executable ?? "")
            && !AntigravityGateway.enabled(config)
        return LocalAccountSummary(id: "antigravity", agent: "antigravity", title: "Antigravity", subtitle: ready ? "Antigravity" : "", signedIn: ready, canQuery: ready)
    }
}

private func readVarint(_ bytes: [UInt8], _ index: inout Int) -> UInt64? {
    var value: UInt64 = 0
    var shift: UInt64 = 0
    while index < bytes.count && shift < 64 {
        let byte = bytes[index]
        index += 1
        value |= UInt64(byte & 0x7F) << shift
        if byte & 0x80 == 0 { return value }
        shift += 7
    }
    return nil
}
