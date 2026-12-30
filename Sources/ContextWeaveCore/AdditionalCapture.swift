import Foundation
import CSQLite
import CryptoKit

/// A read-only snapshot of an agent's own SQLite database. Never run migrations here.
final class AgentDatabase {
    private let db: OpaquePointer
    init(_ url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw CaptureError.invalid("Cannot open agent database")
        }
        db = handle
        sqlite3_busy_timeout(db, 1000)
        try query("BEGIN") { _ in }
    }
    deinit { sqlite3_close(db) }

    func query(_ sql: String, _ id: String? = nil, visit: ([String]) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw CaptureError.invalid("Unsupported agent database schema")
        }
        defer { sqlite3_finalize(statement) }
        if let id {
            guard sqlite3_bind_text(statement, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw CaptureError.invalid("Cannot select agent session") }
        }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw CaptureError.invalid("Cannot read agent database") }
            try visit((0..<sqlite3_column_count(statement)).map { index in
                sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
            })
        }
    }

    func columns(_ table: String) throws -> Set<String> {
        var fields = Set<String>()
        try query("PRAGMA table_info(\(table))") { fields.insert($0[1]) }
        return fields
    }

    func archivedCursorIDs() throws -> Set<String> {
        var ids = Set<String>()
        if try columns("composerHeaders").contains("isArchived") {
            try query("SELECT composerId FROM composerHeaders WHERE isArchived=1") { ids.insert($0[0]) }
        }
        return ids
    }

    func capture(agent: String, url: URL, known: [String: FileCursor], store: SessionStore, report: inout CaptureReport) throws {
        let sessionFields = try columns("session")
        let archive = sessionFields.contains("time_archived") ? "s.time_archived" : "NULL"
        let parents = sessionFields.contains("parent_id") ? "WHERE s.parent_id IS NULL OR s.parent_id=''" : ""
        let messageFields = try columns("message")
        let order = messageFields.contains("sequence") ? "m.sequence," : ""
        let updated = messageFields.contains("time_updated") ? "time_updated" : "time_created"
        var active = Set<String>(), archived = Set<String>()
        try query("""
            SELECT s.id,s.directory,s.title,s.time_updated,\(archive),m.latest,m.n,p.latest,p.n
            FROM session s LEFT JOIN (SELECT session_id,max(\(updated)) latest,count(*) n FROM message GROUP BY session_id) m
            ON m.session_id=s.id LEFT JOIN (SELECT session_id,max(time_updated) latest,count(*) n FROM part GROUP BY session_id) p
            ON p.session_id=s.id \(parents) ORDER BY s.time_updated DESC
            """) { item in
            let id = try SessionID(agent: agent, externalID: item[0])
            if (Int64(item[4]) ?? 0) > 0 { archived.insert(item[0]) } else { active.insert(item[0]) }
            report.discovered += 1
            let path = url.path + "#" + item[0]
            let previous = known[path]
            let stamp = Data(SHA256.hash(data: Data(item.joined(separator: "\0").utf8))).base64EncodedString()
            if previous?.inode == stamp && previous?.parserVersion == "agentdb-1" {
                report.unchanged += 1
                return
            }
            do {
                var messages = [SessionMessage](), tokens = TokenBatch()
                var state: SessionRunState?
                var parts: [String: [String]] = [:]
                try query("SELECT message_id,data FROM part WHERE session_id=? ORDER BY time_created,id", item[0]) { row in
                    guard let part = try JSONSerialization.jsonObject(with: Data(row[1].utf8)) as? [String: Any],
                          part["type"] as? String == "text", part["synthetic"] as? Bool != true,
                          part["ignored"] as? Bool != true, let text = part["text"] as? String, !text.isEmpty else { return }
                    parts[row[0], default: []].append(text)
                }
                try query("""
                    SELECT m.id,m.time_created,m.data FROM message m WHERE m.session_id=?
                    ORDER BY \(order)m.time_created,m.id
                    """, item[0]) { m in
                    guard let data = try JSONSerialization.jsonObject(with: Data(m[2].utf8)) as? [String: Any],
                          let role = SessionMessage.Role(rawValue: data["role"] as? String ?? ""),
                          role == .assistant || role == .user else { return }
                    let time = Int64(m[1])
                    if role == .assistant {
                        state = data["error"] != nil ? .aborted : (data["finish"] as? String == "tool-calls" ? .running : .finished)
                        if let usage = data["tokens"] as? [String: Any] {
                            tokens.model = data["modelID"] as? String ?? data["model"] as? String ?? ""
                            tokens.add(m[0], time, usage, style: "sqlite")
                        }
                    } else { state = nil }
                    if let parts = parts[m[0]], !parts.isEmpty {
                        messages.append(SessionMessage(id: m[0], role: role, content: parts.joined(separator: "\n"), timestampMilliseconds: time, sourceOrdinal: messages.count))
                    }
                }
                let project = item[1].hasPrefix("/") ? try ProjectIdentity.canonicalPath(item[1]) : nil
                let session = Session(source: SessionSource(id: id, sourcePath: path), projectID: project, messages: messages, runState: state, agentTitle: item[2])
                let cursor = FileCursor(inode: stamp, parserVersion: "agentdb-1", observedSize: 0, observedMtimeMS: Int64(item[3]) ?? 0,
                                        offset: 0, pending: "", lineIndex: messages.count, externalID: item[0], project: project, ordinals: false, rejected: false)
                try store.commitCapture(path: path, cursor: cursor, session: messages.isEmpty ? nil : session, fullReplace: true,
                                            previousAgent: agent, previousExternalID: item[0], expectedCursor: previous, tokens: tokens, tokenAgent: agent)
                report.imported += 1
            } catch CaptureError.staleCursor { report.unchanged += 1 }
            catch { report.errors.append("\(agent): session capture failed") }
        }
        report.archived += try store.reconcileSessions(agent: agent, liveExternalIDs: active, confirmed: archived)
    }
}

