import Foundation
import CSQLite
import CryptoKit

public struct SessionSummary: Identifiable, Codable, Sendable {
    public var id: SessionID { source.id }
    public let source: SessionSource
    /// Legacy workspace path retained for existing clients.
    public let projectID: String?
    public let stableProjectID: String?
    public let title: String
    public let messageCount: Int
    public let lastActivity: Int64
    public let runState: SessionRunState?
    public let archivedAt: Int64?

    public init(source: SessionSource, projectID: String?, stableProjectID: String?, title: String, messageCount: Int, lastActivity: Int64, runState: SessionRunState?, archivedAt: Int64? = nil) {
        self.source = source
        self.projectID = projectID
        self.stableProjectID = stableProjectID
        self.title = title
        self.messageCount = messageCount
        self.lastActivity = lastActivity
        self.runState = runState
        self.archivedAt = archivedAt
    }
}

public struct ProgressEntry: Codable, Sendable {
    public let id: String
    public let project: String
    public let agent: String
    public let done: String
    public let next: String
    public let issues: String
    public let timestamp: Int64
    public let stableProjectID: String?

    public init(id: String, project: String, agent: String, done: String, next: String, issues: String, timestamp: Int64, stableProjectID: String? = nil) {
        self.id = id; self.project = project; self.agent = agent; self.done = done
        self.next = next; self.issues = issues; self.timestamp = timestamp; self.stableProjectID = stableProjectID
    }
}

public struct StoreStats: Sendable, Equatable {
    public let sessions: Int
    public let messages: Int
    public let databaseBytes: Int64

    public init(sessions: Int, messages: Int, databaseBytes: Int64) {
        self.sessions = sessions
        self.messages = messages
        self.databaseBytes = databaseBytes
    }
}

/// Volume already stored from local transcripts. This is not a provider bill.
public struct AgentUsageRecord: Sendable, Equatable, Identifiable {
    public var agent: String
    public var sessions: Int
    public var messages: Int
    public var characters: Int
    public var id: String { agent }

    public init(agent: String, sessions: Int, messages: Int, characters: Int) {
        self.agent = agent
        self.sessions = sessions
        self.messages = messages
        self.characters = characters
    }
}

struct FileCursor: Equatable {
    var inode: String
    var parserVersion: String
    var observedSize: Int64
    var observedMtimeMS: Int64
    var offset: Int64
    var pending: String
    var lineIndex: Int
    var externalID: String?
    var project: String?
    var ordinals: Bool
    var rejected: Bool
    var runState: String? = nil
}

/// Confined to HandoffService's actor. WAL permits app and MCP processes to share data.
final class SessionStore {
    private static let skippedTitlePrefixes = ["<environment_context>", "# AGENTS.md instructions", "<external_codex_apps_", "Side conversation boundary."]
    private var db: OpaquePointer?
    let deviceID: String
    init(url: URL, deviceID explicitDeviceID: String? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let explicitDeviceID {
            guard let uuid = UUID(uuidString: explicitDeviceID) else { throw CaptureError.invalid("Invalid device ID") }
            deviceID = uuid.uuidString
        } else {
            deviceID = try LocalDeviceIdentity.loadOrCreate(in: url.deletingLastPathComponent())
        }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw CaptureError.invalid("Cannot open local session database.")
        }
        do {
            sqlite3_busy_timeout(db, 10_000)
            try validateSchemaVersion(userVersion())
            try run("PRAGMA journal_mode=WAL")
            try run("PRAGMA foreign_keys=ON")
            try migrate()
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { sqlite3_close(db); db = nil; throw error }
    }
    deinit { sqlite3_close(db) }

    func cursors(path: String? = nil) throws -> [String: FileCursor] {
        var result: [String: FileCursor] = [:]
        let sql = "SELECT path, inode, parser_version, observed_size, observed_mtime_ms, offset, pending, line_index, external_id, project, ordinals, rejected, run_state FROM capture_files" + (path == nil ? "" : " WHERE path=?")
        for row in try rows(sql, path.map { [$0] } ?? []) {
            guard let path = row[0] else { continue }
            result[path] = FileCursor(
                inode: row[1] ?? "",
                parserVersion: row[2] ?? "",
                observedSize: Int64(row[3] ?? "") ?? 0,
                observedMtimeMS: Int64(row[4] ?? "") ?? 0,
                offset: Int64(row[5] ?? "") ?? 0,
                pending: row[6] ?? "",
                lineIndex: Int(row[7] ?? "") ?? 0,
                externalID: row[8],
                project: row[9],
                ordinals: row[10] == "1",
                rejected: row[11] == "1",
                runState: row[12]
            )
        }
        return result
    }

    /// Commits parsed messages and the file cursor together. A shorter full reread keeps the stored history.
    func lastTokenModel(_ path: String) throws -> String {
        try rows("SELECT model FROM token_models WHERE path=?", [path]).first?[0] ?? ""
    }

    private func writeTokens(_ batch: TokenBatch, agent: String, id: String, path: String) throws {
        if !batch.model.isEmpty {
            try run("INSERT OR REPLACE INTO token_models VALUES(?,?)", [path, batch.model])
        }
        for e in batch.events {
            try run("""
                INSERT INTO token_events VALUES(?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(agent,session,event) DO UPDATE SET stamp=excluded.stamp,model=excluded.model,
                input=excluded.input,output=excluded.output,cached=excluded.cached,total=excluded.total,explicit=excluded.explicit
                WHERE excluded.explicit > token_events.explicit OR
                    (excluded.explicit = token_events.explicit AND
                        (excluded.total,excluded.cached) >= (token_events.total,token_events.cached))
                """, [agent,id,e.key,String(e.timestamp),e.model,String(e.input),String(e.output),String(e.cached),String(e.total),e.explicit ? "1" : "0"])
        }
    }

    func tokenUsage() throws -> [TokenRecord] {
        try rows("""
            SELECT agent,session,model,CASE WHEN stamp>0 THEN date(stamp/1000,'unixepoch','localtime') ELSE '' END AS day,
            sum(input),sum(output),sum(cached),sum(total) FROM token_events GROUP BY agent,session,model,day ORDER BY day DESC
            """).map { r in
                TokenRecord(agent: r[0] ?? "", session: r[1] ?? "", model: r[2] ?? "", day: r[3] ?? "",
                            input: Int(r[4] ?? "") ?? 0, output: Int(r[5] ?? "") ?? 0,
                            cached: Int(r[6] ?? "") ?? 0, total: Int(r[7] ?? "") ?? 0)
            }
    }

