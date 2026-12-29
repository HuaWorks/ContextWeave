public struct MemoryConflict: Codable, Sendable, Equatable, Identifiable {
    public let candidateID: String
    public let confirmedID: String
    public let reason: String
    public let relation: String
    public var id: String { candidateID + "|" + confirmedID }
}
