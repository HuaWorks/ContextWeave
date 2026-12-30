import XCTest
@testable import ContextWeaveCore

final class ModelProviderTests: XCTestCase {
    func testEndpointKeychainScopeAndStableAccount() throws {
        let endpoint = ModelProviderEndpoint(format: .anthropic, baseURL: "https://example.invalid")
        XCTAssertEqual(endpoint.credentialID(providerID: "p1"), "endpoint-790439339f89d46204b168963177758ef83a38029539fb53be2c392461fe3ee1")
        let provider = ModelProvider(id: "p1", endpoints: [endpoint])
        let other = ModelProviderEndpoint(format: .openAIChat, baseURL: endpoint.baseURL)
        XCTAssertFalse(try ModelProviderKeychain.contains(provider: provider, endpoint: other))
        XCTAssertNil(try ModelProviderKeychain.load(provider: provider, endpoint: other, interactive: false))
    }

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

    func testModelProviderFormatRawValues() {
        XCTAssertEqual(ModelProviderFormat.openAIChat.rawValue, "openai")
        XCTAssertEqual(ModelProviderFormat.openAIResponses.rawValue, "openai-responses")
        XCTAssertEqual(ModelProviderFormat.geminiNative.rawValue, "gemini")
        XCTAssertEqual(Set(ModelProviderFormat.allCases), [.anthropic, .openAIChat, .openAIResponses, .geminiNative])
    }

    func testLiveConfigFormatCompatibility() {
        XCTAssertTrue(AgentLiveConfig.supportsFormat(.anthropic, for: "claude"))
        XCTAssertFalse(AgentLiveConfig.supportsFormat(.openAIChat, for: "claude"))

        // Codex 0.177+ only accepts wire_api = "responses".
        XCTAssertFalse(AgentLiveConfig.supportsFormat(.openAIChat, for: "codex"))
        XCTAssertTrue(AgentLiveConfig.supportsFormat(.openAIResponses, for: "codex"))
        XCTAssertFalse(AgentLiveConfig.supportsFormat(.anthropic, for: "codex"))

        XCTAssertTrue(AgentLiveConfig.supportsFormat(.geminiNative, for: "gemini"))
        XCTAssertFalse(AgentLiveConfig.supportsFormat(.openAIChat, for: "gemini"))

        XCTAssertTrue(AgentLiveConfig.supportsFormat(.openAIChat, for: "antigravity"))
        XCTAssertTrue(AgentLiveConfig.supportsFormat(.geminiNative, for: "antigravity"))
        XCTAssertFalse(AgentLiveConfig.supportsFormat(.anthropic, for: "antigravity"))
        XCTAssertFalse(AgentLiveConfig.supportsFormat(.openAIResponses, for: "antigravity"))

        XCTAssertTrue(AgentLiveConfig.supportsFormat(.anthropic, for: "dsh"))
        XCTAssertTrue(AgentLiveConfig.supportsFormat(.openAIResponses, for: "dsh"))
        XCTAssertTrue(AgentLiveConfig.supportsFormat(.geminiNative, for: "openclaw"))
        XCTAssertTrue(AgentLiveConfig.supportsFormat(.anthropic, for: "opencode"))
    }