    func commitCapture(path: String, cursor: FileCursor, session: Session?, fullReplace: Bool, previousAgent: String?, previousExternalID: String?, expectedCursor: FileCursor?, tokens: TokenBatch = TokenBatch(), tokenAgent: String? = nil) throws {
        try run("BEGIN IMMEDIATE")
        do {
            // The file was parsed outside the write transaction. Another process may have
            // committed a newer cursor meanwhile; never apply this stale snapshot.
            guard try cursors(path: path)[path] == expectedCursor else { throw CaptureError.staleCursor }
            if !cursor.rejected {
                let agent = session?.source.id.agent ?? previousAgent
                let externalID = session?.source.id.externalID ?? previousExternalID
                if fullReplace, let agent, let externalID {
                    let baseline = try count(cursor.ordinals
                        ? "SELECT COUNT(*) FROM messages WHERE agent=? AND external_id=? AND source_path=?"
                        : "SELECT COUNT(*) FROM messages WHERE agent=? AND external_id=?",
                        cursor.ordinals ? [agent, externalID, path] : [agent, externalID])
                    if baseline > (session?.messages.count ?? 0) {
                        throw CaptureError.invalid("Session became shorter; retaining stored history: \(path)")
                    }
                }
                if let session {
                    let agent = session.source.id.agent, externalID = session.source.id.externalID
                    let storedStableID = try text("SELECT stable_project_id FROM sessions WHERE agent=? AND external_id=?", [agent, externalID])
                    let storedProject = try text("SELECT project FROM sessions WHERE agent=? AND external_id=?", [agent, externalID])
                    let assignment = try preservedProject(storedPath: storedProject, storedStableID: storedStableID, incomingPath: session.projectID)
                    if fullReplace {
                        if cursor.ordinals {
                            try run("DELETE FROM messages WHERE agent=? AND external_id=? AND source_path=?", [session.source.id.agent, session.source.id.externalID, path])
                        } else {
                            try run("DELETE FROM messages WHERE agent=? AND external_id=?", [session.source.id.agent, session.source.id.externalID])
                        }
                    }
                    try insertMessages(session, path: path)
                    let total = try count("SELECT COUNT(*) FROM messages WHERE agent=? AND external_id=?", [agent, externalID])
                    let activity = Int64(try text("SELECT MAX(timestamp) FROM messages WHERE agent=? AND external_id=?", [agent, externalID]) ?? "") ?? 0
                    let storedTitle = try text("SELECT title FROM sessions WHERE agent=? AND external_id=?", [agent, externalID])
                    let candidates = try titleCandidates(agent: agent, externalID: externalID)
                    // A running transcript is committed before the agent name is reapplied. Keep the current name
                    // so the first user message does not flash in place of it.
                    let title = Self.cleanTitle(session.agentTitle)
                        ?? (storedTitle?.isEmpty == false ? storedTitle : nil)
                        ?? Self.displayTitle(candidates, fallback: externalID)
                    try run("INSERT INTO sessions(agent, external_id, project, title, message_count, activity, source_path, ordinals, stable_project_id, run_state, archived_at) VALUES(?,?,?,?,?,?,?,?,?,?,NULL) ON CONFLICT(agent, external_id) DO UPDATE SET project=excluded.project, title=excluded.title, message_count=excluded.message_count, activity=excluded.activity, source_path=excluded.source_path, ordinals=excluded.ordinals, stable_project_id=excluded.stable_project_id, run_state=excluded.run_state", [agent, externalID, assignment.path, title, String(total), String(activity), path, cursor.ordinals ? "1" : "0", assignment.stableID, session.runState?.rawValue])
                } else if let runState = cursor.runState, let agent, let externalID {
                    try run("UPDATE sessions SET run_state=? WHERE agent=? AND external_id=?", [runState, agent, externalID])
                }
            }
            if let tokenAgent, !cursor.rejected, let id = cursor.externalID {
                if tokenAgent == "grokbuild" {
                    try run("DELETE FROM token_events WHERE agent=? AND session=?", [tokenAgent,id])
                }
                try writeTokens(tokens, agent: tokenAgent, id: id, path: path)
            }
            try writeCursor(path, cursor)
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }

    /// Applies names and project addresses that live outside the transcript.
    /// A missing old directory with one agreed new path keeps the same project. A live directory switch moves only that conversation.
    func applyIdentities(_ items: [AgentSessionIdentity]) throws {
        guard !items.isEmpty else { return }
        var pending: [String: String] = [:]
        for item in items {
            guard let path = item.projectPath, path.hasPrefix("/") else { continue }
            pending["\(item.agent)\n\(item.externalID)"] = try ProjectIdentity.canonicalPath(path)
        }
        try run("BEGIN IMMEDIATE")
        do {
            for item in items {
                guard try text("SELECT agent FROM sessions WHERE agent=? AND external_id=?", [item.agent, item.externalID]) != nil else { continue }
                if let title = Self.cleanTitle(item.title) {
                    try run("UPDATE sessions SET title=? WHERE agent=? AND external_id=?", [title, item.agent, item.externalID])
                }
                if let runState = item.runState {
                    try run("UPDATE sessions SET run_state=? WHERE agent=? AND external_id=?", [runState.rawValue, item.agent, item.externalID])
                }
                guard let canonical = pending["\(item.agent)\n\(item.externalID)"] else { continue }
                try relocate(agent: item.agent, externalID: item.externalID, canonical: canonical, pending: pending)
            }
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }

    /// The transcript keeps the directory from the start of the conversation. A later address change is applied from the agent's current index.
    private func preservedProject(storedPath: String?, storedStableID: String?, incomingPath: String?) throws -> (path: String?, stableID: String?) {
        if storedPath != nil { return (storedPath, storedStableID) }
        guard let incomingPath, !incomingPath.isEmpty else { return (nil, storedStableID) }
        let canonical = try ProjectIdentity.canonicalPath(incomingPath)
        if let existing = try projectID(forWorkspace: canonical) { return (canonical, existing) }
        let created = try ensureWorkspace(path: canonical)
        return (created.path, created.projectID)
    }

    private func relocate(agent: String, externalID: String, canonical: String, pending: [String: String]) throws {
        let storedPath = try text("SELECT project FROM sessions WHERE agent=? AND external_id=?", [agent, externalID])
        let storedStable = try text("SELECT stable_project_id FROM sessions WHERE agent=? AND external_id=?", [agent, externalID])
        if storedPath == canonical { return }
        if let existing = try projectID(forWorkspace: canonical) {
            try run("UPDATE sessions SET project=?, stable_project_id=? WHERE agent=? AND external_id=?", [canonical, existing, agent, externalID])
            try run("UPDATE memories SET stable_project_id=? WHERE agent=? AND external_id=?", [existing, agent, externalID])
            return
        }
        if let storedPath, let storedStable, !FileManager.default.fileExists(atPath: storedPath) {
            let siblings = try rows("SELECT agent, external_id FROM sessions WHERE stable_project_id=? AND NOT (agent=? AND external_id=?)", [storedStable, agent, externalID])
            let agreed = siblings.allSatisfy { row in
                guard let target = pending["\(row[0] ?? "")\n\(row[1] ?? "")"] else { return true }
                return target == canonical
            }
            if agreed {
                try retargetWorkspace(from: storedPath, to: canonical, projectID: storedStable)
                return
            }
        }
        let created = try ensureWorkspace(path: canonical)
        try run("UPDATE sessions SET project=?, stable_project_id=? WHERE agent=? AND external_id=?", [canonical, created.projectID, agent, externalID])
        try run("UPDATE memories SET stable_project_id=? WHERE agent=? AND external_id=?", [created.projectID, agent, externalID])
    }

    private func retargetWorkspace(from old: String, to new: String, projectID: String) throws {
        try run("UPDATE workspaces SET path=? WHERE device_id=? AND path=? AND project_id=?", [new, deviceID, old, projectID])
        try run("UPDATE sessions SET project=? WHERE project=? AND stable_project_id=?", [new, old, projectID])
        for row in try rows("SELECT id, payload FROM progress WHERE project=? AND stable_project_id=?", [old, projectID]) {
            guard let id = row[0], let payload = row[1] else { throw CaptureError.invalid("Progress record is incomplete") }
            let entry = try JSONDecoder().decode(ProgressEntry.self, from: Data(payload.utf8))
            let updated = ProgressEntry(id: entry.id, project: new, agent: entry.agent, done: entry.done, next: entry.next, issues: entry.issues, timestamp: entry.timestamp, stableProjectID: projectID)
            try run("UPDATE progress SET project=?, payload=? WHERE id=?", [new, String(decoding: try JSONEncoder().encode(updated), as: UTF8.self), id])
        }
    }

    func get(_ id: SessionID) throws -> Session? {
        guard let summary = try summary(id) else { return nil }
        let ordinals = try text("SELECT ordinals FROM sessions WHERE agent=? AND external_id=?", [id.agent, id.externalID]) == "1"
        return Session(source: summary.source, projectID: summary.projectID, messages: try messages(id, offset: 0, limit: nil), messageIDsAreOrdinals: ordinals, stableProjectID: summary.stableProjectID, runState: summary.runState)
    }
    func summary(_ id: SessionID) throws -> SessionSummary? {
        try rows("SELECT agent, external_id, project, title, message_count, activity, source_path, stable_project_id, run_state, archived_at FROM sessions WHERE agent=? AND external_id=?", [id.agent, id.externalID]).first.map(summary(from:))
    }
    func messages(_ id: SessionID, offset: Int, limit: Int?) throws -> [SessionMessage] {
        try rows("SELECT message_id, role, content, timestamp FROM messages WHERE agent=? AND external_id=? ORDER BY ordinal, message_id LIMIT ? OFFSET ?", [id.agent, id.externalID, String(limit ?? -1), String(offset)]).map(Self.message(from:))
    }
    func latestMessages(_ id: SessionID, limit: Int, skip: Int) throws -> [SessionMessage] {
        try rows("SELECT message_id, role, content, timestamp FROM messages WHERE agent=? AND external_id=? ORDER BY ordinal DESC, message_id DESC LIMIT ? OFFSET ?", [id.agent, id.externalID, String(limit), String(skip)]).reversed().map(Self.message(from:))
    }

    // MARK: - Direct answers

    /// Saves a ContextWeave direct answer so it outlives the app and is never
    /// wiped by capture re-sync (which rebuilds `messages` from source files).
    func saveAnswer(_ exchange: AnswerExchange, for id: SessionID) throws {
        func ms(_ date: Date?) -> String {
            date.map { String(Int64($0.timeIntervalSince1970 * 1000)) } ?? ""
        }
        try run(
            "INSERT INTO answers(agent, external_id, id, question, answer_agent, answer, failure, created_at, finished_at) VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(agent, external_id, id) DO UPDATE SET question=excluded.question, answer_agent=excluded.answer_agent, answer=excluded.answer, failure=excluded.failure, finished_at=excluded.finished_at",
            [
                id.agent,
                id.externalID,
                exchange.id.uuidString,
                exchange.question,
                exchange.agent,
                exchange.answer ?? "",
                exchange.failure ?? "",
                ms(exchange.finishedAt ?? Date()),
                ms(exchange.finishedAt)
            ]
        )
    }

    /// Direct answers for a session, oldest first.
    func answers(for id: SessionID) throws -> [AnswerExchange] {
        try rows(
            "SELECT id, question, answer_agent, answer, failure, created_at, finished_at FROM answers WHERE agent=? AND external_id=? ORDER BY created_at, rowid",
            [id.agent, id.externalID]
        ).compactMap(Self.answer(from:))
    }

    func recentSuccessfulAnswers(for id: SessionID) throws -> [AnswerExchange] {
        try rows("""
            SELECT id, question, answer_agent, answer, failure, created_at, finished_at FROM answers
            WHERE agent=? AND external_id=? AND COALESCE(failure, '')='' AND answer <> ''
            ORDER BY created_at DESC, rowid DESC LIMIT 4
            """, [id.agent, id.externalID]).compactMap(Self.answer(from:))
    }

    private static func answer(from row: [String?]) -> AnswerExchange? {
        guard let idString = row[0], let uuid = UUID(uuidString: idString), let question = row[1] else { return nil }
        let agent = row[2] ?? ""
        let answer = row[3].flatMap { $0.isEmpty ? nil : $0 }
        let failure = row[4].flatMap { $0.isEmpty ? nil : $0 }
        let finished = row[6].flatMap { Int64($0) }.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
        return AnswerExchange(id: uuid, question: question, agent: agent, answer: answer, failure: failure, finishedAt: finished)
    }
    func memories(project: String, limit: Int = 24) throws -> [ProjectMemory] {
        try rows("SELECT m.kind, m.agent, m.external_id, m.content, m.updated_at, m.stable_project_id, m.id, m.status, m.source_message_id, m.scope FROM memories m LEFT JOIN sessions s ON s.agent=m.agent AND s.external_id=m.external_id WHERE m.status='confirmed' AND (m.scope='global' OR (m.scope='project' AND m.stable_project_id=(SELECT project_id FROM workspaces WHERE device_id=? AND path=?))) ORDER BY CASE m.scope WHEN 'global' THEN 0 ELSE 1 END, m.updated_at DESC LIMIT ?", [deviceID, project, String(limit)]).compactMap(Self.memory(from:))
    }

    func memories(agent: String, externalID: String) throws -> [ProjectMemory] {
        try rows("SELECT kind, agent, external_id, content, updated_at, stable_project_id, id, status, source_message_id, scope FROM memories WHERE agent=? AND external_id=? ORDER BY CASE kind WHEN 'summary' THEN 0 WHEN 'decision' THEN 1 ELSE 2 END, id", [agent, externalID]).compactMap(Self.memory(from:))
    }

    func allMemories(limit: Int = 1000) throws -> [ProjectMemory] {
        try rows("SELECT m.kind, m.agent, m.external_id, m.content, m.updated_at, m.stable_project_id, m.id, m.status, m.source_message_id, m.scope FROM memories m JOIN sessions s ON s.agent=m.agent AND s.external_id=m.external_id WHERE (m.scope != 'session' OR s.archived_at IS NULL) ORDER BY m.updated_at DESC, m.stable_project_id, m.agent, m.external_id, CASE m.kind WHEN 'summary' THEN 0 WHEN 'decision' THEN 1 ELSE 2 END LIMIT ?", [String(limit)]).compactMap(Self.memory(from:))
    }

    func setMemoryStatus(id: String, status: String) throws {
        guard ["confirmed", "rejected", "candidate"].contains(status) else { throw CaptureError.invalid("Invalid memory status") }
        try run("BEGIN IMMEDIATE")
        do {
            if status == "confirmed", try memoryConflicts().contains(where: { $0.candidateID == id }) {
                throw CaptureError.invalid("Resolve this memory's conflicts before confirming it")
            }
            try run("UPDATE memories SET status=? WHERE id=? AND status NOT IN ('checkpoint','superseded')", [status, id])
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }

    func replaceMemory(_ old: String, with new: String) throws {
        try run("BEGIN IMMEDIATE")
        do {
            let valid = try count("""
                SELECT count(*) FROM memories o JOIN memories n ON n.id=?
                WHERE o.id=? AND o.status='confirmed' AND n.status='candidate'
                AND o.kind=n.kind
                AND (o.scope='global' OR o.stable_project_id=n.stable_project_id)
                AND (o.scope!='session' OR (n.scope='session' AND o.agent=n.agent AND o.external_id=n.external_id))
                """, [new, old])
            guard valid == 1 else { throw CaptureError.invalid("Memory pair changed or has incompatible scopes") }
            guard try !memoryConflicts().contains(where: { $0.candidateID == new && $0.confirmedID != old }) else {
                throw CaptureError.invalid("Review the other conflicts before replacing this memory")
            }
            try run("UPDATE memories SET status='superseded' WHERE id=?", [old])
            try run("UPDATE memories SET status='confirmed',scope=(SELECT scope FROM memories WHERE id=?) WHERE id=?", [old,new])
            try run("INSERT INTO memory_replacements VALUES(?,?,unixepoch())", [old,new])
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }

    func evidence(_ id: SessionID, message: String) throws -> SessionMessage? {
        try rows("SELECT message_id,role,content,timestamp FROM messages WHERE agent=? AND external_id=? AND message_id=?", [id.agent,id.externalID,message]).first.map(Self.message(from:))
    }

    func setMemoryScope(id: String, scope: String) throws {
        guard ["global", "project", "session"].contains(scope) else { throw CaptureError.invalid("Invalid memory scope") }
        try run("UPDATE memories SET scope=? WHERE id=? AND status NOT IN ('checkpoint','superseded')", [scope, id])
    }

    private func prefixDigest(_ id: SessionID, count: Int) throws -> String {
        var hash = SHA256()
        var offset = 0
        while offset < count {
            let page = try messages(id, offset: offset, limit: min(100, count - offset))
            guard !page.isEmpty else { throw CaptureError.invalid("Memory source changed") }
            for message in page {
                hash.update(data: try JSONEncoder().encode([message.id, message.role.rawValue, message.content]))
            }
            offset += page.count
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func memoryCoverage(_ id: SessionID) throws -> MemoryCoverage {
        let total = try count("SELECT COUNT(*) FROM messages WHERE agent=? AND external_id=?", [id.agent,id.externalID])
        let dialogue = try count("SELECT COUNT(*) FROM messages WHERE agent=? AND external_id=? AND role IN ('user','assistant')", [id.agent,id.externalID])
        let row = try rows("SELECT covered_count,dialogue_count,last_message_id,prefix_digest,updated_at FROM semantic_coverage WHERE agent=? AND external_id=?", [id.agent,id.externalID]).first
        let checkpoint = try text("SELECT 1 FROM memories WHERE id=?", ["semantic-checkpoint|\(id.agent)|\(id.externalID)"])
        let savedDialogue = Int(row?[1] ?? "") ?? 0
        let pending = checkpoint == nil ? dialogue : max(0, dialogue - savedDialogue)
        guard let row, checkpoint != nil, let covered = row[0].flatMap(Int.init), covered <= total,
              try prefixDigest(id, count: covered) == row[3],
              try messages(id, offset: max(0, covered - 1), limit: 1).first?.id == row[2] else {
            let hasLegacy = try text("SELECT 1 FROM memories WHERE agent=? AND external_id=? AND status='checkpoint' LIMIT 1", [id.agent, id.externalID]) != nil
            return MemoryCoverage(status: hasLegacy ? "unknown" : "missing", reason: row != nil ? "covered_source_changed" : hasLegacy ? "legacy_checkpoint_without_boundary" : "not_extracted", coveredMessages: 0, totalMessages: total, coveredDialogueMessages: 0, totalDialogueMessages: dialogue, lastCoveredMessageID: nil, updatedAt: nil, pendingDialogueMessages: pending, minimumNewMessages: 20, autoUpdate: "off")
        }
        return MemoryCoverage(status: covered == total ? "current" : "stale", reason: covered == total ? "up_to_date" : "new_source_messages", coveredMessages: covered, totalMessages: total, coveredDialogueMessages: savedDialogue, totalDialogueMessages: dialogue, lastCoveredMessageID: row[2], updatedAt: row[4].flatMap(Int64.init), pendingDialogueMessages: pending, minimumNewMessages: 20, autoUpdate: "off")
    }

    func list(project: String? = nil, limit: Int = 200) throws -> [SessionSummary] {
        var conditions = ["archived_at IS NULL"]
        var values: [String?] = []
        if let project {
            conditions.append("stable_project_id=(SELECT project_id FROM workspaces WHERE device_id=? AND path=?)")
            values += [deviceID, project]
        }
        values.append(String(limit))
        let query = "SELECT agent, external_id, project, title, message_count, activity, source_path, stable_project_id, run_state, archived_at FROM sessions WHERE " + conditions.joined(separator: " AND ") + " ORDER BY activity DESC, agent, external_id LIMIT ?"
        return try rows(query, values).map(summary(from:))
    }

    func listArchived(limit: Int = 500) throws -> [SessionSummary] {
        let query = "SELECT agent, external_id, project, title, message_count, activity, source_path, stable_project_id, run_state, archived_at FROM sessions WHERE archived_at IS NOT NULL ORDER BY archived_at DESC, activity DESC, agent, external_id LIMIT ?"
        return try rows(query, [String(limit)]).map(summary(from:))
    }

    func setArchive(_ id: SessionID, archived: Bool) throws {
        try run("BEGIN IMMEDIATE")
        do {
            guard try summary(id) != nil else { throw CaptureError.invalid("Unknown session") }
            let args = [id.agent,id.externalID]
            try run("INSERT INTO archive_choices VALUES(?,?,?,0) ON CONFLICT(agent,external_id) DO UPDATE SET manual=excluded.manual", args + [archived ? "1" : "0"])
            try run("UPDATE sessions SET archived_at=? WHERE agent=? AND external_id=?", [archived ? String(Int64(Date().timeIntervalSince1970 * 1000)) : nil, id.agent, id.externalID])
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }

    func missingSources() throws -> Set<SessionID> {
        try Set(rows("SELECT agent,external_id FROM archive_choices WHERE source=2").compactMap {
            try? SessionID(agent: $0[0] ?? "", externalID: $0[1] ?? "")
        })
    }

    /// Missing logs alone are not evidence that a user archived a conversation.
    @discardableResult
    func reconcileSessions(agent: String, liveExternalIDs: Set<String>, confirmed: Set<String>) throws -> Int {
        try run("BEGIN IMMEDIATE")
        do {
            let stored = try rows("""
                SELECT s.external_id,s.archived_at,c.manual,c.source FROM sessions s
                LEFT JOIN archive_choices c USING(agent,external_id) WHERE s.agent=?
                """, [agent])
            var changed = 0
            let now = String(Int64(Date().timeIntervalSince1970 * 1000))
            for row in stored {
                guard let id = row[0] else { continue }
                let live = liveExternalIDs.contains(id)
                let source = live ? "0" : (confirmed.contains(id) ? "1" : "2")
                let wasArchived = row[1] != nil
                var manual = row[2]
                if live && manual == "0" { manual = nil }
                if (row[3] ?? "0") != source || manual != row[2] {
                    try run("INSERT OR REPLACE INTO archive_choices VALUES(?,?,?,?)", [agent,id,manual,source])
                }
                let archived = manual.map { $0 == "1" } ?? (source == "2" ? wasArchived : source == "1")
                if archived != wasArchived {
                    try run("UPDATE sessions SET archived_at=? WHERE agent=? AND external_id=?", [archived ? now : nil,agent,id])
                    if archived { changed += 1 }
                }
            }
            try run("COMMIT")
            return changed
        } catch { try? run("ROLLBACK"); throw error }
    }
    func projects() throws -> [String] { try workspaces().map(\.path) }
    func projectRecords() throws -> [ProjectRecord] {
        try rows("SELECT id, created_at FROM projects ORDER BY id").compactMap { row in
            guard let id = row[0], let created = row[1].flatMap(Int64.init) else { return nil }
            return ProjectRecord(id: id, createdAtMilliseconds: created)
        }
    }
    func workspaces() throws -> [WorkspaceBinding] {
        try rows("SELECT id, project_id, device_id, path FROM workspaces WHERE device_id=? ORDER BY path", [deviceID]).compactMap { row in
            guard let id = row[0], let project = row[1], let device = row[2], let path = row[3] else { return nil }
            return WorkspaceBinding(id: id, projectID: project, deviceID: device, path: path)
        }
    }
    func projectID(forWorkspace path: String) throws -> String? {
        try text("SELECT project_id FROM workspaces WHERE device_id=? AND path=?", [deviceID, path])
    }
    private func ensureWorkspace(path: String) throws -> WorkspaceBinding {
        if let row = try rows("SELECT id, project_id FROM workspaces WHERE device_id=? AND path=?", [deviceID, path]).first,
           let id = row[0], let project = row[1] {
            return WorkspaceBinding(id: id, projectID: project, deviceID: deviceID, path: path)
        }
        let projectID = UUID().uuidString, workspaceID = UUID().uuidString
        try run("INSERT INTO projects(id,created_at) VALUES(?,?)", [projectID, String(Int64(Date().timeIntervalSince1970 * 1000))])
        try run("INSERT INTO workspaces(id,device_id,path,project_id) VALUES(?,?,?,?)", [workspaceID, deviceID, path, projectID])
        return WorkspaceBinding(id: workspaceID, projectID: projectID, deviceID: deviceID, path: path)
    }
    func bindWorkspace(path: String, projectID: String, expectedPreviousProjectID: String? = nil) throws -> WorkspaceBinding {
        try run("BEGIN IMMEDIATE")
        do {
            guard try text("SELECT id FROM projects WHERE id=?", [projectID]) != nil else { throw CaptureError.invalid("Unknown project ID") }
            if let existing = try self.projectID(forWorkspace: path) {
                if existing != projectID {
                    guard expectedPreviousProjectID == existing else { throw CaptureError.invalid("Workspace is already bound to a different project; provide its current project ID to explicitly reassign it.") }
                    guard try count("SELECT COUNT(*) FROM workspaces WHERE project_id=?", [existing]) == 1 else { throw CaptureError.invalid("Cannot reassign a workspace from a project with multiple bindings; no data was moved.") }
                    // Reassign the sole workspace and its records in one transaction.
                    try run("UPDATE workspaces SET project_id=? WHERE device_id=? AND path=?", [projectID, deviceID, path])
                    try run("UPDATE sessions SET stable_project_id=? WHERE stable_project_id=?", [projectID, existing])
                    for row in try rows("SELECT id,payload FROM progress WHERE stable_project_id=?", [existing]) {
                        guard let id = row[0], let payload = row[1] else { throw CaptureError.invalid("Progress record is incomplete") }
                        let entry = try JSONDecoder().decode(ProgressEntry.self, from: Data(payload.utf8))
                        let updated = ProgressEntry(id: entry.id, project: entry.project, agent: entry.agent, done: entry.done, next: entry.next, issues: entry.issues, timestamp: entry.timestamp, stableProjectID: projectID)
                        try run("UPDATE progress SET stable_project_id=?,payload=? WHERE id=?", [projectID, String(decoding: try JSONEncoder().encode(updated), as: UTF8.self), id])
                    }
                }
            } else {
                try run("INSERT INTO workspaces(id,device_id,path,project_id) VALUES(?,?,?,?)", [UUID().uuidString, deviceID, path, projectID])
            }
            guard let result = try workspaces().first(where: { $0.path == path }) else { throw CaptureError.invalid("Cannot read workspace binding") }
            try run("COMMIT")
            return result
        } catch { try? run("ROLLBACK"); throw error }
    }
    func stats(databaseURL: URL) throws -> StoreStats {
        let sessions = try count("SELECT COUNT(*) FROM sessions WHERE archived_at IS NULL", [])
        let messages = try count("SELECT COUNT(*) FROM messages", [])
        let bytes = [databaseURL.path, databaseURL.path + "-wal"].reduce(Int64(0)) { total, path in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attributes[.size] as? NSNumber else { return total }
            return total + size.int64Value
        }
        return StoreStats(sessions: sessions, messages: messages, databaseBytes: bytes)
    }

    func usageByAgent() throws -> [AgentUsageRecord] {
        let sessionRows = try rows("SELECT agent, COUNT(*), COALESCE(SUM(message_count), 0) FROM sessions WHERE archived_at IS NULL GROUP BY agent")
        let characterRows = try rows("SELECT m.agent, COALESCE(SUM(LENGTH(m.content)), 0) FROM messages m JOIN sessions s ON s.agent = m.agent AND s.external_id = m.external_id WHERE s.archived_at IS NULL GROUP BY m.agent")
        let characters = Dictionary(uniqueKeysWithValues: characterRows.compactMap { row -> (String, Int)? in
            guard let agent = row[0] else { return nil }
            return (agent, Int(row[1] ?? "") ?? 0)
        })
        return sessionRows.compactMap { row in
            guard let agent = row[0], !agent.isEmpty else { return nil }
            return AgentUsageRecord(agent: agent, sessions: Int(row[1] ?? "") ?? 0, messages: Int(row[2] ?? "") ?? 0, characters: characters[agent] ?? 0)
        }.sorted { $0.agent < $1.agent }
    }

    /// Captured usage for one agent, bucketed by local day and rolled up to the selected
    /// day/month/year window. Archived sessions are excluded, matching `usageByAgent`.
    func usageTrend(
        agent: String,
        granularity: UsageGranularity,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> [AgentUsagePoint] {
        trendPoints(
            daily: try dailyUsage(agent: agent),
            granularity: granularity,
            now: now,
            calendar: calendar
        )
    }

    /// Computes all three chart windows from one database read.
    func usageTrends(
        agent: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> AgentUsageTrends {
        let daily = try dailyUsage(agent: agent)
        return AgentUsageTrends(
            day: trendPoints(daily: daily, granularity: .day, now: now, calendar: calendar),
            month: trendPoints(daily: daily, granularity: .month, now: now, calendar: calendar),
            year: trendPoints(daily: daily, granularity: .year, now: now, calendar: calendar)
        )
    }

    private func dailyUsage(agent: String) throws -> [String: (sessions: Int, messages: Int, characters: Int)] {
        let sessionRows = try rows(
            """
            SELECT strftime('%Y-%m-%d', activity / 1000, 'unixepoch', 'localtime') AS day, COUNT(*)
            FROM sessions
            WHERE agent = ? AND archived_at IS NULL AND activity > 0
            GROUP BY day
            """,
            [agent]
        )
        let messageRows = try rows(
            """
            SELECT strftime('%Y-%m-%d', COALESCE(m.timestamp, s.activity) / 1000, 'unixepoch', 'localtime') AS day,
                   COUNT(*), COALESCE(SUM(LENGTH(m.content)), 0)
            FROM messages m
            JOIN sessions s ON s.agent = m.agent AND s.external_id = m.external_id
            WHERE m.agent = ? AND s.archived_at IS NULL
              AND COALESCE(m.timestamp, s.activity) > 0
            GROUP BY day
            """,
            [agent]
        )

        var daily: [String: (sessions: Int, messages: Int, characters: Int)] = [:]
        for row in sessionRows {
            guard let day = row[0], !day.isEmpty else { continue }
            var current = daily[day] ?? (0, 0, 0)
            current.sessions += Int(row[1] ?? "") ?? 0
            daily[day] = current
        }
        for row in messageRows {
            guard let day = row[0], !day.isEmpty else { continue }
            var current = daily[day] ?? (0, 0, 0)
            current.messages += Int(row[1] ?? "") ?? 0
            current.characters += Int(row[2] ?? "") ?? 0
            daily[day] = current
        }
        return daily
    }

    private func trendPoints(
        daily: [String: (sessions: Int, messages: Int, characters: Int)],
        granularity: UsageGranularity,
        now: Date,
        calendar: Calendar
    ) -> [AgentUsagePoint] {
        var buckets: [String: (sessions: Int, messages: Int, characters: Int)] = [:]
        for (day, value) in daily {
            let key: String
            switch granularity {
            case .day: key = day
            case .month: key = String(day.prefix(7))
            case .year: key = String(day.prefix(4))
            }
            var current = buckets[key] ?? (0, 0, 0)
            current.sessions += value.sessions
            current.messages += value.messages
            current.characters += value.characters
            buckets[key] = current
        }

        return trendBuckets(granularity: granularity, now: now, calendar: calendar).map { item in
            let value = buckets[item.key] ?? (0, 0, 0)
            return AgentUsagePoint(
                bucket: item.date,
                sessions: value.sessions,
                messages: value.messages,
                characters: value.characters
            )
        }
    }

    private func trendBuckets(
        granularity: UsageGranularity,
        now: Date,
        calendar: Calendar
    ) -> [(key: String, date: Date)] {
        let offsets = (0..<granularity.pointCount).reversed()
        switch granularity {
        case .day:
            let today = calendar.startOfDay(for: now)
            return offsets.compactMap { offset in
                guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                return (
                    String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
                    date
                )
            }
        case .month:
            var parts = calendar.dateComponents([.year, .month], from: now)
            parts.day = 1
            parts.hour = 0
            parts.minute = 0
            parts.second = 0
            guard let current = calendar.date(from: parts) else { return [] }
            return offsets.compactMap { offset in
                guard let date = calendar.date(byAdding: .month, value: -offset, to: current) else { return nil }
                let value = calendar.dateComponents([.year, .month], from: date)
                return (String(format: "%04d-%02d", value.year ?? 0, value.month ?? 0), date)
            }
        case .year:
            let currentYear = calendar.component(.year, from: now)
            return offsets.compactMap { offset in
                let year = currentYear - offset
                guard let date = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else { return nil }
                return (String(format: "%04d", year), date)
            }
        }
    }

    @discardableResult
    func log(_ entry: ProgressEntry) throws -> ProgressEntry {
        try run("BEGIN IMMEDIATE")
        do {
            let binding = try ensureWorkspace(path: entry.project)
            let saved = ProgressEntry(id: entry.id, project: entry.project, agent: entry.agent, done: entry.done, next: entry.next, issues: entry.issues, timestamp: entry.timestamp, stableProjectID: binding.projectID)
            try run("INSERT INTO progress(id,project,payload,timestamp,stable_project_id) VALUES(?,?,?,?,?)", [saved.id, saved.project, String(decoding: try JSONEncoder().encode(saved), as: UTF8.self), String(saved.timestamp), binding.projectID])
            try run("COMMIT")
            return saved
        } catch { try? run("ROLLBACK"); throw error }
    }
    func progress(project: String) throws -> [ProgressEntry] {
        try rows("SELECT payload, stable_project_id FROM progress WHERE stable_project_id=(SELECT project_id FROM workspaces WHERE device_id=? AND path=?) ORDER BY timestamp DESC LIMIT 5", [deviceID, project]).map {
            let entry = try JSONDecoder().decode(ProgressEntry.self, from: Data(($0[0] ?? "").utf8))
            return ProgressEntry(id: entry.id, project: entry.project, agent: entry.agent, done: entry.done, next: entry.next, issues: entry.issues, timestamp: entry.timestamp, stableProjectID: $0[1])
        }
    }

    private func validateSchemaVersion(_ version: Int) throws {
        guard version <= 16 else { throw CaptureError.invalid("Database schema version \(version) is newer than this application supports.") }
        if version == 16 {
            // Only the short-lived answers preview is compatible with v15.
            let expected: Set<String> = ["agent","external_id","id","question","answer_agent","answer","failure","created_at","finished_at"]
            guard try columns("answers") == expected,
                  try columns("sessions").contains("stable_project_id"),
                  try columns("semantic_preferences").contains("mode") else {
                throw CaptureError.invalid("Unrecognized database schema version 16")
            }
        }
    }

    private func migrate() throws {
        try run("BEGIN IMMEDIATE")
        do {
            let version = try userVersion()
            try validateSchemaVersion(version)
            if version < 2 {
                if try columns("sessions").contains("payload") { try migratePayload() }
                try createSchema()
                if try !columns("capture_files").contains("offset") {
                    try run("DROP TABLE IF EXISTS capture_files")
                    try createCaptureTable()
                }
            } else {
                try createSchema()
            }
            if version < 3 {
                try run("CREATE INDEX IF NOT EXISTS progress_project_timestamp ON progress(project, timestamp DESC)")
                try run("CREATE INDEX IF NOT EXISTS messages_session_timestamp ON messages(agent, external_id, timestamp DESC)")
                try run("PRAGMA user_version = 3")
            }
            if version < 4 {
                try run("CREATE TABLE projects(id TEXT PRIMARY KEY NOT NULL, created_at INTEGER NOT NULL)")
                try run("CREATE TABLE devices(id TEXT PRIMARY KEY NOT NULL)")
                try run("CREATE TABLE workspaces(id TEXT PRIMARY KEY NOT NULL, device_id TEXT NOT NULL REFERENCES devices(id), path TEXT NOT NULL, project_id TEXT NOT NULL REFERENCES projects(id), UNIQUE(device_id,path))")
                try run("INSERT INTO devices(id) VALUES(?)", [deviceID])
                try run("ALTER TABLE sessions ADD COLUMN stable_project_id TEXT REFERENCES projects(id)")
                try run("ALTER TABLE progress ADD COLUMN stable_project_id TEXT REFERENCES projects(id)")
                let paths = try rows("SELECT project FROM sessions WHERE project IS NOT NULL UNION SELECT project FROM progress").compactMap { $0[0] }
                for path in paths {
                    let canonical = try ProjectIdentity.canonicalPath(path)
                    let binding = try ensureWorkspace(path: canonical)
                    try run("UPDATE sessions SET project=?, stable_project_id=? WHERE project=?", [canonical, binding.projectID, path])
                    for row in try rows("SELECT id,payload FROM progress WHERE project=?", [path]) {
                        guard let id = row[0], let payload = row[1] else { throw CaptureError.invalid("Progress record is incomplete") }
                        let entry = try JSONDecoder().decode(ProgressEntry.self, from: Data(payload.utf8))
                        let updated = ProgressEntry(id: entry.id, project: canonical, agent: entry.agent, done: entry.done, next: entry.next, issues: entry.issues, timestamp: entry.timestamp, stableProjectID: binding.projectID)
                        try run("UPDATE progress SET project=?,stable_project_id=?,payload=? WHERE id=?", [canonical, binding.projectID, String(decoding: try JSONEncoder().encode(updated), as: UTF8.self), id])
                    }
                }
                try run("CREATE INDEX sessions_stable_project_activity ON sessions(stable_project_id, activity DESC)")
                try run("CREATE INDEX progress_stable_project_timestamp ON progress(stable_project_id, timestamp DESC)")
                try run("PRAGMA user_version = 4")
            } else {
                try run("INSERT OR IGNORE INTO devices(id) VALUES(?)", [deviceID])
            }
            if version < 5 {
                // Old processes must not silently insert path-only rows after migration.
                try run("CREATE TRIGGER IF NOT EXISTS sessions_project_insert_guard BEFORE INSERT ON sessions WHEN NEW.project IS NOT NULL AND (NEW.stable_project_id IS NULL OR NOT EXISTS(SELECT 1 FROM workspaces WHERE path=NEW.project AND project_id=NEW.stable_project_id)) BEGIN SELECT RAISE(ABORT,'Workspace binding required; restart the older process'); END")
                try run("CREATE TRIGGER IF NOT EXISTS sessions_project_update_guard BEFORE UPDATE ON sessions WHEN NEW.project IS NOT NULL AND (NEW.stable_project_id IS NULL OR NOT EXISTS(SELECT 1 FROM workspaces WHERE path=NEW.project AND project_id=NEW.stable_project_id)) BEGIN SELECT RAISE(ABORT,'Workspace binding required; restart the older process'); END")
                try run("CREATE TRIGGER IF NOT EXISTS progress_project_insert_guard BEFORE INSERT ON progress WHEN NEW.stable_project_id IS NULL OR NOT EXISTS(SELECT 1 FROM workspaces WHERE path=NEW.project AND project_id=NEW.stable_project_id) BEGIN SELECT RAISE(ABORT,'Workspace binding required; restart the older process'); END")
                try run("PRAGMA user_version = 5")
            }
            if version < 6 {
                if try !columns("sessions").contains("run_state") { try run("ALTER TABLE sessions ADD COLUMN run_state TEXT") }
                if try !columns("capture_files").contains("run_state") { try run("ALTER TABLE capture_files ADD COLUMN run_state TEXT") }
                try run("PRAGMA user_version = 6")
            }
            if version < 7 {
                if try !columns("sessions").contains("archived_at") { try run("ALTER TABLE sessions ADD COLUMN archived_at INTEGER") }
                try run("PRAGMA user_version = 7")
            }
            if version < 9 {
                if try !columns("memories").contains("status") { try run("ALTER TABLE memories ADD COLUMN status TEXT NOT NULL DEFAULT 'candidate'") }
                if try !columns("memories").contains("source_message_id") { try run("ALTER TABLE memories ADD COLUMN source_message_id TEXT") }
                try run("UPDATE memories SET status='checkpoint' WHERE kind='summary'")
                try run("CREATE TABLE IF NOT EXISTS memory_processed(agent TEXT NOT NULL, external_id TEXT NOT NULL, message_id TEXT NOT NULL, PRIMARY KEY(agent,external_id,message_id))")
            }
            if version < 10 {
                if try !columns("memories").contains("scope") { try run("ALTER TABLE memories ADD COLUMN scope TEXT NOT NULL DEFAULT 'session'") }
                // Preserve the prior project-wide behavior only for already confirmed records.
                try run("UPDATE memories SET scope='project' WHERE status='confirmed'")
            }
            // Keep the original schema for existing databases and older helpers.
            // Capture no longer schedules work in these legacy tables.
            if version < 11 {
                try run("CREATE TABLE IF NOT EXISTS memory_jobs(agent TEXT NOT NULL, external_id TEXT NOT NULL, PRIMARY KEY(agent,external_id))")
            }
            if version < 8 { try run("PRAGMA user_version = 8") }
            if version < 9 { try run("PRAGMA user_version = 9") }
            if version < 10 { try run("PRAGMA user_version = 10") }
            if version < 11 { try run("PRAGMA user_version = 11") }
            if version < 12 {
                try run("CREATE TABLE IF NOT EXISTS semantic_batches(agent TEXT, external_id TEXT, position INTEGER, digest TEXT NOT NULL, checkpoint TEXT NOT NULL, PRIMARY KEY(agent,external_id,position))")
                try run("CREATE TABLE IF NOT EXISTS semantic_watch(agent TEXT, external_id TEXT, endpoint TEXT NOT NULL, model TEXT NOT NULL, dirty INTEGER DEFAULT 1, revision INTEGER DEFAULT 0, failures INTEGER DEFAULT 0, retry_at INTEGER DEFAULT 0, PRIMARY KEY(agent,external_id))")
                try run("CREATE TABLE IF NOT EXISTS memory_replacements(old_id TEXT PRIMARY KEY, new_id TEXT NOT NULL, changed_at INTEGER NOT NULL)")
                try run("PRAGMA user_version = 12")
            }
            if version < 13 {
                try run("CREATE TABLE IF NOT EXISTS memory_conflicts(candidate_id TEXT NOT NULL, confirmed_id TEXT NOT NULL, reason TEXT NOT NULL, relation TEXT NOT NULL, dismissed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(candidate_id,confirmed_id))")
                try run("CREATE TABLE IF NOT EXISTS memory_conflict_checks(digest TEXT PRIMARY KEY NOT NULL)")
                try run("PRAGMA user_version = 13")
            }
            if version < 14 {
                try run("CREATE TABLE IF NOT EXISTS semantic_coverage(agent TEXT, external_id TEXT, covered_count INTEGER NOT NULL, dialogue_count INTEGER NOT NULL, last_message_id TEXT NOT NULL, prefix_digest TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY(agent,external_id))")
                try run("PRAGMA user_version = 14")
            }
            if version < 15 {
                try run("CREATE TABLE IF NOT EXISTS semantic_preferences(agent TEXT NOT NULL,external_id TEXT NOT NULL,mode TEXT NOT NULL CHECK(mode IN ('enabled','disabled')),PRIMARY KEY(agent,external_id))")
                if try !columns("semantic_watch").contains("enabled") {
                    try run("ALTER TABLE semantic_watch ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1")
                }
                // Existing opt-ins stay explicit; absent subscriptions become inheritance.
                try run("INSERT OR IGNORE INTO semantic_preferences SELECT agent,external_id,'enabled' FROM semantic_watch WHERE enabled=1")
                try run("PRAGMA user_version = 15")
            }
            // createSchema() creates the additive answers table. No core schema
            // change is required; the 0.1.5 helper rejects versions above 15.
            if version == 16 { try run("PRAGMA user_version = 15") }
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }
    private func migratePayload() throws {
        try run("DROP INDEX IF EXISTS sessions_project_activity")
        try run("ALTER TABLE sessions RENAME TO sessions_legacy")
        try createSessionTables()
        for row in try rows("SELECT payload FROM sessions_legacy") {
            guard let payload = row[0] else { continue }
            let session = try JSONDecoder().decode(Session.self, from: Data(payload.utf8))
            try insertMessages(session, path: session.source.sourcePath)
            let activity = session.messages.compactMap(\.timestampMilliseconds).max() ?? 0
            try run("INSERT INTO sessions(agent, external_id, project, title, message_count, activity, source_path, ordinals) VALUES(?,?,?,?,?,?,?,?)", [session.source.id.agent, session.source.id.externalID, session.projectID, Self.displayTitle(session.messages, fallback: session.source.id.externalID), String(session.messages.count), String(activity), session.source.sourcePath, session.messageIDsAreOrdinals == true ? "1" : "0"])
        }
        try run("DROP TABLE sessions_legacy")
    }
    private func createSchema() throws {
        try run("CREATE TABLE IF NOT EXISTS token_events(agent TEXT, session TEXT, event TEXT, stamp INTEGER, model TEXT, input INTEGER, output INTEGER, cached INTEGER, total INTEGER, explicit INTEGER, PRIMARY KEY(agent,session,event))")
        try run("CREATE TABLE IF NOT EXISTS token_models(path TEXT PRIMARY KEY, model TEXT)")
        try run("CREATE TABLE IF NOT EXISTS archive_choices(agent TEXT, external_id TEXT, manual INTEGER, source INTEGER, PRIMARY KEY(agent,external_id))")
        try createSessionTables()
        try run("CREATE INDEX IF NOT EXISTS sessions_project_activity ON sessions(project, activity DESC)")
        try run("CREATE INDEX IF NOT EXISTS messages_session_order ON messages(agent, external_id, ordinal)")
        try run("CREATE INDEX IF NOT EXISTS messages_source ON messages(source_path)")
        try createCaptureTable()
        try run("CREATE TABLE IF NOT EXISTS progress(id TEXT PRIMARY KEY, project TEXT NOT NULL, payload TEXT NOT NULL, timestamp INTEGER NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS memories(id TEXT PRIMARY KEY NOT NULL, stable_project_id TEXT NOT NULL, agent TEXT NOT NULL, external_id TEXT NOT NULL, kind TEXT NOT NULL, content TEXT NOT NULL, updated_at INTEGER NOT NULL)")
        try run("CREATE INDEX IF NOT EXISTS memories_project_updated ON memories(stable_project_id, updated_at DESC)")
        try run("CREATE INDEX IF NOT EXISTS memories_session ON memories(agent, external_id)")
    }
    private func createSessionTables() throws {
        try run("CREATE TABLE IF NOT EXISTS sessions(agent TEXT NOT NULL, external_id TEXT NOT NULL, project TEXT, title TEXT NOT NULL, message_count INTEGER NOT NULL, activity INTEGER NOT NULL, source_path TEXT NOT NULL, ordinals INTEGER NOT NULL, archived_at INTEGER, PRIMARY KEY(agent, external_id))")
        try run("CREATE TABLE IF NOT EXISTS messages(agent TEXT NOT NULL, external_id TEXT NOT NULL, message_id TEXT NOT NULL, source_path TEXT NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL, timestamp INTEGER, ordinal INTEGER NOT NULL, PRIMARY KEY(agent, external_id, message_id))")
        // ContextWeave-authored direct answers. Separate from `messages` on
        // purpose: capture re-sync deletes and re-inserts `messages` from the
        // agent's source file, so answers kept there would be wiped. This table
        // is the host-owned record that keeps a conversation complete.
        try run("CREATE TABLE IF NOT EXISTS answers(agent TEXT NOT NULL, external_id TEXT NOT NULL, id TEXT NOT NULL, question TEXT NOT NULL, answer_agent TEXT NOT NULL, answer TEXT, failure TEXT, created_at INTEGER NOT NULL, finished_at INTEGER, PRIMARY KEY(agent, external_id, id))")
        try run("CREATE INDEX IF NOT EXISTS answers_session ON answers(agent, external_id, created_at)")
    }
    private func createCaptureTable() throws {
        try run("CREATE TABLE IF NOT EXISTS capture_files(path TEXT PRIMARY KEY, inode TEXT NOT NULL, parser_version TEXT NOT NULL, observed_size INTEGER NOT NULL, observed_mtime_ms INTEGER NOT NULL, offset INTEGER NOT NULL, pending TEXT NOT NULL, line_index INTEGER NOT NULL, external_id TEXT, project TEXT, ordinals INTEGER NOT NULL, rejected INTEGER NOT NULL)")
    }
    private func writeCursor(_ path: String, _ cursor: FileCursor) throws {
        try run("INSERT INTO capture_files(path, inode, parser_version, observed_size, observed_mtime_ms, offset, pending, line_index, external_id, project, ordinals, rejected, run_state) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(path) DO UPDATE SET inode=excluded.inode, parser_version=excluded.parser_version, observed_size=excluded.observed_size, observed_mtime_ms=excluded.observed_mtime_ms, offset=excluded.offset, pending=excluded.pending, line_index=excluded.line_index, external_id=excluded.external_id, project=excluded.project, ordinals=excluded.ordinals, rejected=excluded.rejected, run_state=excluded.run_state", [path, cursor.inode, cursor.parserVersion, String(cursor.observedSize), String(cursor.observedMtimeMS), String(cursor.offset), cursor.pending, String(cursor.lineIndex), cursor.externalID, cursor.project, cursor.ordinals ? "1" : "0", cursor.rejected ? "1" : "0", cursor.runState])
    }
    private func insertMessages(_ session: Session, path: String) throws {
        let sql = "INSERT INTO messages(agent, external_id, message_id, source_path, role, content, timestamp, ordinal) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(agent, external_id, message_id) DO UPDATE SET source_path=excluded.source_path, role=excluded.role, content=excluded.content, timestamp=excluded.timestamp, ordinal=CASE WHEN excluded.agent='claude' THEN messages.ordinal ELSE excluded.ordinal END"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error() }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for message in session.messages {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            let values = [session.source.id.agent, session.source.id.externalID, message.id, path, message.role.rawValue, message.content]
            for (offset, value) in values.enumerated() {
                let result = value.withCString { sqlite3_bind_text(stmt, Int32(offset + 1), $0, Int32(value.utf8.count), transient) }
                if result != SQLITE_OK { throw error() }
            }
            let timestampResult = message.timestampMilliseconds.map { sqlite3_bind_text(stmt, 7, String($0), -1, transient) } ?? sqlite3_bind_null(stmt, 7)
            if timestampResult != SQLITE_OK || sqlite3_bind_text(stmt, 8, String(message.sourceOrdinal ?? Self.ordinal(of: message.id)), -1, transient) != SQLITE_OK { throw error() }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw error() }
        }
    }
    private func titleCandidates(agent: String, externalID: String) throws -> [SessionMessage] {
        try rows("SELECT role, substr(content, 1, 200) FROM messages WHERE agent=? AND external_id=? ORDER BY ordinal, message_id LIMIT 80", [agent, externalID]).map {
            SessionMessage(id: "", role: SessionMessage.Role(rawValue: $0[0] ?? "") ?? .system, content: $0[1] ?? "", timestampMilliseconds: nil)
        }
    }
    static func cleanTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let collapsed = title.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(100))
    }

    private static func displayTitle(_ messages: [SessionMessage], fallback: String) -> String {
        let title = messages.first { message in
            let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return message.role == .user && !skippedTitlePrefixes.contains { text.hasPrefix($0) }
        }?.content ?? fallback
        return String(title.prefix(100))
    }
    private static func ordinal(of id: String) -> Int {
        let parts = id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let major = Int(parts.first ?? "") ?? 0
        let minor = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        return major * 1000 + minor
    }
    private static func memory(from row: [String?]) -> ProjectMemory? {
        guard let kind = row[0], let agent = row[1], let externalID = row[2], let content = row[3] else { return nil }
        return ProjectMemory(kind: kind, agent: agent, externalID: externalID, stableProjectID: row[5] ?? "", content: content, updatedAt: Int64(row[4] ?? "") ?? 0, id: row[6] ?? "", status: row[7] ?? "candidate", sourceMessageID: row[8], scope: row[9] ?? "session")
    }
    private static func message(from row: [String?]) -> SessionMessage {
        SessionMessage(id: row[0] ?? "", role: SessionMessage.Role(rawValue: row[1] ?? "") ?? .system, content: row[2] ?? "", timestampMilliseconds: row[3].flatMap(Int64.init))
    }
    private func summary(from row: [String?]) throws -> SessionSummary {
        let externalID = row[1] ?? ""
        return SessionSummary(source: SessionSource(id: try SessionID(agent: row[0] ?? "", externalID: externalID), sourcePath: row[6] ?? ""), projectID: row[2], stableProjectID: row[7], title: row[3] ?? externalID, messageCount: Int(row[4] ?? "") ?? 0, lastActivity: Int64(row[5] ?? "") ?? 0, runState: row[8].flatMap(SessionRunState.init(rawValue:)), archivedAt: row[9].flatMap(Int64.init))
    }
    private func userVersion() throws -> Int { Int(try text("PRAGMA user_version") ?? "") ?? 0 }
    private func columns(_ table: String) throws -> Set<String> { try Set(rows("PRAGMA table_info(\(table))").compactMap { $0[1] }) }
    private func count(_ sql: String, _ args: [String?]) throws -> Int { Int(try text(sql, args) ?? "") ?? 0 }
    private func text(_ sql: String, _ args: [String?] = []) throws -> String? { try rows(sql, args).first?.first ?? nil }
    private func statement(_ sql: String, _ args: [String?]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in args.enumerated() {
            let result = value.map { text in text.withCString { sqlite3_bind_text(stmt, Int32(offset + 1), $0, Int32(text.utf8.count), transient) } } ?? sqlite3_bind_null(stmt, Int32(offset + 1))
            if result != SQLITE_OK { sqlite3_finalize(stmt); throw error() }
        }
        return stmt
    }
    private func run(_ sql: String, _ args: [String?] = []) throws {
        let stmt = try statement(sql, args); defer { sqlite3_finalize(stmt) }
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW { result = sqlite3_step(stmt) }
        guard result == SQLITE_DONE else { throw error() }
    }
    private func rows(_ sql: String, _ args: [String?] = []) throws -> [[String?]] {
        let stmt = try statement(sql, args); defer { sqlite3_finalize(stmt) }
        var out: [[String?]] = []
        while true {
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { return out }
            guard result == SQLITE_ROW else { throw error() }
            out.append((0..<sqlite3_column_count(stmt)).map { column in
                sqlite3_column_type(stmt, column) == SQLITE_NULL ? nil : sqlite3_column_text(stmt, column).map { String(decoding: UnsafeBufferPointer(start: $0, count: Int(sqlite3_column_bytes(stmt, column))), as: UTF8.self) }
            })
        }
    }
    private func error() -> CaptureError { .invalid(String(cString: sqlite3_errmsg(db))) }
}

extension SessionStore {
    func memoryConflicts() throws -> [MemoryConflict] {
        try rows("""
            SELECT c.candidate_id,c.confirmed_id,c.reason,c.relation FROM memory_conflicts c
            JOIN memories n ON n.id=c.candidate_id JOIN memories o ON o.id=c.confirmed_id
            WHERE c.dismissed=0 AND n.status='candidate' AND o.status='confirmed' AND n.kind=o.kind
            AND (o.scope='global' OR (o.stable_project_id=n.stable_project_id AND
                (o.scope='project' OR (o.scope='session' AND o.agent=n.agent AND o.external_id=n.external_id))))
            ORDER BY c.candidate_id,c.confirmed_id
            """).map { MemoryConflict(candidateID: $0[0]!, confirmedID: $0[1]!, reason: $0[2]!, relation: $0[3]!) }
    }

    func dismissConflict(_ conflict: MemoryConflict) throws {
        try run("UPDATE memory_conflicts SET dismissed=1 WHERE candidate_id=? AND confirmed_id=?", [conflict.candidateID,conflict.confirmedID])
    }
}
