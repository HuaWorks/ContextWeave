import XCTest
@testable import ContextWeaveCore

final class ModelProviderEnablementTests: XCTestCase {
    private func deepSeek() -> ModelProvider {
        ModelProvider(
            id: "ds",
            name: "DeepSeek",
            endpoints: [
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.deepseek.com/anthropic"),
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.deepseek.com"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.deepseek.com")
            ],
            modelMappings: [ModelMapping(from: "", to: "deepseek-chat")]
        )
    }

    private func openAIOnly() -> ModelProvider {
        ModelProvider(
            id: "oai",
            name: "OpenAI",
            endpoints: [ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.openai.com/v1")]
        )
    }

    func testEnabledProvidersDefaultToAllCompatible() {
        let settings = AppSettings(modelProviders: [deepSeek(), openAIOnly()])
        // Claude Code speaks Anthropic only; OpenAI-only is not offered.
        XCTAssertEqual(settings.enabledProviderIDs(for: "claude"), ["ds"])
        // Codex 0.177+ only speaks the Responses API.
        XCTAssertEqual(settings.enabledProviderIDs(for: "codex"), ["ds", "oai"])
        // DSH can use every wire format its adapter knows.
        XCTAssertEqual(settings.enabledProviderIDs(for: "dsh"), ["ds", "oai"])
        // No provider exposes a Gemini endpoint.
        XCTAssertTrue(settings.enabledProviderIDs(for: "gemini").isEmpty)
    }

    func testTogglePersistsAndIsScopedPerAgent() throws {
        var settings = AppSettings(modelProviders: [deepSeek(), openAIOnly()])
        settings.setProviderEnabled("ds", false, for: "claude")
        XCTAssertTrue(settings.enabledProviderIDs(for: "claude").isEmpty)
        XCTAssertTrue(settings.enabledProviderIDs(for: "codex").contains("ds"))

        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.agentEnabledProviders["claude"], [])
        XCTAssertTrue(decoded.enabledProviderIDs(for: "claude").isEmpty)
        XCTAssertTrue(decoded.enabledProviderIDs(for: "codex").contains("ds"))

        settings.setProviderEnabled("ds", true, for: "claude")
        XCTAssertEqual(settings.enabledProviderIDs(for: "claude"), ["ds"])
    }

    func testExplicitListCannotEnableIncompatibleProvider() {
        var settings = AppSettings(modelProviders: [deepSeek(), openAIOnly()])
        settings.agentEnabledProviders["claude"] = ["oai", "ds"]
        XCTAssertEqual(settings.enabledProviderIDs(for: "claude"), ["ds"])
    }

    func testLegacySelectionMigratesIntoEnabledProviders() throws {
        let legacy = Data("""
        {
          "modelProviders": [
            {
              "id": "ds",
              "name": "DeepSeek",
              "endpoints": [
                {"format": "anthropic", "baseURL": "https://api.deepseek.com/anthropic"},
                {"format": "openai-responses", "baseURL": "https://api.deepseek.com"},
                {"format": "openai", "baseURL": "https://api.deepseek.com"}
              ],
              "modelMappings": [{"from": "", "to": "deepseek-chat"}]
            }
          ],
          "agentProviderSelections": {"claude": "ds"}
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertEqual(decoded.enabledProviderIDs(for: "claude"), ["ds"])
        // Agents without a legacy selection still fall back to the default.
        XCTAssertEqual(decoded.enabledProviderIDs(for: "codex"), ["ds"])
    }

    func testAnswerAgentSupportedFormats() {
        XCTAssertEqual(AnswerAgent.supportedFormats(for: "claude"), [.anthropic])
        XCTAssertEqual(AnswerAgent.supportedFormats(for: "codex"), [.openAIResponses])
        XCTAssertEqual(AnswerAgent.supportedFormats(for: "dsh"), ModelProviderFormat.allCases)
        XCTAssertTrue(AnswerAgent.supported.contains("dsh"))
        XCTAssertTrue(AnswerAgent.supports(format: .anthropic, for: "claude"))
        XCTAssertFalse(AnswerAgent.supports(format: .openAIChat, for: "claude"))
        XCTAssertFalse(AnswerAgent.supports(format: .openAIChat, for: "codex"))
        XCTAssertTrue(AnswerAgent.supports(format: .openAIResponses, for: "codex"))
        XCTAssertFalse(AnswerAgent.supports(format: .anthropic, for: "codex"))
    }

    func testClaudeAnswerArgumentsCarryPerInvocationProvider() throws {
        let route = AnswerProviderRoute(
            name: "DeepSeek",
            format: .anthropic,
            baseURL: "https://api.deepseek.com/anthropic",
            apiKey: "sk-test",
            model: "deepseek-chat"
        )
        let settings = try ClaudeAnswerSettingsFile.prepare(provider: route)
        let settingsPath = settings.url.path
        defer { settings.cleanup() }
        let attributes = try FileManager.default.attributesOfItem(atPath: settingsPath)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settings.url)) as? [String: Any]
        )
        let env = try XCTUnwrap(json["env"] as? [String: String])
        XCTAssertEqual(env["ANTHROPIC_BASE_URL"], "https://api.deepseek.com/anthropic")
        XCTAssertEqual(env["ANTHROPIC_AUTH_TOKEN"], "sk-test")

        // The key lives in the private file, never in the process arguments.
        XCTAssertNil(AnswerAgent.arguments(for: "claude", prompt: "Q", provider: route))
        let args = try XCTUnwrap(
            AnswerAgent.arguments(for: "claude", prompt: "为什么？", provider: route, claudeSettingsPath: settingsPath)
        )
        XCTAssertEqual(Array(args.prefix(4)), ["-p", "--output-format", "json", "--no-session-persistence"])
        XCTAssertEqual(args.last, "为什么？")
        let settingsIndex = try XCTUnwrap(args.firstIndex(of: "--settings"))
        XCTAssertEqual(args[settingsIndex + 1], settingsPath)
        XCTAssertFalse(args.contains { $0.contains("sk-test") })
        let modelIndex = try XCTUnwrap(args.firstIndex(of: "--model"))
        XCTAssertEqual(args[modelIndex + 1], "deepseek-chat")

        settings.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsPath))
    }

    func testCodexAnswerArgumentsCarryPerInvocationProvider() throws {
        let route = AnswerProviderRoute(
            name: "DeepSeek",
            format: .openAIResponses,
            baseURL: "https://api.deepseek.com",
            apiKey: "sk-\"test",
            model: "deepseek-chat"
        )
        let args = try XCTUnwrap(AnswerAgent.arguments(for: "codex", prompt: "Q", provider: route))
        XCTAssertEqual(Array(args.prefix(2)), ["exec", "--json"])
        XCTAssertTrue(args.contains("--ephemeral"))
        XCTAssertTrue(args.contains("model_provider=\"contextweave\""))
        XCTAssertTrue(args.contains("model_providers.contextweave.base_url=\"https://api.deepseek.com\""))
        XCTAssertTrue(args.contains("model_providers.contextweave.wire_api=\"responses\""))
        XCTAssertTrue(args.contains("model_providers.contextweave.env_key=\"CONTEXTWEAVE_CODEX_ANSWER_KEY\""))
        XCTAssertTrue(args.contains("model_providers.contextweave.requires_openai_auth=false"))
        XCTAssertFalse(args.joined(separator: "\n").contains("experimental_bearer_token"))
        XCTAssertFalse(args.contains { $0.contains("sk-") })
        let modelIndex = try XCTUnwrap(args.firstIndex(of: "--model"))
        XCTAssertEqual(args[modelIndex + 1], "deepseek-chat")
        XCTAssertEqual(args.last, "Q")

    }

    func testIncompatibleProviderFallsBackToNoArguments() {
        let anthropicRoute = AnswerProviderRoute(name: "A", format: .anthropic, baseURL: "https://a", apiKey: "k", model: "m")
        let chatRoute = AnswerProviderRoute(name: "B", format: .openAIChat, baseURL: "https://b", apiKey: "k", model: "m")
        XCTAssertNil(AnswerAgent.arguments(for: "codex", prompt: "Q", provider: anthropicRoute))
        XCTAssertNil(AnswerAgent.arguments(for: "codex", prompt: "Q", provider: chatRoute))
        XCTAssertNil(AnswerAgent.arguments(for: "claude", prompt: "Q", provider: chatRoute))
    }
}
