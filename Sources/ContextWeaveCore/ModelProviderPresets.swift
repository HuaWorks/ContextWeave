import Foundation

/// A ready-to-edit provider template. Applying one only fills the form; the
/// user can still change endpoints, model mappings, and credentials.
public struct ModelProviderPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let endpoints: [ModelProviderEndpoint]
    public let modelMappings: [ModelMapping]
    /// Placeholder credential for local services that do not check the key.
    public let suggestedKey: String?

    public init(
        id: String,
        name: String,
        endpoints: [ModelProviderEndpoint],
        modelMappings: [ModelMapping] = [],
        suggestedKey: String? = nil
    ) {
        self.id = id
        self.name = name
        self.endpoints = endpoints
        self.modelMappings = modelMappings
        self.suggestedKey = suggestedKey
    }
}

/// Common provider endpoints and models, ordered by how often they are used.
/// Everything here stays editable after a preset is applied.
public enum ModelProviderPresets {
    private static func targets(_ models: [String]) -> [ModelMapping] {
        models.map { ModelMapping(from: "", to: $0) }
    }

    public static let all: [ModelProviderPreset] = [
        ModelProviderPreset(
            id: "deepseek",
            name: "DeepSeek",
            endpoints: [
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.deepseek.com"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.deepseek.com"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.deepseek.com/anthropic")
            ],
            modelMappings: targets([
                "deepseek-flash",
                "deepseek-v4-pro"
            ])
        ),
        ModelProviderPreset(
            id: "openrouter",
            name: "OpenRouter",
            endpoints: [
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://openrouter.ai/api/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://openrouter.ai/api/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://openrouter.ai/api")
            ],
            modelMappings: targets([
                "anthropic/claude-sonnet-5.6",
                "openai/gpt-6.3-astra",
                "google/gemini-4-carbon",
                "deepseek/deepseek-v4.1-flash-1214"
            ])
        ),
        ModelProviderPreset(
            id: "anthropic",
            name: "Anthropic",
            endpoints: [
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.anthropic.com"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.anthropic.com/v1")
            ],
            modelMappings: targets([
                "claude-opus-5-6",
                "claude-sonnet-5-6",
                "claude-haiku-5-5"
            ])
        ),
        ModelProviderPreset(
            id: "openai",
            name: "OpenAI",
            endpoints: [
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.openai.com/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.openai.com/v1")
            ],
            modelMappings: targets([
                "gpt-6.3-astra",
                "gpt-6.2-sol",
                "gpt-6.1-terra",
                "gpt-6-luna"
            ])
        ),
        ModelProviderPreset(
            id: "google",
            name: "Google Gemini",
            endpoints: [
                ModelProviderEndpoint(format: .geminiNative, baseURL: "https://generativelanguage.googleapis.com"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://generativelanguage.googleapis.com/v1beta/openai")
            ],
            modelMappings: targets([
                "gemini-4-carbon",
                "gemini-4-neon",
                "gemini-3.8-flash",
                "gemini-3.1-pro-preview"
            ])
        ),
        ModelProviderPreset(
            id: "siliconflow-cn",
            name: "SiliconFlow (China)",
            endpoints: [
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.siliconflow.cn/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.siliconflow.cn")
            ],
            modelMappings: targets([
                "deepseek-ai/DeepSeek-V4.1-Flash",
                "deepseek-ai/DeepSeek-V4-Pro",
                "moonshotai/Kimi-K2.7-Code",
                "zai-org/GLM-5.3"
            ])
        ),
        ModelProviderPreset(
            id: "siliconflow-global",
            name: "SiliconFlow (Global)",
            endpoints: [
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.siliconflow.com/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.siliconflow.com")
            ],
            modelMappings: targets([
                "deepseek-ai/DeepSeek-V4.1-Flash",
                "deepseek-ai/DeepSeek-V4-Pro",
                "moonshotai/Kimi-K2.7-Code",
                "zai-org/GLM-5.3"
            ])
        ),
        ModelProviderPreset(
            id: "xiaomi-mimo",
            name: "Xiaomi MiMo",
            endpoints: [
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.xiaomimimo.com/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.xiaomimimo.com/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.xiaomimimo.com/anthropic")
            ],
            modelMappings: targets([
                "mimo-v2.6-pro",
                "mimo-v2.6-flash",
                "mimo-v2.6-pro-ultraspeed"
            ])
        ),
        ModelProviderPreset(
            id: "xiaomi-mimo-token-plan",
            name: "Xiaomi MiMo Token Plan",
            endpoints: [
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://token-plan-cn.xiaomimimo.com/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://token-plan-cn.xiaomimimo.com/anthropic")
            ],
            modelMappings: targets([
                "mimo-v2.6-pro",
                "mimo-v2.6-flash"
            ])
        ),
        ModelProviderPreset(
            id: "moonshot",
            name: "Moonshot / Kimi",
            endpoints: [
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.moonshot.cn/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.moonshot.cn/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.moonshot.cn/anthropic")
            ],
            modelMappings: targets([
                "kimi-k3.2-flash",
                "kimi-k3.1-pro",
                "kimi-k3"
            ])
        ),
        ModelProviderPreset(
            id: "kimi-code",
            name: "Kimi Code",
            endpoints: [
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://api.kimi.com/coding/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.kimi.com/coding/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.kimi.com/coding/")
            ],
            modelMappings: targets([
                "k3.2-flash",
                "k3.1-pro",
                "k3",
                "k3-256k"
            ])
        ),
        ModelProviderPreset(
            id: "zhipu",
            name: "Zhipu GLM",
            endpoints: [
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "https://open.bigmodel.cn/api/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://open.bigmodel.cn/api/paas/v4"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://open.bigmodel.cn/api/anthropic")
            ],
            modelMappings: targets([
                "glm-5.4",
                "glm-5.3",
                "glm-5.3-flash"
            ])
        ),
        ModelProviderPreset(
            id: "minimax",
            name: "MiniMax",
            endpoints: [
                ModelProviderEndpoint(format: .openAIChat, baseURL: "https://api.minimax.cn/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "https://api.minimax.cn/anthropic")
            ],
            modelMappings: targets([
                "MiniMax-M4",
                "MiniMax-M4-Highspeed",
                "MiniMax-M3.1-Flash"
            ])
        ),
        ModelProviderPreset(
            id: "ollama",
            name: "Ollama (Local)",
            endpoints: [
                ModelProviderEndpoint(format: .openAIResponses, baseURL: "http://localhost:11434/v1"),
                ModelProviderEndpoint(format: .openAIChat, baseURL: "http://localhost:11434/v1"),
                ModelProviderEndpoint(format: .anthropic, baseURL: "http://localhost:11434")
            ],
            suggestedKey: "ollama"
        )
    ]

    public static func preset(id: String) -> ModelProviderPreset? {
        all.first { $0.id == id }
    }
}
