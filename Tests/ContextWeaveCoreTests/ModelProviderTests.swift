import XCTest
@testable import ContextWeaveCore

final class ModelProviderTests: XCTestCase {
    func testModelProviderCodableRoundTripAndDefaultModel() throws {
        let provider = ModelProvider(
            id: "p1",
            name: "DeepSeek",
            baseURL: "https://api.deepseek.com/anthropic",
            format: .anthropic,
            modelMappings: [
                ModelMapping(from: "  ", to: "  "),
                ModelMapping(from: "claude-sonnet-4-5", to: "deepseek-chat"),
                ModelMapping(from: "claude-haiku-4-5", to: "deepseek-chat")
            ]
        )
        let data = try JSONEncoder().encode(provider)
        let decoded = try JSONDecoder().decode(ModelProvider.self, from: data)
        XCTAssertEqual(decoded, provider)
        XCTAssertEqual(decoded.defaultModel, "deepseek-chat")
        XCTAssertNil(ModelProvider().defaultModel)
    }

    func testClaudeProviderMappingSetsAndRestoresModel() throws {
        let original = Data(#"{"hooks":{"a":1},"env":{"ANTHROPIC_API_KEY":"old"}}"#.utf8)
        let updated = try ClaudeProviderSettings.applying(
            original,
            kind: .custom,
            baseURL: "https://api.example.com/anthropic",
            apiKey: "secret",
            model: "kimi-k2",
            previousModel: nil
        )
        let env = ((try JSONSerialization.jsonObject(with: updated)) as? [String: Any])?["env"] as? [String: String]
        XCTAssertEqual(env?["ANTHROPIC_MODEL"], "kimi-k2")
        XCTAssertEqual(env?["ANTHROPIC_BASE_URL"], "https://api.example.com/anthropic")

        // Switching back to the official login removes the model we wrote.
        let builtin = try ClaudeProviderSettings.applying(updated, kind: .builtin, baseURL: "", apiKey: "", model: nil, previousModel: "kimi-k2")
        let builtinEnv = ((try JSONSerialization.jsonObject(with: builtin)) as? [String: Any])?["env"] as? [String: String]
        XCTAssertNil(builtinEnv?["ANTHROPIC_MODEL"])
        XCTAssertNil(builtinEnv?["ANTHROPIC_BASE_URL"])

        // A user-edited model that no longer matches what we wrote is kept.
        let custom = Data(#"{"env":{"ANTHROPIC_MODEL":"mine"}}"#.utf8)
        let untouched = try ClaudeProviderSettings.applying(custom, kind: .builtin, baseURL: "", apiKey: "", model: nil, previousModel: "kimi-k2")
        let untouchedEnv = ((try JSONSerialization.jsonObject(with: untouched)) as? [String: Any])?["env"] as? [String: String]
        XCTAssertEqual(untouchedEnv?["ANTHROPIC_MODEL"], "mine")
    }

    func testCodexProviderMappingWritesAndRestoresModel() throws {
        let original = """
        model = "gpt-6.1-sol"
        model_provider = "openai"

        [projects."/tmp"]
        trust_level = "trusted"
        """
        let routed = try AgentLiveConfig.codex(
            original,
            kind: .custom,
            baseURL: "https://api.example.com/v1",
            apiKey: "secret",
            model: "deepseek-chat",
            previousModel: nil
        )
        XCTAssertTrue(routed.hasPrefix("model = \"deepseek-chat\"\n"))
        XCTAssertTrue(routed.contains("model_provider = \"custom\""))
        XCTAssertTrue(routed.contains("trust_level = \"trusted\""))

        let restored = try AgentLiveConfig.codex(routed, kind: .builtin, baseURL: "", apiKey: "", model: nil, previousModel: "deepseek-chat")
        XCTAssertFalse(restored.contains("model = "))
        XCTAssertFalse(restored.contains("model_provider"))
        XCTAssertFalse(restored.contains("model_providers.custom"))
        XCTAssertTrue(restored.contains("trust_level = \"trusted\""))

        // Switching to a provider without a mapping drops our previous model but
        // keeps a model the user set themselves.
        let userModel = "model = \"mine\"\nmodel_provider = \"custom\"\n"
        let kept = try AgentLiveConfig.codex(userModel, kind: .builtin, baseURL: "", apiKey: "", model: nil, previousModel: "deepseek-chat")
        XCTAssertTrue(kept.contains("model = \"mine\""))
    }

    func testSettingsStoresModelProvidersAndSelections() throws {
        let provider = ModelProvider(
            id: "p1",
            name: "Kimi",
            baseURL: "https://api.moonshot.cn/v1",
            format: .openAIChat,
            modelMappings: [ModelMapping(from: "gpt-5", to: "kimi-k2")]
        )
        var settings = AppSettings()
        settings.modelProviders = [provider]
        settings.agentProviderSelections = ["codex": "p1"]
        let saved = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: saved)
        XCTAssertEqual(decoded.modelProviders, [provider])
        XCTAssertEqual(decoded.agentProviderSelections, ["codex": "p1"])

        // Older files without the new keys still decode with empty defaults.
        let legacy = Data(#"{"databasePath":"old.sqlite"}"#.utf8)
        let legacySettings = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertEqual(legacySettings.modelProviders, [])
        XCTAssertEqual(legacySettings.agentProviderSelections, [:])
    }

    func testOpenAIFormatsDriveCodexWireAPI() throws {
        let chat = try AgentLiveConfig.codex(
            "",
            kind: .custom,
            baseURL: "https://api.example.com/v1",
            apiKey: "secret",
            format: .openAIChat
        )
        XCTAssertTrue(chat.contains("wire_api = \"chat\""))
        let responses = try AgentLiveConfig.codex(
            "",
            kind: .custom,
            baseURL: "https://api.example.com/v1",
            apiKey: "secret",
            format: .openAIResponses
        )
        XCTAssertTrue(responses.contains("wire_api = \"responses\""))
        // Without an explicit format the legacy URL heuristic still applies.
        let legacy = try AgentLiveConfig.codex(
            "",
            kind: .custom,
            baseURL: "https://api.openai.com/v1",
            apiKey: "secret"
        )
        XCTAssertTrue(legacy.contains("wire_api = \"responses\""))
        // Chat Completions keeps its stored raw value; Responses is distinct.
        XCTAssertEqual(ModelProviderFormat.openAIChat.rawValue, "openai")
        XCTAssertEqual(ModelProviderFormat.openAIResponses.rawValue, "openai-responses")
        XCTAssertEqual(ModelProviderFormat.geminiNative.rawValue, "gemini")
        XCTAssertEqual(Set(ModelProviderFormat.allCases), [.anthropic, .openAIChat, .openAIResponses, .geminiNative])
    }

    func testGeminiNativeDrivesAntigravityWireProtocol() throws {
        let genai = try AgentLiveConfig.antigravity(nil, kind: .custom, baseURL: "https://api.example.com", apiKey: "secret", format: .geminiNative)
        let genaiGateway = ((try JSONSerialization.jsonObject(with: genai)) as? [String: Any])?["gateway"] as? [String: Any]
        XCTAssertEqual(genaiGateway?["wireProtocol"] as? String, "genai")
        XCTAssertEqual(genaiGateway?["customHeaders"] as? [String: String], ["x-goog-api-key": "secret"])

        let chat = try AgentLiveConfig.antigravity(nil, kind: .custom, baseURL: "https://api.example.com", apiKey: "secret", format: .openAIChat)
        let chatGateway = ((try JSONSerialization.jsonObject(with: chat)) as? [String: Any])?["gateway"] as? [String: Any]
        XCTAssertEqual(chatGateway?["wireProtocol"] as? String, "openai")
        XCTAssertNil(chatGateway?["customHeaders"])
    }

    func testModelListEndpointAndParsing() throws {
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://api.example.com/v1", format: .openAIChat)?.absoluteString, "https://api.example.com/v1/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://api.example.com/", format: .openAIChat)?.absoluteString, "https://api.example.com/v1/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://api.anthropic.com", format: .anthropic)?.absoluteString, "https://api.anthropic.com/v1/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://generativelanguage.googleapis.com", format: .geminiNative)?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://generativelanguage.googleapis.com/v1beta", format: .geminiNative)?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models")
        XCTAssertNil(ModelProviderModelList.endpoint(baseURL: "  ", format: .anthropic))

        let openai = Data(#"{"object":"list","data":[{"id":"deepseek-chat"},{"id":"deepseek-reasoner"},{"id":"deepseek-chat"}]}"#.utf8)
        XCTAssertEqual(ModelProviderModelList.models(from: openai), ["deepseek-chat", "deepseek-reasoner"])
        let gemini = Data(#"{"models":[{"name":"models/gemini-2.5-pro"},{"name":"models/gemini-2.5-flash"}]}"#.utf8)
        XCTAssertEqual(ModelProviderModelList.models(from: gemini), ["gemini-2.5-pro", "gemini-2.5-flash"])
        XCTAssertEqual(ModelProviderModelList.models(from: Data("not json".utf8)), [])
        XCTAssertEqual(ModelProvider(modelMappings: [ModelMapping(from: "", to: "deepseek-chat")]).defaultModel, "deepseek-chat")
    }

    func testOfficialProviderRoundTripAndLegacyCustomDecode() throws {
        let official = ModelProvider(
            id: "o1",
            name: "Claude Code",
            format: .anthropic,
            kind: .official,
            officialAgent: "claude"
        )
        let data = try JSONEncoder().encode(official)
        let decoded = try JSONDecoder().decode(ModelProvider.self, from: data)
        XCTAssertEqual(decoded, official)
        XCTAssertEqual(decoded.kind, .official)
        XCTAssertEqual(decoded.officialAgent, "claude")

        // Profiles saved before official entries existed decode as custom.
        let legacy = Data(#"{"id":"p1","name":"DeepSeek","baseURL":"https://api.deepseek.com/v1","format":"openai","modelMappings":[]}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(ModelProvider.self, from: legacy)
        XCTAssertEqual(decodedLegacy.kind, .custom)
        XCTAssertNil(decodedLegacy.officialAgent)
    }
}
