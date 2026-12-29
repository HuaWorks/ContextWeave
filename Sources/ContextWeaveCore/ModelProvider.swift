import Foundation
import Security

/// API dialect a model provider speaks.
public enum ModelProviderFormat: String, Codable, CaseIterable, Sendable {
    case anthropic
    /// OpenAI Chat Completions (`/chat/completions`). Raw value stays "openai"
    /// so profiles saved before the split keep decoding.
    case openAIChat = "openai"
    /// OpenAI Responses API (`/responses`).
    case openAIResponses = "openai-responses"
    /// Google Gemini native API (`generateContent`).
    case geminiNative = "gemini"

    public var title: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openAIChat: return "OpenAI Chat"
        case .openAIResponses: return "OpenAI Responses"
        case .geminiNative: return "Gemini Native"
        }
    }
}

/// Maps a tool's default model name to the provider's own model name.
public struct ModelMapping: Codable, Equatable, Sendable {
    public var from: String
    public var to: String

    public init(from: String = "", to: String = "") {
        self.from = from
        self.to = to
    }

    public var trimmedFrom: String { from.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedTo: String { to.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Two kinds of provider entries share the same list: user-entered API
/// profiles and built-in official logins of an agent.
public enum ModelProviderKind: String, Codable, Sendable {
    case custom
    case official
}

/// A named, reusable model provider profile. Its API key lives in the Keychain,
/// never in the settings file.
public struct ModelProvider: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var format: ModelProviderFormat
    public var modelMappings: [ModelMapping]
    public var kind: ModelProviderKind
    /// Agent whose official login this entry represents, when `kind == .official`.
    public var officialAgent: String?

    public init(
        id: String = UUID().uuidString,
        name: String = "",
        baseURL: String = "",
        format: ModelProviderFormat = .anthropic,
        modelMappings: [ModelMapping] = [],
        kind: ModelProviderKind = .custom,
        officialAgent: String? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.format = format
        self.modelMappings = modelMappings
        self.kind = kind
        self.officialAgent = officialAgent
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, baseURL, format, modelMappings, kind, officialAgent
    }

    /// Entries saved before official providers existed decode as custom profiles.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        format = (try container.decodeIfPresent(String.self, forKey: .format)).flatMap(ModelProviderFormat.init(rawValue:)) ?? .anthropic
        modelMappings = try container.decodeIfPresent([ModelMapping].self, forKey: .modelMappings) ?? []
        kind = (try container.decodeIfPresent(String.self, forKey: .kind)).flatMap(ModelProviderKind.init(rawValue:)) ?? .custom
        officialAgent = try container.decodeIfPresent(String.self, forKey: .officialAgent)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(baseURL, forKey: .baseURL)
        try container.encode(format, forKey: .format)
        try container.encode(modelMappings, forKey: .modelMappings)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(officialAgent, forKey: .officialAgent)
    }

    /// The first mapping's target model is written into agent configs as the
    /// default model when this provider is applied.
    public var defaultModel: String? {
        modelMappings.lazy.map(\.trimmedTo).first { !$0.isEmpty }
    }
}

public enum ModelProviderKeychain {
    private static let service = "local.contextweave.model-provider"

    public static func load(id: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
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

    public static func save(_ key: String, id: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id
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

    public static func remove(id: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }
}
