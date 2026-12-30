import XCTest
@testable import ContextWeaveCore

final class DirectAnswerTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("contextweave-answers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func testHistoryReloadPreservesPendingAndUnsavedAnswers() {
        let pending = AnswerExchange(question: "pending", agent: "claude")
        let saved = AnswerExchange(question: "saved", agent: "codex", answer: "done")
        let unsaved = AnswerExchange(question: "unsaved", agent: "codex", answer: "local")
        XCTAssertEqual(AnswerExchange.merging(saved: [saved], local: [saved, pending, unsaved]), [saved, pending, unsaved])
    }

    func testContextSelectsOnlyRecentSuccessesWithStableOrdering() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SessionStore(url: root.appendingPathComponent("db.sqlite"))
        let id = try SessionID(agent: "codex", externalID: "test")
        let time = Date()
        for i in 0...6 {
            try store.saveAnswer(AnswerExchange(question: "\(i)", agent: "claude", answer: "ok",
                                               failure: i == 6 ? "private" : nil, finishedAt: time), for: id)
        }
        XCTAssertEqual(try store.recentSuccessfulAnswers(for: id).map(\.question), ["5", "4", "3", "2"])
        XCTAssertEqual(try store.answers(for: id).count, 7)
    }

    func testPreviewDatabaseRoundTripAndUnknownSchemaProtection() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appendingPathComponent("test.sqlite")
        func sql(_ query: String) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = [db.path, query]
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            return String(decoding: data, as: UTF8.self)
        }
        let id = try SessionID(agent: "codex", externalID: "test")
        try SessionStore(url: db).saveAnswer(AnswerExchange(question: "old", agent: "claude", answer: "kept"), for: id)
        _ = try sql("PRAGMA user_version=16")
        XCTAssertEqual(try SessionStore(url: db).answers(for: id).first?.answer, "kept")
        XCTAssertEqual(try sql("PRAGMA user_version; PRAGMA integrity_check"), "15\nok\n")
        _ = try sql("ALTER TABLE answers ADD COLUMN future TEXT; PRAGMA user_version=16")
        XCTAssertThrowsError(try SessionStore(url: db))
        XCTAssertEqual(try sql("PRAGMA user_version; SELECT answer FROM answers"), "16\nkept\n")
    }

    func testAnswerRoundTripAndOrdering() throws {
        let store = try SessionStore(url: try directory().appendingPathComponent("db.sqlite"))
        let id = try SessionID(agent: "claude", externalID: "s1")

        try store.saveAnswer(
            AnswerExchange(question: "Q1", agent: "claude", answer: "A1", finishedAt: Date(timeIntervalSince1970: 1000)),
            for: id
        )
        try store.saveAnswer(
            AnswerExchange(question: "Q2", agent: "codex", answer: "A2", finishedAt: Date(timeIntervalSince1970: 2000)),
            for: id
        )

        let answers = try store.answers(for: id)
        XCTAssertEqual(answers.map(\.question), ["Q1", "Q2"])
        XCTAssertEqual(answers.map(\.answer), ["A1", "A2"])
        XCTAssertEqual(answers.map(\.agent), ["claude", "codex"])
    }

    /// The whole point of storing answers outside `messages`: capture re-sync
    /// rebuilds `messages` from the agent's source file but must not lose the
    /// ContextWeave-authored answers.
    func testAnswerSurvivesCaptureResync() throws {
        let store = try SessionStore(url: try directory().appendingPathComponent("db.sqlite"))
        let id = try SessionID(agent: "codex", externalID: "cap")
        let path = "/tmp/cap.jsonl"
        let source = SessionSource(id: id, sourcePath: path)

        let cursor = FileCursor(
            inode: "1:1", parserVersion: "v1", observedSize: 100, observedMtimeMS: 1,
            offset: 100, pending: "", lineIndex: 1, externalID: "cap", project: "/tmp/p",
            ordinals: false, rejected: false
        )
        try store.commitCapture(
            path: path, cursor: cursor,
            session: Session(source: source, projectID: "/tmp/p", messages: [
                SessionMessage(id: "m1", role: .user, content: "hello", timestampMilliseconds: 1)
            ]),
            fullReplace: true, previousAgent: nil, previousExternalID: nil, expectedCursor: nil
        )
        try store.saveAnswer(
            AnswerExchange(question: "why?", agent: "claude", answer: "because", finishedAt: Date(timeIntervalSince1970: 500)),
            for: id
        )

        // Re-capture with fullReplace: `messages` is deleted and rebuilt.
        var newer = cursor
        newer.offset = 200; newer.observedSize = 200; newer.lineIndex = 2
        try store.commitCapture(
            path: path, cursor: newer,
            session: Session(source: source, projectID: "/tmp/p", messages: [
                SessionMessage(id: "m1", role: .user, content: "hello", timestampMilliseconds: 1),
                SessionMessage(id: "m2", role: .assistant, content: "ok", timestampMilliseconds: 2)
            ]),
            fullReplace: true, previousAgent: "codex", previousExternalID: "cap", expectedCursor: cursor
        )

        XCTAssertEqual(try store.get(id)?.messages.map(\.content).count, 2)
        let answers = try store.answers(for: id)
        XCTAssertEqual(answers.map(\.question), ["why?"])
        XCTAssertEqual(answers.first?.answer, "because")
    }

    func testSaveAnswerIsIdempotentByExchangeID() throws {
        let store = try SessionStore(url: try directory().appendingPathComponent("db.sqlite"))
        let id = try SessionID(agent: "claude", externalID: "dup")
        var exchange = AnswerExchange(question: "Q", agent: "claude", answer: "A1", finishedAt: Date(timeIntervalSince1970: 1))
        try store.saveAnswer(exchange, for: id)
        exchange.answer = "A2"
        try store.saveAnswer(exchange, for: id)

        let answers = try store.answers(for: id)
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers.first?.answer, "A2")
    }

    func testFailedAnswerIsRetained() throws {
        let store = try SessionStore(url: try directory().appendingPathComponent("db.sqlite"))
        let id = try SessionID(agent: "codex", externalID: "fail")
        try store.saveAnswer(
            AnswerExchange(question: "Q", agent: "codex", failure: "timeout", finishedAt: Date()),
            for: id
        )
        let answers = try store.answers(for: id)
        XCTAssertEqual(answers.first?.failure, "timeout")
        XCTAssertNil(answers.first?.answer)
    }

    func testAnswersAreScopedPerSession() throws {
        let store = try SessionStore(url: try directory().appendingPathComponent("db.sqlite"))
        let one = try SessionID(agent: "claude", externalID: "a")
        let two = try SessionID(agent: "claude", externalID: "b")
        try store.saveAnswer(AnswerExchange(question: "only a", agent: "claude", answer: "x", finishedAt: Date()), for: one)
        XCTAssertEqual(try store.answers(for: one).count, 1)
        XCTAssertTrue(try store.answers(for: two).isEmpty)
    }
}
