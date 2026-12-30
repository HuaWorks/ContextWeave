import Foundation
import Security
import CryptoKit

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

/// One wire protocol endpoint exposed by a provider profile. A provider can
/// expose several formats at once (for example Anthropic and OpenAI-compatible
/// endpoints), and each agent then picks the endpoint it can speak to.
public struct ModelProviderEndpoint: Codable, Equatable, Sendable, Identifiable {
    public var format: ModelProviderFormat
    public var baseURL: String

    public var id: String { format.rawValue }

    public init(format: ModelProviderFormat, baseURL: String) {
        self.format = format
        self.baseURL = baseURL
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

/// The provider, wire format, and model an agent is currently pointed at.
/// Keeping all three lets the agent page switch models without changing the
/// lower-level provider profile.
public struct AgentModelSelection: Codable, Equatable, Sendable {
    public var providerID: String
    public var format: ModelProviderFormat
    public var model: String?

    public init(providerID: String, format: ModelProviderFormat, model: String? = nil) {
        self.providerID = providerID
        self.format = format
        self.model = model
    }

    public var trimmedModel: String? {
        guard let model else { return nil }
        let value = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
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
    /// Every wire protocol this provider exposes. Empty for official entries.
    public var endpoints: [ModelProviderEndpoint]
    public var modelMappings: [ModelMapping]
    public var kind: ModelProviderKind
    /// Agent whose official login this entry represents, when `kind == .official`.
    public var officialAgent: String?

    public init(
        id: String = UUID().uuidString,
        name: String = "",
        endpoints: [ModelProviderEndpoint],
        modelMappings: [ModelMapping] = [],
        kind: ModelProviderKind = .custom,
        officialAgent: String? = nil
    ) {
        self.id = id
        self.name = name
        self.endpoints = endpoints
        self.modelMappings = modelMappings
        self.kind = kind
        self.officialAgent = officialAgent
    }

    /// Single-endpoint convenience initializer kept for call sites and settings
    /// written before multi-protocol profiles existed.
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
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .official && trimmedURL.isEmpty {
            self.endpoints = []
        } else {
            self.endpoints = [ModelProviderEndpoint(format: format, baseURL: baseURL)]
        }
        self.modelMappings = modelMappings
        self.kind = kind
        self.officialAgent = officialAgent
    }

    /// Primary endpoint, kept so older callers and settings keep working.
    public var format: ModelProviderFormat { endpoints.first?.format ?? .anthropic }
    public var baseURL: String { endpoints.first?.baseURL ?? "" }

    private enum CodingKeys: String, CodingKey {
        case id, name, baseURL, format, endpoints, modelMappings, kind, officialAgent
    }

    /// Entries saved before official providers existed decode as custom profiles.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        modelMappings = try container.decodeIfPresent([ModelMapping].self, forKey: .modelMappings) ?? []
        kind = (try container.decodeIfPresent(String.self, forKey: .kind)).flatMap(ModelProviderKind.init(rawValue:)) ?? .custom
        officialAgent = try container.decodeIfPresent(String.self, forKey: .officialAgent)
        if let decodedEndpoints = try container.decodeIfPresent([ModelProviderEndpoint].self, forKey: .endpoints) {
            endpoints = decodedEndpoints
        } else {
            let legacyBaseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
            let legacyFormat = (try container.decodeIfPresent(String.self, forKey: .format)).flatMap(ModelProviderFormat.init(rawValue:)) ?? .anthropic
            if kind == .official && legacyBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                endpoints = []
            } else {
                endpoints = [ModelProviderEndpoint(format: legacyFormat, baseURL: legacyBaseURL)]
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(endpoints, forKey: .endpoints)
        // Older builds only understand the single-endpoint keys.
        try container.encode(baseURL, forKey: .baseURL)
        try container.encode(format, forKey: .format)
        try container.encode(modelMappings, forKey: .modelMappings)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(officialAgent, forKey: .officialAgent)
    }

    /// Unique provider model targets in mapping order.
    public var modelTargets: [String] {
        var seen = Set<String>()
        return modelMappings.compactMap { mapping in
            let target = mapping.trimmedTo
            guard !target.isEmpty, seen.insert(target).inserted else { return nil }
            return target
        }
    }

    /// The first mapping's target model is written into agent configs as the
    /// default model when this provider is applied.
    public var defaultModel: String? {
        modelTargets.first
    }

    public func endpoint(for format: ModelProviderFormat) -> ModelProviderEndpoint? {
        endpoints.first { $0.format == format }
    }

    /// Endpoints that `agent` can actually speak to, in profile order.
    public func compatibleFormats(for agent: String) -> [ModelProviderFormat] {
        var seen = Set<ModelProviderFormat>()
        return endpoints.compactMap { endpoint in
            guard AgentLiveConfig.supportsFormat(endpoint.format, for: agent),
                  seen.insert(endpoint.format).inserted else { return nil }
            return endpoint.format
        }
    }

    public func compatibleEndpoint(for agent: String) -> ModelProviderEndpoint? {
        guard let format = compatibleFormats(for: agent).first else { return nil }
        return endpoint(for: format)
    }

    public func isCompatible(with agent: String) -> Bool {
        compatibleEndpoint(for: agent) != nil
    }

    /// The model that should be written for a selection. A model that is no
    /// longer present in the mapping list falls back to the provider default.
    public func resolvedModel(for selection: AgentModelSelection?) -> String? {
        if let chosen = selection?.trimmedModel, modelTargets.contains(chosen) {
            return chosen
        }
        return defaultModel
    }
}

public extension ModelProviderEndpoint {
    /// Remote endpoints require TLS. Never accept userinfo, query strings or fragments.
    static func isSafe(_ raw: String) -> Bool {
        guard !raw.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\\" }),
              let url = URLComponents(string: raw), let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.url != nil else { return false }
        return url.scheme?.lowercased() == "https"
            || (url.scheme?.lowercased() == "http" && ["localhost","127.0.0.1","[::1]","::1"].contains(host))
    }

    internal func credentialID(providerID: String) -> String {
        let identity = [providerID, format.rawValue, baseURL].joined(separator: "\u{0}")
        return "endpoint-" + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public enum ModelProviderKeychain {
    private static func account(_ provider: ModelProvider, _ endpoint: ModelProviderEndpoint) -> String? {
        guard provider.kind == .custom, !provider.id.isEmpty, provider.endpoints.contains(endpoint),
              ModelProviderEndpoint.isSafe(endpoint.baseURL) else { return nil }
        return endpoint.credentialID(providerID: provider.id)
    }

    public static func load(provider: ModelProvider, endpoint: ModelProviderEndpoint, interactive: Bool = true) throws -> String? {
        guard let id = account(provider, endpoint) else { return nil }
        return try cache.read(id) { try readItem(id: id, interactive: interactive) }
    }

    private static let service = "local.contextweave.model-provider"

    private static let cache = CredentialCache()

    public static func clearCache() { cache.clear() }

    /// Editing labels and mappings only needs to know whether an item exists.
    public static func contains(provider: ModelProvider, endpoint: ModelProviderEndpoint) throws -> Bool {
        guard let id = account(provider, endpoint) else { return false }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        preventKeychainInteraction(&query)
        var attributes: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &attributes)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw KeychainError(status) }
        return true
    }

    private static func readItem(id: String, interactive: Bool) throws -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if !interactive { preventKeychainInteraction(&query) }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError(status)
        }
        return value
    }

