import Foundation

public enum AgentLiveConfig {
    public static func supports(_ agent: String) -> Bool {
        ["claude", "codex", "gemini", "antigravity"].contains(agent)
    }

    public static func codex(_ text: String, kind: AgentProviderKind, baseURL: String, apiKey: String) throws -> String {
        var lines = text.components(separatedBy: "\n")
        lines = removeTable(lines, header: "[model_providers.custom]")
        if kind == .builtin {
            lines.removeAll { rootAssignment($0, key: "model_provider")?.contains("custom") == true }
            return join(lines)
        }
        let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !key.isEmpty else { throw AccountQuotaError.missingAPIKey }
        var replaced = false
        lines = lines.map { line in
            guard !replaced, rootAssignment(line, key: "model_provider") != nil else { return line }
            replaced = true
            return "model_provider = \"custom\""
        }
        if !replaced {
            if lines.last?.isEmpty == false { lines.append("") }
            lines.append("model_provider = \"custom\"")
        }
        let wire = url.contains("api.openai.com") ? "responses" : "chat"
        lines.append("")
        lines.append("[model_providers.custom]")
        lines.append("name = \"ContextWeave\"")
        lines.append("base_url = \"\(toml(url))\"")
        lines.append("wire_api = \"\(wire)\"")
        lines.append("experimental_bearer_token = \"\(toml(key))\"")
        lines.append("requires_openai_auth = false")
        return join(lines)
    }

    public static func geminiEnv(_ text: String, kind: AgentProviderKind, baseURL: String, apiKey: String) throws -> String {
        let managed = ["GEMINI_API_KEY", "GOOGLE_GEMINI_BASE_URL"]
        var kept: [String] = []
        for line in text.components(separatedBy: "\n") {
            let entry = line.trimmingCharacters(in: .whitespaces).hasPrefix("export ")
                ? String(line.trimmingCharacters(in: .whitespaces).dropFirst(7))
                : line.trimmingCharacters(in: .whitespaces)
            if let name = entry.split(separator: "=", maxSplits: 1).first.map({ String($0).trimmingCharacters(in: .whitespaces) }),
               managed.contains(name), !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                continue
            }
            kept.append(line)
        }
        if kind != .builtin {
            let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, !key.isEmpty else { throw AccountQuotaError.missingAPIKey }
            if kept.last?.isEmpty == false { kept.append("") }
            kept.append("GOOGLE_GEMINI_BASE_URL=\(url)")
            kept.append("GEMINI_API_KEY=\(key)")
        }
        return join(kept)
    }

    public static func geminiSettings(_ data: Data?, kind: AgentProviderKind) throws -> Data {
        var root = (try? JSONSerialization.jsonObject(with: data ?? Data("{}".utf8))) as? [String: Any] ?? [:]
        var security = root["security"] as? [String: Any] ?? [:]
        var auth = security["auth"] as? [String: Any] ?? [:]
        auth["selectedType"] = kind == .builtin ? "oauth-personal" : "gemini-api-key"
        security["auth"] = auth
        root["security"] = security
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    public static func antigravity(_ data: Data?, kind: AgentProviderKind, baseURL: String, apiKey: String) throws -> Data {
        var root = (try? JSONSerialization.jsonObject(with: data ?? Data("{}".utf8))) as? [String: Any] ?? [:]
        if kind == .builtin {
            root.removeValue(forKey: "gateway")
        } else {
            let url = gatewayURL(baseURL)
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, !key.isEmpty else { throw AccountQuotaError.missingAPIKey }
            let openai = !url.contains("generativelanguage.googleapis.com")
            var gateway: [String: Any] = [
                "enabled": true,
                "url": url,
                "apiKey": key,
                "wireProtocol": openai ? "openai" : "genai"
            ]
            if !openai { gateway["customHeaders"] = ["x-goog-api-key": key] }
            root["gateway"] = gateway
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    static func gatewayURL(_ raw: String) -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        for suffix in ["/v1beta", "/v1"] where url.hasSuffix(suffix) {
            url = String(url.dropLast(suffix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            break
        }
        return url
    }

    private static func removeTable(_ lines: [String], header: String) -> [String] {
        var result: [String] = []
        var skipping = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == header {
                skipping = true
                continue
            }
            if skipping {
                if trimmed.hasPrefix("[") && !line.hasPrefix(" ") && !line.hasPrefix("\t") { skipping = false }
                else { continue }
            }
            if !skipping { result.append(line) }
        }
        return result
    }

    private static func rootAssignment(_ line: String, key: String) -> String? {
        guard !line.hasPrefix(" "), !line.hasPrefix("\t") else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(key), let equals = trimmed.dropFirst(key.count).first, equals == "=" || equals == " " else { return nil }
        return trimmed
    }

    private static func toml(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func join(_ lines: [String]) -> String {
        var text = lines.joined(separator: "\n")
        if !text.hasSuffix("\n") { text += "\n" }
        return text
    }
}
