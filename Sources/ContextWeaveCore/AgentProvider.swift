import Foundation
import Security
import CryptoKit

public enum AgentProviderKind: String, Codable, CaseIterable, Sendable {
    case builtin
    case deepseek
    case openrouter
    case custom
}

public struct AgentProviderProfile: Codable, Equatable, Sendable {
    public var kind: AgentProviderKind
    public var baseURL: String

    public init(kind: AgentProviderKind = .builtin, baseURL: String = "") {
        self.kind = kind
        self.baseURL = baseURL
    }

    private enum CodingKeys: String, CodingKey { case kind, baseURL }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try container.decodeIfPresent(String.self, forKey: .kind)).flatMap(AgentProviderKind.init(rawValue:)) ?? .builtin
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind.rawValue, forKey: .kind)
        try container.encode(baseURL, forKey: .baseURL)
    }

    public func resolvedBaseURL(agent: String) -> String {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .custom || !trimmedURL.isEmpty { return trimmedURL }
        switch kind {
        case .builtin: return ""
        case .deepseek: return agent == "claude" ? "https://api.deepseek.com/anthropic" : "https://api.deepseek.com/v1"
        case .openrouter: return agent == "claude" ? "https://openrouter.ai/api" : "https://openrouter.ai/api/v1"
        case .custom: return trimmedURL
        }
    }
}

public enum ClaudeProviderSettings {
    public static let managedEnvKeys = ["ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL"]

    public static func applying(
        _ data: Data?,
        kind: AgentProviderKind,
        baseURL: String,
        apiKey: String,
        model: String? = nil,
        previousModel: String? = nil
    ) throws -> Data {
        let source = data ?? Data("{}".utf8)
        let object = try JSONSerialization.jsonObject(with: source)
        guard var root = object as? [String: Any], root["env"] == nil || root["env"] is [String: Any] else {
            throw AccountQuotaError.invalidResponse
        }
        var env = root["env"] as? [String: Any] ?? [:]
        let newModel = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let oldModel = previousModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if kind == .builtin {
            for key in managedEnvKeys { env.removeValue(forKey: key) }
            if !oldModel.isEmpty, env["ANTHROPIC_MODEL"] as? String == oldModel {
                env.removeValue(forKey: "ANTHROPIC_MODEL")
            }
        } else {
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !url.isEmpty else { throw AccountQuotaError.missingAPIKey }
            env["ANTHROPIC_AUTH_TOKEN"] = key
            env.removeValue(forKey: "ANTHROPIC_API_KEY")
            env["ANTHROPIC_BASE_URL"] = url
            if !newModel.isEmpty {
                env["ANTHROPIC_MODEL"] = newModel
            } else if !oldModel.isEmpty, env["ANTHROPIC_MODEL"] as? String == oldModel {
                env.removeValue(forKey: "ANTHROPIC_MODEL")
            }
        }
        root["env"] = env
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }
}

public enum AgentProviderKeychain {
    private static let service = "local.contextweave.agent-provider"

    public static func load(agent: String, kind: AgentProviderKind) throws -> String? {
        try copy(account: "\(agent)#\(kind.rawValue)")
    }

    public static func load(agent: String) throws -> String? {
        try copy(account: agent)
    }

    static func account(agent: String, kind: AgentProviderKind, endpoint: String) -> String {
        let hash = SHA256.hash(data: Data(endpoint.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(agent)#\(kind.rawValue)#\(hash)"
    }

    public static func load(agent: String, kind: AgentProviderKind, endpoint: String) throws -> String? {
        try copy(account: account(agent: agent, kind: kind, endpoint: endpoint))
    }

    public static func save(_ key: String, agent: String, kind: AgentProviderKind, endpoint: String) throws {
        try save(key, account: account(agent: agent, kind: kind, endpoint: endpoint))
    }

    private static func copy(account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError(status)
        }
        return value
    }

    public static func save(_ key: String, agent: String, kind: AgentProviderKind) throws {
        try save(key, account: "\(agent)#\(kind.rawValue)")
        try save(key, account: agent)
    }

    public static func save(_ key: String, agent: String) throws {
        try save(key, account: agent)
    }

    private static func save(_ key: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let data = Data(key.utf8)
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(added) }
        } else if updated != errSecSuccess {
            throw KeychainError(updated)
        }
    }

    public static func remove(agent: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: agent
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }
}
