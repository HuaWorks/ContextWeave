import XCTest
@testable import ContextWeaveCore

final class UsageTrendTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func makeStore() throws -> (URL, SessionStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("usage-trend-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (root, try SessionStore(url: root.appendingPathComponent("db.sqlite")))
    }

    private func append(
        store: SessionStore,
        root: URL,
        agent: String,
        id: String,
        messages: [(Int, Date?)]
    ) throws {
        let path = root.appendingPathComponent("\(agent)-\(id)").path
        let previous = try store.cursors(path: path)[path]
        let cursor = FileCursor(
            inode: "1",
            parserVersion: "test",
            observedSize: (previous?.observedSize ?? 0) + 1,
            observedMtimeMS: 1,
            offset: 0,
            pending: "",
            lineIndex: 0,
            externalID: id,
            project: root.path,
            ordinals: true,
            rejected: false
        )
        let sessionMessages = messages.enumerated().map { index, item in
            SessionMessage(
                id: "\(id)-\(index)",
                role: .user,
                content: String(repeating: "x", count: item.0),
                timestampMilliseconds: item.1.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
            )
        }
        let session = Session(
            source: SessionSource(id: try SessionID(agent: agent, externalID: id), sourcePath: path),
            projectID: root.path,
            messages: sessionMessages,
            messageIDsAreOrdinals: true
        )
        try store.commitCapture(
            path: path,
            cursor: cursor,
            session: session,
            fullReplace: false,
            previousAgent: agent,
            previousExternalID: id,
            expectedCursor: previous
        )
    }

    func testTrendBucketsByDayMonthYearAndExcludesArchivedAndOtherAgents() throws {
        let (root, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = date(2026, 12, 29, hour: 12)
        let today = date(2026, 12, 29, hour: 10)
        let yesterday = date(2026, 12, 28, hour: 9)
        let lastMonth = date(2026, 11, 15, hour: 9)
        let lastYear = date(2025, 12, 1, hour: 9)
        let oldYear = date(2021, 5, 5, hour: 9)
        let archivedDay = date(2026, 12, 29, hour: 11)
        let otherAgentDay = date(2026, 12, 29, hour: 10)

        try append(store: store, root: root, agent: "codex", id: "today", messages: [(5, today), (7, today)])
        try append(store: store, root: root, agent: "codex", id: "yesterday", messages: [(3, yesterday)])
        try append(store: store, root: root, agent: "codex", id: "last-month", messages: [(4, lastMonth), (6, lastMonth)])
        try append(store: store, root: root, agent: "codex", id: "last-year", messages: [(8, lastYear)])
        try append(store: store, root: root, agent: "codex", id: "old-year", messages: [(100, oldYear)])
        try append(store: store, root: root, agent: "codex", id: "archived", messages: [(999, archivedDay)])
        try append(store: store, root: root, agent: "claude", id: "other", messages: [(50, otherAgentDay)])
        _ = try store.reconcileSessions(
            agent: "codex",
            liveExternalIDs: ["today", "yesterday", "last-month", "last-year", "old-year"], confirmed: ["archived"]
        )

        let day = try store.usageTrend(agent: "codex", granularity: .day, now: now, calendar: calendar)
        XCTAssertEqual(day.count, 30)
        XCTAssertEqual(day.first?.bucket, calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)))
        XCTAssertEqual(day.last?.bucket, calendar.startOfDay(for: now))
        XCTAssertEqual(day.last?.sessions, 1)
        XCTAssertEqual(day.last?.messages, 2)
        XCTAssertEqual(day.last?.characters, 12)
        XCTAssertEqual(day[day.count - 2].sessions, 1)
        XCTAssertEqual(day[day.count - 2].messages, 1)
        XCTAssertEqual(day[day.count - 2].characters, 3)
        XCTAssertEqual(day.reduce(0) { $0 + $1.sessions }, 2)
        XCTAssertEqual(day.reduce(0) { $0 + $1.messages }, 3)
        XCTAssertEqual(day.reduce(0) { $0 + $1.characters }, 15)
        XCTAssertEqual(day.last?.value(for: .sessions), 1)
        XCTAssertEqual(day.last?.value(for: .messages), 2)
        XCTAssertEqual(day.last?.value(for: .characters), 12)

        let month = try store.usageTrend(agent: "codex", granularity: .month, now: now, calendar: calendar)
        XCTAssertEqual(month.count, 12)
        XCTAssertEqual(month.first?.bucket, date(2026, 1, 1, hour: 0))
        XCTAssertEqual(month.last?.bucket, date(2026, 12, 1, hour: 0))
        XCTAssertEqual(month[10].sessions, 1)
        XCTAssertEqual(month[10].messages, 2)
        XCTAssertEqual(month[10].characters, 10)
        XCTAssertEqual(month[11].sessions, 2)
        XCTAssertEqual(month[11].messages, 3)
        XCTAssertEqual(month[11].characters, 15)
        XCTAssertEqual(month.reduce(0) { $0 + $1.sessions }, 3)
        XCTAssertEqual(month.reduce(0) { $0 + $1.messages }, 5)
        XCTAssertEqual(month.reduce(0) { $0 + $1.characters }, 25)

        let year = try store.usageTrend(agent: "codex", granularity: .year, now: now, calendar: calendar)
        XCTAssertEqual(year.count, 5)
        XCTAssertEqual(year.first?.bucket, date(2022, 1, 1, hour: 0))
        XCTAssertEqual(year.last?.bucket, date(2026, 1, 1, hour: 0))
        XCTAssertEqual(year[3].sessions, 1)
        XCTAssertEqual(year[3].messages, 1)
        XCTAssertEqual(year[3].characters, 8)
        XCTAssertEqual(year[4].sessions, 3)
        XCTAssertEqual(year[4].messages, 5)
        XCTAssertEqual(year[4].characters, 25)
        XCTAssertEqual(year.reduce(0) { $0 + $1.sessions }, 4)
        XCTAssertEqual(year.reduce(0) { $0 + $1.messages }, 6)
        XCTAssertEqual(year.reduce(0) { $0 + $1.characters }, 33)

        let trends = try store.usageTrends(agent: "codex", now: now, calendar: calendar)
        XCTAssertEqual(trends.day, day)
        XCTAssertEqual(trends.month, month)
        XCTAssertEqual(trends.year, year)
        XCTAssertEqual(trends.points(for: .day), day)
        XCTAssertEqual(trends.points(for: .month), month)
        XCTAssertEqual(trends.points(for: .year), year)

        // The other agent and the archived session never leak into this agent's chart.
        let other = try store.usageTrend(agent: "claude", granularity: .day, now: now, calendar: calendar)
        XCTAssertEqual(other.last?.sessions, 1)
        XCTAssertEqual(other.last?.messages, 1)
        XCTAssertEqual(other.last?.characters, 50)
    }

    func testUntimedMessagesUseSessionActivityBucket() throws {
        let (root, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = date(2026, 12, 29, hour: 12)
        let sessionDay = date(2026, 12, 29, hour: 10)
        try append(
            store: store,
            root: root,
            agent: "codex",
            id: "mixed",
            messages: [(3, sessionDay), (4, nil)]
        )

        let day = try store.usageTrend(agent: "codex", granularity: .day, now: now, calendar: calendar)
        XCTAssertEqual(day.last?.sessions, 1)
        XCTAssertEqual(day.last?.messages, 2)
        XCTAssertEqual(day.last?.characters, 7)
    }

    func testEmptyDatabaseStillReturnsZeroFilledWindows() throws {
        let (root, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = date(2026, 12, 29, hour: 12)
        for granularity in UsageGranularity.allCases {
            let points = try store.usageTrend(agent: "codex", granularity: granularity, now: now, calendar: calendar)
            XCTAssertEqual(points.count, granularity.pointCount)
            XCTAssertTrue(points.allSatisfy { $0.sessions == 0 && $0.messages == 0 && $0.characters == 0 })
        }
    }
}
