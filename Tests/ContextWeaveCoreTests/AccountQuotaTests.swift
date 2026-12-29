import XCTest
@testable import ContextWeaveCore

final class AccountQuotaTests: XCTestCase {
    func testClaudeLimitsPreferStructuredWindowsAndSkipMalformedEntries() throws {
        let json = """
        {"five_hour":{"utilization":90,"resets_at":"2026-01-01T00:00:00Z"},
         "limits":[
           "not-an-object",
           {"kind":"session","percent":36,"resets_at":"2026-11-30T12:00:00Z"},
           {"kind":"weekly_all","percent":10,"resets_at":"2026-12-07T00:00:00Z"},
           {"kind":"weekly_scoped","percent":4,"resets_at":null,"scope":{"model":{"display_name":"Fable"}}}
         ],
         "spend":{"balance":{"amount_minor":250,"currency":"USD","exponent":2}}}
        """.data(using: .utf8)!
        let quota = try AccountQuotaParser.claudeUsage(json)
        XCTAssertEqual(quota.lines.map(\.id), ["limit-1", "limit-2", "limit-3", "spend"])
        XCTAssertEqual(quota.lines[0].remainingPercent, 64)
        XCTAssertEqual(quota.lines[0].kind, .fiveHour)
        XCTAssertEqual(quota.lines[2].kind, .scopedWeekly)
        XCTAssertEqual(quota.lines[2].scopeName, "Fable")
        XCTAssertEqual(quota.lines[3].amount, "2.50")
        XCTAssertEqual(quota.lines[3].unit, "USD")
    }

    func testClaudeLegacyWindowsWhenLimitsAreAbsent() throws {
        let json = #"{"five_hour":{"utilization":12.5,"resets_at":"2026-11-30T08:00:00.000Z"},"seven_day":{"utilization":110}}"#.data(using: .utf8)!
        let quota = try AccountQuotaParser.claudeUsage(json)
        XCTAssertEqual(quota.lines[0].remainingPercent, 87.5)
        XCTAssertNotNil(quota.lines[0].resetsAt)
        XCTAssertEqual(quota.lines[1].remainingPercent, 0)
    }

    func testCodexWindowsAreIdentifiedByDurationAndCreditsStayACount() throws {
        let json = """
        {"plan_type":"plus","rate_limit":{
          "secondary_window":{"used_percent":20,"limit_window_seconds":604800,"reset_at":1767225600},
          "primary_window":{"used_percent":40,"limit_window_seconds":18000,"reset_at":1764547200}
        },"credits":{"has_credits":true,"unlimited":false,"balance":"123"}}
        """.data(using: .utf8)!
        let quota = try AccountQuotaParser.codexUsage(json)
        XCTAssertEqual(quota.plan, "plus")
        XCTAssertEqual(quota.lines[0].kind, .fiveHour)
        XCTAssertEqual(quota.lines[0].remainingPercent, 60)
        XCTAssertEqual(quota.lines[1].kind, .weekly)
        XCTAssertEqual(quota.lines[2].kind, .credits)
        XCTAssertEqual(quota.lines[2].amount, "123")
        XCTAssertEqual(quota.lines[2].unit, "credits")
    }

    func testBalanceParsers() throws {
        let deepseek = #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"10.50"}]}"#.data(using: .utf8)!
        let deepseekQuota = try AccountQuotaParser.deepSeekBalance(deepseek)
        XCTAssertEqual(deepseekQuota.lines[0].amount, "10.50")
        XCTAssertEqual(deepseekQuota.lines[0].unit, "CNY")

        let router = #"{"data":{"total_credits":10.5,"total_usage":1.25}}"#.data(using: .utf8)!
        let routerQuota = try AccountQuotaParser.openRouterCredits(router)
        XCTAssertEqual(routerQuota.lines[0].amount, "9.25")
        XCTAssertEqual(routerQuota.lines[0].unit, "USD")
        XCTAssertThrowsError(try AccountQuotaParser.openRouterCredits(Data("{}".utf8)))
    }

