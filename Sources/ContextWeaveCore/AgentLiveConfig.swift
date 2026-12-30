import Foundation

/// Wire-format compatibility used when choosing an endpoint for an agent.
///
/// ContextWeave no longer rewrites an agent's own configuration files, so this
/// type only answers which of a provider profile's endpoints an agent can
/// actually speak to.
public enum AgentLiveConfig {
    public static func supportsFormat(_ format: ModelProviderFormat, for agent: String) -> Bool {
        switch agent {
        case "claude":
            return format == .anthropic
        case "codex":
            // Codex CLI 0.177+ rejects `wire_api = "chat"` and only speaks the
            // Responses API, so Chat-Completions-only endpoints cannot serve it.
            return format == .openAIResponses
        case "gemini":
            return format == .geminiNative
        case "antigravity":
            // Antigravity's gateway speaks Gemini native or OpenAI Chat
            // Completions, not Anthropic or the Responses API.
            return format == .openAIChat || format == .geminiNative
        default:
            return true
        }
    }
}