    /// Snapshot every affected account before mutating any of them. Never persist the undo log.
    public static func commit(previous: ModelProvider?, next: ModelProvider?,
                              keys: [(ModelProviderEndpoint, String)], persist: () throws -> Void) throws {
        try apply(previous: previous, next: next, keys: keys, read: { id in
            try readItem(id: id, interactive: true)
        }, write: { id, value in
            try cache.update(id, value: value) {
                if let value { try writeItem(value, id: id) }
                else { try deleteItem(id: id) }
            }
        }, persist: persist)
    }

    public enum ChangeError: Error { case rollbackIncomplete }

    static func apply(previous: ModelProvider?, next: ModelProvider?, keys: [(ModelProviderEndpoint, String)],
                      read: (String) throws -> String?, write: (String, String?) throws -> Void,
                      persist: () throws -> Void) throws {
        if let previous, let next, previous.id != next.id { throw KeychainError(errSecParam) }
        var changes: [(String, String?)] = []
        var seen = Set<String>()
        for (endpoint, key) in keys {
            guard let next, let id = account(next, endpoint), !key.isEmpty, seen.insert(id).inserted
            else { throw KeychainError(errSecParam) }
            changes.append((id, key))
        }
        if let previous, previous.kind == .custom {
            for endpoint in previous.endpoints where next?.endpoints.contains(endpoint) != true {
                let id = endpoint.credentialID(providerID: previous.id)
                if seen.insert(id).inserted { changes.append((id, nil)) }
            }
        }
        let snapshots = try changes.map { try read($0.0) }
        var undo: [(String, String?)] = []
        do {
            for ((id, value), old) in zip(changes, snapshots) where value != old {
                try write(id, value)
                undo.append((id, old))
            }
            try persist()
        } catch {
            var incomplete = false
            for (id, old) in undo.reversed() {
                do { try write(id, old) } catch { incomplete = true }
            }
            if incomplete { throw ChangeError.rollbackIncomplete }
            throw error
        }
    }

    private static func writeItem(_ key: String, id: String) throws {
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

    private static func deleteItem(id: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }
}
