import Foundation

/// Time bucket used by the usage trend chart.
public enum UsageGranularity: String, CaseIterable, Sendable {
    case day
    case month
    case year

    /// Number of buckets included in the chart window.
    public var pointCount: Int {
        switch self {
        case .day: return 30
        case .month: return 12
        case .year: return 5
        }
    }
}

/// Metric plotted by the usage trend chart.
public enum UsageMetric: String, CaseIterable, Sendable {
    case sessions
    case messages
    case characters
}

/// One time bucket of captured usage for a single agent.
public struct AgentUsagePoint: Equatable, Sendable, Identifiable {
    public let bucket: Date
    public let sessions: Int
    public let messages: Int
    public let characters: Int

    public var id: Date { bucket }

    public init(bucket: Date, sessions: Int, messages: Int, characters: Int) {
        self.bucket = bucket
        self.sessions = sessions
        self.messages = messages
        self.characters = characters
    }

    public func value(for metric: UsageMetric) -> Int {
        switch metric {
        case .sessions: return sessions
        case .messages: return messages
        case .characters: return characters
        }
    }
}

/// All chart windows computed from one daily usage read.
public struct AgentUsageTrends: Equatable, Sendable {
    public let day: [AgentUsagePoint]
    public let month: [AgentUsagePoint]
    public let year: [AgentUsagePoint]

    public init(day: [AgentUsagePoint], month: [AgentUsagePoint], year: [AgentUsagePoint]) {
        self.day = day
        self.month = month
        self.year = year
    }

    public func points(for granularity: UsageGranularity) -> [AgentUsagePoint] {
        switch granularity {
        case .day: return day
        case .month: return month
        case .year: return year
        }
    }
}
