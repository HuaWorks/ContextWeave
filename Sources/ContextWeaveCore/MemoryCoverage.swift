import Foundation

/// Coverage is measured against stored source messages, not wall-clock age.
public struct MemoryCoverage: Codable, Sendable, Equatable {
    public let status: String // current, stale, unknown, missing
    public let reason: String
    public let coveredMessages: Int
    public let totalMessages: Int
    public let coveredDialogueMessages: Int
    public let totalDialogueMessages: Int
    public let lastCoveredMessageID: String?
    public let updatedAt: Int64?
    public let pendingDialogueMessages: Int
    /// Retained for previously deployed MCP clients. No extraction is scheduled.
    public let minimumNewMessages: Int
    public let autoUpdate: String
    public var uncoveredMessages: Int { max(0, totalMessages - coveredMessages) }
    public var inputScope: String { "user_and_assistant_text; tool messages inside the source boundary are not summarized" }
}

public struct MemoryCatchUp: Encodable, Sendable {
    public let offset: Int
    public let nextOffset: Int?
    public let total: Int
    public let messages: [SessionMessage]
    public let latestMessages: [SessionMessage]
    public let truncatedMessageIDs: [String]
    public let instructions: String
}
