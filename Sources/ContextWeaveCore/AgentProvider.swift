import Foundation

/// Legacy per-agent provider profile shape. Kept so settings files written by
/// older ContextWeave versions still decode; live provider profiles now live in
/// `AppSettings.modelProviders`.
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
}