    func testLocalProfilesOmitSecrets() {
        let claude = """
        {"oauthAccount":{"emailAddress":"ada@example.com","displayName":"Ada","organizationName":"Lab","seatTier":"max","accountUuid":"abc"}}
        """.data(using: .utf8)!
        let profile = LocalAccountCatalog.claude(config: claude)
        XCTAssertEqual(profile.title, "Ada")
        XCTAssertEqual(profile.subtitle, "ada@example.com · Lab · max")
        XCTAssertTrue(profile.signedIn)
        XCTAssertTrue(profile.canQuery)

        let header = Data(#"{"alg":"none"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let payload = Data(#"{"email":"ada@example.com","exp":4102444800}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let token = "\(header).\(payload).signature"
        let auth = """
        {"auth_mode":"chatgpt","tokens":{"access_token":"\(token)","account_id":"acct","refresh_token":"refresh-secret"}}
        """.data(using: .utf8)!
        let codex = LocalAccountCatalog.codex(auth: auth, now: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(codex.title, "ada@example.com")
        XCTAssertTrue(codex.canQuery)
        XCTAssertFalse(codex.subtitle.contains(token))
        XCTAssertFalse(codex.title.contains("refresh-secret"))

        let expiredPayload = Data(#"{"email":"ada@example.com","exp":100}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        let expired = "\(header).\(expiredPayload).sig"
        let expiredAuth = #"{"tokens":{"access_token":"\#(expired)","account_id":"acct"}}"#.data(using: .utf8)!
        XCTAssertFalse(LocalAccountCatalog.codex(auth: expiredAuth, now: Date(timeIntervalSince1970: 1_700_000_000)).canQuery)
        XCTAssertFalse(LocalAccountCatalog.claude(config: Data("{}".utf8)).signedIn)

        let settings = #"{"env":{"ANTHROPIC_AUTH_TOKEN":"secret-key","ANTHROPIC_BASE_URL":"https://api.example.com/anthropic"}}"#.data(using: .utf8)!
        let apiKey = LocalAccountCatalog.claude(config: claude, settings: settings)
        XCTAssertTrue(apiKey.usesAPIKey)
        XCTAssertFalse(apiKey.canQuery)
        XCTAssertEqual(apiKey.subtitle, "api.example.com")
        XCTAssertFalse(apiKey.subtitle.contains("secret-key"))
    }

    func testExpiredClaudeTokenIsRejectedWithoutReturningIt() {
        let data = #"{"claudeAiOauth":{"accessToken":"secret-token","expiresAt":1000}}"#.data(using: .utf8)!
        XCTAssertThrowsError(try claudeAccessToken(data, now: Date(timeIntervalSince1970: 2_000))) { error in
            XCTAssertEqual(error as? AccountQuotaError, .loginExpired)
        }
    }

    func testProviderSecretsAreScopedAndFilesArePrivate() throws {
        let first = AgentProviderKeychain.account(agent: "codex", kind: .custom, endpoint: "https://first.example")
        XCTAssertNotEqual(first, AgentProviderKeychain.account(agent: "codex", kind: .custom, endpoint: "https://second.example"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config")
        for value in ["initial", "replacement"] {
            try AgentLiveConfig.writePrivate(Data(value.utf8), to: file)
            XCTAssertEqual(try Data(contentsOf: file), Data(value.utf8))
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        }
    }

    func testMalformedProviderFilesAreNotReplaced() {
        XCTAssertThrowsError(try AgentLiveConfig.geminiSettings(Data(#"{"security":"bad"}"#.utf8), kind: .builtin))
        XCTAssertThrowsError(try AgentLiveConfig.antigravity(Data("{".utf8), kind: .builtin, baseURL: "", apiKey: ""))
        XCTAssertThrowsError(try ClaudeProviderSettings.applying(Data("[]".utf8), kind: .builtin, baseURL: "", apiKey: ""))
    }

    func testCodexProviderSelectorStaysAboveProjectTables() throws {
        let table = "[profiles.local]\nmodel_provider = \"local\"\n"
        let result = try AgentLiveConfig.codex(table, kind: .custom, baseURL: "https://example.org", apiKey: "fixture")
        XCTAssertTrue(result.hasPrefix("model_provider = \"custom\"\n" + table))
    }

    func testLiveConfigWritesOnlyProviderFields() throws {
        let codex = """
        model = "gpt-6.1-sol"
        model_provider = "openai"

        [projects."/tmp"]
        trust_level = "trusted"
        """
        let routed = try AgentLiveConfig.codex(codex, kind: .deepseek, baseURL: "https://api.example.com/v1", apiKey: "secret")
        XCTAssertTrue(routed.contains("model = \"gpt-6.1-sol\""))
        XCTAssertTrue(routed.contains("trust_level = \"trusted\""))
        XCTAssertTrue(routed.contains("model_provider = \"custom\""))
        XCTAssertTrue(routed.contains("experimental_bearer_token = \"secret\""))
        XCTAssertFalse(routed.contains("model_provider = \"openai\""))
        let restored = try AgentLiveConfig.codex(routed, kind: .builtin, baseURL: "", apiKey: "")
        XCTAssertFalse(restored.contains("model_providers.custom"))
        XCTAssertFalse(restored.contains("model_provider"))
        XCTAssertTrue(restored.contains("trust_level = \"trusted\""))

        let env = try AgentLiveConfig.geminiEnv("# mine\nDEBUG=1\nGEMINI_API_KEY=old\n", kind: .openrouter, baseURL: "https://openrouter.ai/api/v1", apiKey: "secret")
        XCTAssertTrue(env.contains("# mine"))
        XCTAssertTrue(env.contains("DEBUG=1"))
        XCTAssertTrue(env.contains("GEMINI_API_KEY=secret"))
        XCTAssertFalse(env.contains("GEMINI_API_KEY=old"))

        let agy = try AgentLiveConfig.antigravity(Data("{\"mcpServers\":{}}".utf8), kind: .deepseek, baseURL: "https://api.example.com/v1", apiKey: "secret")
        let root = try JSONSerialization.jsonObject(with: agy) as? [String: Any]
        XCTAssertNotNil(root?["mcpServers"])
        let gateway = root?["gateway"] as? [String: Any]
        XCTAssertEqual(gateway?["url"] as? String, "https://api.example.com")
        XCTAssertEqual(gateway?["wireProtocol"] as? String, "openai")
    }

    func testClaudeProviderSettingsReplacesOnlyManagedEnvKeys() throws {
        let original = #"{"hooks":{"a":1},"env":{"ANTHROPIC_MODEL":"keep","ANTHROPIC_API_KEY":"old"}}"#.data(using: .utf8)!
        let updated = try ClaudeProviderSettings.applying(original, kind: .deepseek, baseURL: "https://api.example.com/anthropic", apiKey: "secret")
        let root = try JSONSerialization.jsonObject(with: updated) as? [String: Any]
        let env = root?["env"] as? [String: String]
        XCTAssertEqual(env?["ANTHROPIC_MODEL"], "keep")
        XCTAssertEqual(env?["ANTHROPIC_BASE_URL"], "https://api.example.com/anthropic")
        XCTAssertEqual(env?["ANTHROPIC_AUTH_TOKEN"], "secret")
        XCTAssertNil(env?["ANTHROPIC_API_KEY"])
        XCTAssertEqual(root?["hooks"] as? [String: Int], ["a": 1])

        let cleared = try ClaudeProviderSettings.applying(updated, kind: .builtin, baseURL: "", apiKey: "")
        let clearedEnv = (try JSONSerialization.jsonObject(with: cleared) as? [String: Any])?["env"] as? [String: String]
        XCTAssertEqual(clearedEnv, ["ANTHROPIC_MODEL": "keep"])
    }

    func testOfficialQuotaParsers() throws {
        let gemini = try AccountQuotaParser.geminiQuota(
            load: Data(#"{"currentTier":{"name":"Gemini Code Assist"}}"#.utf8),
            quota: Data(#"{"buckets":[{"modelId":"gemini-2.5-pro","remainingFraction":0.4,"resetTime":"2026-12-01T00:00:00Z"},{"modelId":"gemini-2.5-flash","remainingFraction":0.9}]}"#.utf8)
        )
        XCTAssertEqual(gemini.plan, "Gemini Code Assist")
        XCTAssertEqual(gemini.lines.map(\.scopeName), ["Pro", "Flash"])
        XCTAssertEqual(gemini.lines[0].remainingPercent ?? 0, 40, accuracy: 0.01)

        let agy = try AccountQuotaParser.antigravityUsage(Data(#"{"status":"SUCCESS","command":{"data":{"groups":[{"buckets":[{"id":"gemini-5h","remaining_fraction":0.25,"reset_time":"2026-12-01T00:00:00Z"},{"id":"unknown","remaining_fraction":1}]}]}}}"#.utf8))
        XCTAssertEqual(agy.lines.count, 1)
        XCTAssertEqual(agy.lines[0].kind, .fiveHour)
        XCTAssertEqual(agy.lines[0].remainingPercent ?? 0, 25, accuracy: 0.01)

        var payload = Data([0, 0, 0, 0, 7, 10, 5, 13])
        var bits = Float(25).bitPattern.littleEndian
        payload.append(contentsOf: withUnsafeBytes(of: &bits) { Array($0) })
        let grok = try AccountQuotaParser.grokBilling(payload, now: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(grok.lines[0].remainingPercent ?? 0, 75, accuracy: 0.01)

        let resets = AccountQuotaParser.codexResetCredits(Data(#"{"credits":[{"status":"available","expires_at":"2026-12-01T00:00:00Z"},{"status":"available","expires_at":"2020-01-01T00:00:00Z"},{"status":"used"}]}"#.utf8), now: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(resets?.amount, "1")
        XCTAssertEqual(BalanceService.detect(baseURL: "https://api.deepseek.com/anthropic"), .deepseek)
        XCTAssertNil(BalanceService.detect(baseURL: "https://relay.example.com/api.deepseek.com/v1"))
        XCTAssertEqual(BalanceService.detect(baseURL: "https://api.siliconflow.cn/v1"), .siliconFlow(china: true))
        XCTAssertNil(BalanceService.detect(baseURL: "https://token-plan-cn.xiaomimimo.com/anthropic"))

        let claude = LiveBalanceCredentialReader.claude(settings: Data(#"{"env":{"ANTHROPIC_AUTH_TOKEN":"secret","ANTHROPIC_BASE_URL":"https://api.deepseek.com/anthropic"}}"#.utf8))
        XCTAssertEqual(claude, LiveBalanceCredential(baseURL: "https://api.deepseek.com/anthropic", apiKey: "secret"))
        let codex = """
        model_provider = "custom"
        [model_providers.custom]
        base_url = "https://openrouter.ai/api/v1"
        experimental_bearer_token = "secret"
        """
        XCTAssertEqual(LiveBalanceCredentialReader.codex(config: codex)?.baseURL, "https://openrouter.ai/api/v1")
        XCTAssertNil(LiveBalanceCredentialReader.claude(settings: Data(#"{"env":{"ANTHROPIC_AUTH_TOKEN":"secret","ANTHROPIC_BASE_URL":"https://example.com"}}"#.utf8)))
    }

    func testSavedAccountsDefaultWhenOlderSettingsOmitThem() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.apiAccounts, [])
        let account = ManagedAPIAccount(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Work", provider: .deepseek)
        let encoded = try JSONEncoder().encode(AppSettings(apiAccounts: [account]))
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: encoded).apiAccounts, [account])
    }
}
