import XCTest
@testable import ContextWeaveCore

final class ExpandedCaptureTests: XCTestCase, @unchecked Sendable {
    private func temporary() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func service(_ root: URL, roots: [String:URL] = [:]) throws -> HandoffService {
        try HandoffService(configuration: CaptureConfiguration(codexRoot: root, dshRoot: root.appendingPathComponent("dsh"),
            databaseURL: root.appendingPathComponent("history.sqlite"), additionalRoots: roots))
    }

    private func sql(_ url: URL, _ sql: String) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        task.arguments = [url.path, sql]
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
    }

    func testSQLiteAgentsAndBothHandoffModes() async throws {
        for agent in ["opencode","mimo","zcode"] {
            let root = try temporary()
            let db = root.appendingPathComponent("source.db")
            try sql(db, """
                CREATE TABLE session(id TEXT PRIMARY KEY,directory TEXT,title TEXT,time_updated INTEGER,time_archived INTEGER);
                CREATE TABLE message(id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER,data TEXT);
                CREATE TABLE part(id TEXT PRIMARY KEY, message_id TEXT,session_id TEXT,time_created INTEGER,time_updated INTEGER,data TEXT);
                INSERT INTO session VALUES('chosen','/tmp/project','Same title',1,NULL),('other','/tmp/project','Same title',2,NULL);
                INSERT INTO message VALUES('u','chosen',1000,'{"role":"user"}'),
                ('a','chosen',2000,'{"role":"assistant","modelID":"demo","tokens":{"input":7,"output":3,"cache":{"read":5,"write":1}}}'),
                ('z','other',3000,'{"role":"user"}');
                INSERT INTO part VALUES('p','u','chosen',1000,1,'{"type":"text","text":"only-chosen"}'),
                ('q','a','chosen',2000,1,'{"type":"text","text":"answer"}'),
                ('r','z','other',3000,1,'{"type":"text","text":"other-history"}');
                """)
            let api = try service(root, roots: [agent:db])
            let scan = await api.scan(only: [agent])
            XCTAssertEqual(scan.errors, [])
            XCTAssertEqual(scan.imported, 2)
            let next = await api.scan(only: [agent])
            XCTAssertEqual(next.unchanged, 2)
            let id = try SessionID(agent: agent, externalID: "chosen")
            let row = try await api.summary(id)
            let project = try XCTUnwrap(row?.stableProjectID)
            let mcp = try await MCPHandler.continuationPrompt(service: api, project: project, id: id, direct: false, chinese: false)
            let direct = try await MCPHandler.continuationPrompt(service: api, project: project, id: id, direct: true, chinese: false)
            XCTAssertTrue(mcp.contains("memory_read_agent") && mcp.contains("session_id: chosen"))
            XCTAssertFalse(mcp.contains("only-chosen"))
            XCTAssertTrue(direct.contains("only-chosen") && direct.contains("session_id: chosen"))
            XCTAssertFalse(direct.contains("other-history"))
            let records = try await api.tokenUsage()
            XCTAssertEqual(records.map(\.total), [16])
            try sql(db, "UPDATE session SET time_archived=42 WHERE id='chosen'")
            let change = await api.scan(only: [agent])
            XCTAssertEqual(change.archived, 1)
            try await api.setArchive(id, archived: false)
            _ = await api.scan(only: [agent])
            let restored = try await api.sessions()
            XCTAssertEqual(restored.count, 2)
            let after = try await api.tokenUsage()
            XCTAssertEqual(after.map(\.total), [16])
        }
    }

    func testDirectHandoffBoundsChineseTextAndDeduplicatesOverlappingPages() async throws {
        let root = try temporary()
        let api = try service(root)
        for count in [8, 47] {
            let file = root.appendingPathComponent("rollout-\(count).jsonl")
            let id = try SessionID(agent: "codex", externalID: "chat-\(count)")
            var lines = ["{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(id.externalID)\",\"cwd\":\"/tmp/demo\"}}"]
            for n in 1...count {
                let content = "row-\(n)-end api_key=fixtureSecret " + String(repeating: "消息", count: 700)
                lines.append("{\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"text\":\"\(content)\"}]}}")
            }
            try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
            _ = await api.scan(only: ["codex"])
            let prompt = try await MCPHandler.continuationPrompt(service: api, project: "/tmp/demo", id: id, direct: true, chinese: true)
            XCTAssertLessThanOrEqual(prompt.utf8.count, HandoffLaunch.promptLimit)
            XCTAssertTrue(prompt.contains("session_id: chat-\(count)"))
            XCTAssertFalse(prompt.contains("fixtureSecret"))
            for n in max(1,count-19)...count {
                XCTAssertEqual(prompt.components(separatedBy: "row-\(n)-end").count, 2)
            }
            XCTAssertEqual(prompt.contains("messages omitted"), count == 47)
        }
    }

    func testTokenOnlyAppendDeduplicatesLegacyAndCurrentCodex() async throws {
        let root = try temporary()
        let file = root.appendingPathComponent("rollout-t.jsonl")
        let body = """
        {"type":"session_meta","payload":{"id":"session","cwd":"/tmp/p","model":"model-a"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"hello"}]}}
        {"type":"event_msg","timestamp":"2026-01-01T12:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":40},"last_token_usage":{"total_tokens":40}}}}
        """ + "\n"
        try body.write(to: file, atomically: true, encoding: .utf8)
        let api = try service(root)
        _ = await api.scan(only: ["codex"])
        let append = """
        {"type":"token_usage_record","timestamp":"2026-01-01T12:00:00Z","payload":{"thread_token_usage":{"total_tokens":40},"usage":{"total_tokens":40,"input_tokens":32,"cached_input_tokens":20,"output_tokens":8}}}
        """ + "\n"
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(append.utf8))
        try handle.close()
        for _ in 0...1 {
            let scan = await api.scan(only: ["codex"])
            XCTAssertTrue(scan.errors.isEmpty)
            let records = try await api.tokenUsage()
            XCTAssertEqual(records.map(\.model), ["model-a"])
            XCTAssertEqual(records.map(\.total), [40])
            XCTAssertEqual(records.map(\.cached), [20])
            XCTAssertEqual(records.map(\.input), [32])
            XCTAssertEqual(records.map(\.output), [8])
            try (body + append).write(to: file, atomically: true, encoding: .utf8)
        }
    }

    func testProviderSpecificCacheAccounting() {
        var batch = TokenBatch()
        batch.consume(["type":"assistant","message":["id":"u","model":"claude","usage":["input_tokens":10,"output_tokens":20,"cache_read_input_tokens":30,"cache_creation_input_tokens":5]]], agent:"claude", index:1, parse:{ _ in 0 })
        batch.consume(["type":"assistant/message","data":["usage":["totalTokens":80,"cacheReadTokens":12]]], agent:"dsh", index:2, parse:{ _ in 0 })
        XCTAssertEqual(batch.events.map(\.total), [65,80])
        XCTAssertEqual(batch.events.map(\.cached), [30,12])
    }

    func testManagedMCPRoundTripDoesNotTakeOverExistingEntries() throws {
        for (agent,name) in [("opencode","opencode.json"),("mimo","mimocode.json"),("zcode","config.json"),("grokbuild","config.toml")] {
            let folder = try temporary(), file = folder.appendingPathComponent(name)
            let seed = agent == "grokbuild" ? "project = \"keep\"\n" : #"{"existing":"keep"}"#
            try seed.write(to: file, atomically: true, encoding: .utf8)
            _ = try AgentIntegration.configure(agent: agent, executable: "/bin/echo", home: folder)
            XCTAssertEqual(AgentIntegration.mcpDefinitions(agent: agent, configURL: file).first?.config.command, "/bin/echo")
            _ = try AgentIntegration.configure(agent: agent, executable: nil, home: folder)
            XCTAssertTrue(AgentIntegration.mcpDefinitions(agent: agent, configURL: file).isEmpty)
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("keep"))
        }
        let unmanaged = #"{"mcp":{"contextweave":{"command":["keep"]}}}"#
        XCTAssertThrowsError(try AgentIntegration.updatedAgentJSON(unmanaged, agent: "mimo", executable: nil))
    }

    func testGrokACPAndUsage() async throws {
        let root = try temporary()
        let folder = root.appendingPathComponent("%2Ftmp%2Fdemo/thread")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = """
        {"params":{"sessionId":"thread","update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"task"}}}}
        {"params":{"sessionId":"thread","update":{"sessionUpdate":"agent_thought_chunk","content":{"text":"private"}}}}
        {"params":{"sessionId":"thread","update":{"sessionUpdate":"agent_message_chunk","content":{"text":"done"}}}}
        {"params":{"sessionId":"thread","update":{"sessionUpdate":"turn_completed"}}}
        """ + "\n"
        try log.write(to: folder.appendingPathComponent("updates.jsonl"), atomically: true, encoding: .utf8)
        try #"{"sessionId":"thread","turns":[{"turn":1,"totalTokens":42,"cachedInputTokens":10}]}"#.write(to: folder.appendingPathComponent("usage.json"), atomically:true, encoding:.utf8)
        let api = try service(root, roots:["grokbuild":root])
        for _ in 0...1 {
            let scan = await api.scan(only:["grokbuild"])
            XCTAssertEqual(scan.errors, [])
            let chat = try await api.session(SessionID(agent:"grokbuild",externalID:"thread"))
            XCTAssertEqual(chat?.messages.map(\.content), ["task","done"])
            XCTAssertNotNil(chat?.stableProjectID)
            let records = try await api.tokenUsage()
            XCTAssertEqual(records.map(\.total), [42])
        }
    }

    func testHandoffNeverEvaluatesPromptAsShellInput() throws {
        let root = try temporary()
        let folder = root.appendingPathComponent("space ' quoted")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = try HandoffLaunch.terminalScript(executable:"/bin/echo",target:"codex",workspace:folder.path)
        let file = folder.appendingPathComponent("run.command")
        let text = "$(echo secret); 'quoted'\n--help"
        try text.write(to: folder.appendingPathComponent("prompt"), atomically:true, encoding:.utf8)
        try script.write(to: file, atomically:true, encoding:.utf8)
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath:"/bin/bash")
        process.arguments = [file.path]
        process.standardOutput = out
        try "keep".write(to: folder.appendingPathComponent("file"), atomically:true, encoding:.utf8)
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus,0)
        XCTAssertEqual(String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self),text+"\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath:folder.appendingPathComponent("prompt").path))
        XCTAssertFalse(HandoffLaunch.mask("api_key=fixtureSecret").contains("fixtureSecret"))
        XCTAssertNil(HandoffLaunch.command("vscode"))
    }
}
