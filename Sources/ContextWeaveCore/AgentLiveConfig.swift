import Foundation

public enum AgentLiveConfig {
    /// Create the replacement in the destination directory with private permissions
    /// before writing any credential bytes, then replace the old file atomically.
    public static func writePrivate(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temp = directory.appendingPathComponent(".contextweave-" + UUID().uuidString)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? FileManager.default.removeItem(at: temp) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    public static func supports(_ agent: String) -> Bool {
        ["claude", "codex", "gemini", "antigravity"].contains(agent)
    }

    public static func codex(
        _ text: String,
        kind: AgentProviderKind,
        baseURL: String,
        apiKey: String,
        model: String? = nil,
        previousModel: String? = nil,
        format: ModelProviderFormat? = nil
    ) throws -> String {
        var lines = text.components(separatedBy: "\n")
        lines = removeTable(lines, header: "[model_providers.custom]")
        let newModel = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let oldModel = previousModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if kind == .builtin {
            removeRootAssignment(&lines, key: "model_provider") { $0.contains("custom") }
            if !oldModel.isEmpty { removeRootAssignment(&lines, key: "model", matching: oldModel) }
            return join(lines)
        }
        let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !key.isEmpty else { throw AccountQuotaError.missingAPIKey }
        setRootAssignment(&lines, key: "model_provider", value: "custom")
        if !newModel.isEmpty {
            setRootAssignment(&lines, key: "model", value: newModel)
        } else if !oldModel.isEmpty {
            removeRootAssignment(&lines, key: "model", matching: oldModel)
        }
        let wire: String
        switch format {
        case .openAIResponses?: wire = "responses"
        case .openAIChat?: wire = "chat"
        case .anthropic?, .geminiNative?: wire = "chat"
        case nil: wire = url.contains("api.openai.com") ? "responses" : "chat"
        }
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
        guard var root = try JSONSerialization.jsonObject(with: data ?? Data("{}".utf8)) as? [String: Any] else {
            throw AccountQuotaError.invalidResponse
        }
        guard root["security"] == nil || root["security"] is [String: Any] else { throw AccountQuotaError.invalidResponse }
        var security = root["security"] as? [String: Any] ?? [:]
        guard security["auth"] == nil || security["auth"] is [String: Any] else { throw AccountQuotaError.invalidResponse }
        var auth = security["auth"] as? [String: Any] ?? [:]
        auth["selectedType"] = kind == .builtin ? "oauth-personal" : "gemini-api-key"
        security["auth"] = auth
        root["security"] = security
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    public static func antigravity(_ data: Data?, kind: AgentProviderKind, baseURL: String, apiKey: String, format: ModelProviderFormat? = nil) throws -> Data {
        guard var root = try JSONSerialization.jsonObject(with: data ?? Data("{}".utf8)) as? [String: Any] else {
            throw AccountQuotaError.invalidResponse
        }
        if kind == .builtin {
            root.removeValue(forKey: "gateway")
        } else {
            let url = gatewayURL(baseURL)
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, !key.isEmpty else { throw AccountQuotaError.missingAPIKey }
            let openai: Bool
            switch format {
            case .geminiNative?: openai = false
            case .openAIChat?, .openAIResponses?: openai = true
            case .anthropic?, nil: openai = !url.contains("generativelanguage.googleapis.com")
            }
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
                if trimmed.hasPrefix("[") { skipping = false }
                else { continue }
            }
            if !skipping { result.append(line) }
        }
        return result
    }

    private static func rootAssignment(_ line: String, key: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(key), let equals = trimmed.dropFirst(key.count).first, equals == "=" || equals == " " else { return nil }
        return trimmed
    }

    private static func rootValue(_ line: String, key: String) -> String? {
        guard let trimmed = rootAssignment(line, key: key), let equals = trimmed.firstIndex(of: "=") else { return nil }
        let raw = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        if raw.hasPrefix("\"") { return try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) }
        if raw.hasPrefix("'"), raw.hasSuffix("'"), raw.count >= 2 { return String(raw.dropFirst().dropLast()) }
        return raw
    }

    /// Replace the root assignment or insert it ahead of the first table.
    private static func setRootAssignment(_ lines: inout [String], key: String, value: String) {
        let rendered = "\(key) = \"\(toml(value))\""
        let rootEnd = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        if let index = lines[..<rootEnd].firstIndex(where: { rootAssignment($0, key: key) != nil }) {
            lines[index] = rendered
        } else {
            lines.insert(rendered, at: rootEnd)
        }
    }

    private static func removeRootAssignment(
        _ lines: inout [String],
        key: String,
        matching expected: String? = nil,
        where predicate: (String) -> Bool = { _ in true }
    ) {
        let rootEnd = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        guard let index = lines[..<rootEnd].firstIndex(where: { rootAssignment($0, key: key) != nil }) else { return }
        if let expected, rootValue(lines[index], key: key) != expected { return }
        if !predicate(rootValue(lines[index], key: key) ?? "") { return }
        lines.remove(at: index)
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