enum GrokUsage {
    static func capture(files: [URL], known: [String: FileCursor], store: SessionStore, report: inout CaptureReport) throws {
        for url in files {
            do {
                let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
                guard meta.isRegularFile == true, meta.isSymbolicLink != true, let size = meta.fileSize, size < 32_000_000 else { continue }
                let stamp = "\(size):\(meta.contentModificationDate?.timeIntervalSince1970 ?? 0)"
                let previous = known[url.path]
                if previous?.inode == stamp { report.unchanged += 1; continue }
                guard let data = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                      let turns = data["turns"] as? [[String: Any]] else { continue }
                let session = data["sessionId"] as? String ?? url.deletingLastPathComponent().lastPathComponent
                var batch = TokenBatch()
                let format = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
                fractional.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
                for (index, turn) in turns.enumerated() {
                    let key = String(turn["turn"] as? Int ?? index)
                    let stampText = turn["endedAt"] as? String ?? ""
                    let time = (fractional.date(from: stampText) ?? format.date(from: stampText)).map { Int64($0.timeIntervalSince1970 * 1000) } ?? turn["endedAt"] as? Int64
                    if let models = turn["modelUsage"] as? [String: [String: Any]], !models.isEmpty,
                       models.values.reduce(0, { $0 + TokenBatch.count($1["totalTokens"]) }) == TokenBatch.count(turn["totalTokens"]) {
                        for (name, usage) in models {
                            batch.model = name
                            batch.add(key + "/" + name, time, usage, style: "grok")
                        }
                    } else {
                        batch.model = turn["model"] as? String ?? "Grok"
                        var usage = turn
                        usage["cached_input_tokens"] = turn["cachedInputTokens"]
                        batch.add(key, time, usage, style: "grok")
                    }
                }
                let cursor = FileCursor(inode: stamp, parserVersion: "grok-1", observedSize: Int64(size), observedMtimeMS: 0, offset: 0,
                                        pending: "", lineIndex: turns.count, externalID: session, project: nil, ordinals: false, rejected: false)
                try store.commitCapture(path: url.path, cursor: cursor, session: nil, fullReplace: true, previousAgent: nil,
                                        previousExternalID: nil, expectedCursor: previous, tokens: batch, tokenAgent: "grokbuild")
                report.imported += 1
            } catch CaptureError.staleCursor { report.unchanged += 1 }
            catch { report.errors.append("grokbuild: unable to read usage record") }
        }
    }
}
