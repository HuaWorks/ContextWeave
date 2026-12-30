import Foundation

/// An isolated `DSH_HOME` for one direct-answer run.
///
/// DSH's headless profile always persists the Session it creates. Pointing it at
/// a throwaway home keeps that Session out of `~/.dsh/sessions` (so capture
/// never sees our answers as new sessions) and keeps the user's real DSH
/// profile, credentials and config untouched.
public struct DSHAnswerProfile {
    public let home: URL
    public let environment: [String: String]

    public static let apiKeyEnvironment = "CONTEXTWEAVE_DSH_ANSWER_KEY"

    /// Generates the headless profile skeleton, provider patch and credentials
    /// environment for `provider`.
    public static func prepare(provider: AnswerProviderRoute) throws -> DSHAnswerProfile {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("contextweave-dsh-answer-\(UUID().uuidString)", isDirectory: true)
        let profile = home.appendingPathComponent("profiles/headless", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
            try skeletonPackage.write(to: profile.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
            try skeletonWorkspace.write(to: profile.appendingPathComponent("pnpm-workspace.yaml"), atomically: true, encoding: .utf8)
            try "[]\n".write(to: profile.appendingPathComponent("cordis.yml"), atomically: true, encoding: .utf8)
            try patch(provider: provider).write(to: profile.appendingPathComponent("cordis.patch.yml"), atomically: true, encoding: .utf8)
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
        return DSHAnswerProfile(
            home: home,
            environment: [
                "DSH_HOME": home.path,
                apiKeyEnvironment: provider.apiKey
            ]
        )
    }

    public func cleanup() {
        try? FileManager.default.removeItem(at: home)
    }

    /// The DSH `llm-pi-ai` wire name for a model provider format.
    public static func apiName(for format: ModelProviderFormat) -> String {
        switch format {
        case .openAIChat: return "openai-completions"
        case .openAIResponses: return "openai-responses"
        case .anthropic: return "anthropic-messages"
        case .geminiNative: return "google-generative-ai"
        }
    }

    /// DSH's Gemini-native route expects the API version in `baseURL`.
    public static func baseURL(for raw: String, format: ModelProviderFormat) -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        if format == .geminiNative, !url.hasSuffix("/v1beta") {
            url += "/v1beta"
        }
        return url
    }

    /// A minimal headless-profile patch that routes the default model to one
    /// ContextWeave provider. Written as the profile's own `cordis.patch.yml`
    /// because the provider-row subpath is not exported by every DSH build.
    static func patch(provider: AnswerProviderRoute) -> String {
        let displayName = "ContextWeave \(provider.name)"
        let lines: [String] = [
            "# ContextWeave temporary headless answer profile",
            "- id: llm-pi-ai",
            "  config:",
            "    providers:",
            "      contextweave:",
            "        displayName: \(yaml(displayName))",
            "        apiKeyEnv: \(apiKeyEnvironment)",
            "        api: \(apiName(for: provider.format))",
            "        baseURL: \(yaml(baseURL(for: provider.baseURL, format: provider.format)))",
            "        models:",
            "          - id: \(yaml(provider.model))",
            "            name: \(yaml(provider.model))",
            "- id: agent-default-model",
            "  config:",
            "    provider: contextweave",
            "    model: \(yaml(provider.model))"
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    private static func yaml(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value),
              let quoted = String(data: data, encoding: .utf8) else {
            return "\"\(value)\""
        }
        return quoted
    }

    private static let skeletonPackage = """
    {
      "name": "dsh-profile-headless",
      "private": true,
      "dependencies": {},
      "dsh": {
        "profile": {
          "bundles": [
            "@deepseek-ai/dsh-base",
            "@deepseek-ai/dsh-headless"
          ]
        }
      }
    }
    """

    private static let skeletonWorkspace = """
    packages:
      - .

    nodeLinker: hoisted
    autoInstallPeers: false
    """
}