    func testModelListEndpointAndParsing() throws {
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://api.example.com/v1", format: .openAIChat)?.absoluteString, "https://api.example.com/v1/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://api.example.com/", format: .openAIChat)?.absoluteString, "https://api.example.com/v1/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://api.anthropic.com", format: .anthropic)?.absoluteString, "https://api.anthropic.com/v1/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://generativelanguage.googleapis.com", format: .geminiNative)?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://generativelanguage.googleapis.com/v1beta", format: .geminiNative)?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models")
        XCTAssertNil(ModelProviderModelList.endpoint(baseURL: "  ", format: .anthropic))
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", format: .openAIChat)?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/openai/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://open.bigmodel.cn/api/paas/v4", format: .openAIChat)?.absoluteString, "https://open.bigmodel.cn/api/paas/v4/models")
        XCTAssertEqual(ModelProviderModelList.endpoint(baseURL: "https://api.kimi.com/coding/v1", format: .openAIResponses)?.absoluteString, "https://api.kimi.com/coding/v1/models")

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

    func testMultiEndpointProviderRoundTripAndLegacyMigration() throws {
        let provider = ModelProvider(
            id: "p1",
            name: "DeepSeek",
            endpoints: [
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.deepseek.com/anthropic"),
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.deepseek.com/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.deepseek.com/v1")
            ],
            modelMappings: [
                ModelMapping(from: "gpt-5", to: "deepseek-chat"),
                ModelMapping(from: "claude-sonnet-4", to: "deepseek-chat"),
                ModelMapping(from: "gpt-5-mini", to: "deepseek-reasoner")
            ]
        )
        let data = try JSONEncoder().encode(provider)
        let decoded = try JSONDecoder().decode(ModelProvider.self, from: data)
        XCTAssertEqual(decoded, provider)
        XCTAssertEqual(decoded.endpoints.map(\.format), [.anthropic, .openAIResponses, .openAIChat])
        XCTAssertEqual(decoded.modelTargets, ["deepseek-chat", "deepseek-reasoner"])
        XCTAssertEqual(decoded.defaultModel, "deepseek-chat")
        XCTAssertEqual(decoded.compatibleFormats(for: "claude"), [.anthropic])
        XCTAssertEqual(decoded.compatibleFormats(for: "codex"), [.openAIResponses])
        XCTAssertEqual(decoded.compatibleFormats(for: "antigravity"), [.openAIChat])
        XCTAssertEqual(decoded.compatibleFormats(for: "dsh"), [.anthropic, .openAIResponses, .openAIChat])
        XCTAssertTrue(decoded.isCompatible(with: "claude"))
        XCTAssertTrue(decoded.isCompatible(with: "codex"))

        let selection = AgentModelSelection(providerID: "p1", format: .openAIChat, model: "deepseek-reasoner")
        XCTAssertEqual(decoded.resolvedModel(for: selection), "deepseek-reasoner")
        XCTAssertEqual(
            decoded.resolvedModel(for: AgentModelSelection(providerID: "p1", format: .openAIChat, model: "gone")),
            "deepseek-chat"
        )

        // Settings files from before multi-endpoint profiles decode as one endpoint.
        let legacy = Data(#"{"id":"p1","name":"DeepSeek","baseURL":"https://api.deepseek.com/v1","format":"openai","modelMappings":[]}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(ModelProvider.self, from: legacy)
        XCTAssertEqual(legacyDecoded.endpoints, [ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.deepseek.com/v1")])
    }

    func testAgentSelectionMigrationAndLegacySettingsDecode() throws {
        let provider = ModelProvider(
            id: "p1",
            name: "Multi",
            endpoints: [
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.example.com/anthropic"),
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.example.com/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.example.com/v1")
            ],
            modelMappings: [ModelMapping(from: "gpt-5", to: "multi-chat")]
        )

        var settings = AppSettings(modelProviders: [provider])
        settings.setAgentSelection(AgentModelSelection(providerID: "p1", format: .anthropic, model: "multi-chat"), for: "claude")
        XCTAssertEqual(settings.agentProviderSelections["claude"], "p1")
        XCTAssertEqual(settings.agentModelSelections["claude"]?.format, .anthropic)
        XCTAssertEqual(settings.agentSelections(usingProviderID: "p1").keys.sorted(), ["claude"])

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded.agentModelSelections, settings.agentModelSelections)
        XCTAssertEqual(decoded.agentProviderSelections, ["claude": "p1"])

        // Old files only have agentProviderSelections; migration picks a
        // compatible endpoint per agent and stores the default model.
        let legacy = Data(#"""
        {
            "modelProviders":[{"id":"p1","name":"Multi","endpoints":[
                {"format":"anthropic","baseURL":"https://api.example.com/anthropic"},
                {"format":"openai-responses","baseURL":"https://api.example.com/v1"},
                {"format":"openai","baseURL":"https://api.example.com/v1"}
            ],"modelMappings":[{"from":"gpt-5","to":"multi-chat"}]}],
            "agentProviderSelections":{"claude":"p1","codex":"p1"}
        }
        """#.utf8)
        var migrated = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertEqual(migrated.agentModelSelections["claude"]?.format, .anthropic)
        XCTAssertEqual(migrated.agentModelSelections["codex"]?.format, .openAIResponses)
        XCTAssertEqual(migrated.agentModelSelections["codex"]?.model, "multi-chat")
        XCTAssertEqual(migrated.agentProviderSelections, ["claude": "p1", "codex": "p1"])
        XCTAssertEqual(migrated.agentSelection(for: "claude")?.providerID, "p1")

        migrated.setAgentSelection(nil, for: "codex")
        XCTAssertNil(migrated.agentProviderSelections["codex"])
        XCTAssertNil(migrated.agentModelSelections["codex"])
    }

    func testProviderPresetsAreWellFormed() throws {
        let presets = ModelProviderPresets.all
        XCTAssertGreaterThanOrEqual(presets.count, 12)
        XCTAssertEqual(Set(presets.map(\.id)).count, presets.count)
        XCTAssertEqual(Set(presets.map(\.name)).count, presets.count)
        for preset in presets {
            XCTAssertFalse(preset.name.isEmpty)
            let formats = preset.endpoints.map(\.format)
            XCTAssertEqual(Set(formats).count, formats.count, "\(preset.id) has duplicate formats")
            for endpoint in preset.endpoints {
                let components = URLComponents(string: endpoint.baseURL)
                XCTAssertTrue(["http", "https"].contains(components?.scheme ?? ""), "\(preset.id) has an invalid endpoint")
                XCTAssertNotNil(components?.host)
            }
            XCTAssertEqual(Set(preset.modelMappings.compactMap { $0.trimmedTo.isEmpty ? nil : $0.trimmedTo }).count,
                           preset.modelMappings.filter { !$0.trimmedTo.isEmpty }.count,
                           "\(preset.id) has duplicate model targets")
        }
        let deepseek = try XCTUnwrap(ModelProviderPresets.preset(id: "deepseek"))
        XCTAssertEqual(Set(deepseek.endpoints.map(\.format)), [.anthropic, .openAIChat, .openAIResponses])
        XCTAssertEqual(deepseek.modelMappings.first?.to, "deepseek-flash")
        XCTAssertEqual(ModelProviderPresets.preset(id: "ollama")?.suggestedKey, "ollama")
        let google = try XCTUnwrap(ModelProviderPresets.preset(id: "google"))
        XCTAssertEqual(Set(google.endpoints.map(\.format)), [.geminiNative, .openAIChat])
    }
}
