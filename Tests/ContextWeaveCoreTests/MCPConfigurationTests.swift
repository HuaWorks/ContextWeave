import XCTest
@testable import ContextWeaveCore

final class MCPConfigurationTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-matrix-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func servers(_ url: URL) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(read(url).utf8)) as? [String: Any]
        return object?["mcpServers"] as? [String: Any] ?? [:]
    }

    private func backups(_ root: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".bak-contextweave-") }
    }

    func testJSONMatrixReadsWritesAndPreservesUnrelatedConfiguration() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("mcp.json")
        let original = """
        {
          "theme": "dark",
          "mcpServers": {
            "docs": {"command": "/usr/bin/docs", "args": ["--port", "8080"], "env": {"TOKEN": "secret"}},
            "remote": {"url": "https://mcp.example.com/sse", "type": "sse"}
          }
        }
        """
        try original.write(to: file, atomically: true, encoding: .utf8)

        let definitions = AgentIntegration.mcpDefinitions(agent: "cursor", configURL: file)
        XCTAssertEqual(definitions.map(\.name), ["docs", "remote"])
        let docs = try XCTUnwrap(definitions.first { $0.name == "docs" })
        XCTAssertEqual(docs.config.command, "/usr/bin/docs")
        XCTAssertEqual(docs.config.args, ["--port", "8080"])
        XCTAssertEqual(docs.config.env, ["TOKEN": "secret"])
        XCTAssertEqual(docs.config.summary, "docs")
        let remote = try XCTUnwrap(definitions.first { $0.name == "remote" })
        XCTAssertEqual(remote.config.url, "https://mcp.example.com/sse")
        XCTAssertNil(remote.config.command)
        XCTAssertTrue(remote.config.isHTTP)

        let extra = MCPServerDefinition(
            name: "extra",
            config: MCPServerConfig(command: "/bin/extra", args: ["-v"], env: ["A": "B"])
        )
        _ = try AgentIntegration.setMCPServer(extra, named: "extra", agent: "cursor", configURL: file, enabled: true)
        let rootObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(read(file).utf8)) as? [String: Any])
        XCTAssertEqual(rootObject["theme"] as? String, "dark")
        var current = try servers(file)
        XCTAssertEqual(Set(current.keys), ["docs", "remote", "extra"])
        let preservedDocs = try XCTUnwrap(current["docs"] as? [String: Any])
        XCTAssertEqual((preservedDocs["env"] as? [String: Any])?["TOKEN"] as? String, "secret")
        XCTAssertEqual((preservedDocs["args"] as? [String]) ?? [], ["--port", "8080"])
        let writtenExtra = try XCTUnwrap(current["extra"] as? [String: Any])
        XCTAssertEqual(writtenExtra["command"] as? String, "/bin/extra")
        XCTAssertEqual(writtenExtra["args"] as? [String], ["-v"])
        XCTAssertEqual((writtenExtra["env"] as? [String: Any])?["A"] as? String, "B")
        XCTAssertNil(writtenExtra["type"])
        let firstBackup = try XCTUnwrap(try backups(root).first)
        XCTAssertEqual(try read(firstBackup), original)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let duplicate = try AgentIntegration.setMCPServer(extra, named: "extra", agent: "cursor", configURL: file, enabled: true)
        XCTAssertEqual(duplicate, ["Already configured: mcp.json"])
        XCTAssertEqual(try backups(root).count, 1)

        _ = try AgentIntegration.setMCPServer(nil, named: "docs", agent: "cursor", configURL: file, enabled: false)
        current = try servers(file)
        XCTAssertNil(current["docs"])
        XCTAssertNotNil(current["remote"])
        XCTAssertNotNil(current["extra"])
        let rootAfterRemoval = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(read(file).utf8)) as? [String: Any])
        XCTAssertEqual(rootAfterRemoval["theme"] as? String, "dark")

        XCTAssertThrowsError(try AgentIntegration.setMCPServer(nil, named: "contextweave", agent: "cursor", configURL: file, enabled: false))
    }

    func testJSONToJSONCopyNormalizesTargetShapeAndCreatesMissingFile() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("claude.json")
        let target = root.appendingPathComponent("nested/cursor.json")
        let original = #"{"mcpServers":{"docs":{"command":"/usr/bin/docs","args":["--stdio"],"env":{"TOKEN":"secret"},"alwaysAllow":["read"]}}}"#
        try Data(original.utf8).write(to: source)
        let definitions = AgentIntegration.mcpDefinitions(agent: "claude", configURL: source)
        let docs = try XCTUnwrap(definitions.first)
        _ = try AgentIntegration.setMCPServer(docs, named: "docs", agent: "cursor", configURL: target, enabled: true)
        let copied = try XCTUnwrap(try servers(target)["docs"] as? [String: Any])
        // Only portable fields are copied; Claude-specific permissions are not carried over.
        XCTAssertNil(copied["alwaysAllow"])
        XCTAssertEqual((copied["env"] as? [String: Any])?["TOKEN"] as? String, "secret")
        XCTAssertNil(copied["type"])
    }

    func testCodexRoundTripPreservesOtherServersAndQuotedNames() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config.toml")
        let original = """
        model = "gpt-5"

        [mcp_servers.other]
        command = "/bin/other"
        args = ["--one", "two"]
        startup_timeout_sec = 30
        tool_timeout_sec = 90

        [mcp_servers.other.env]
        OTHER_TOKEN = "keep"

        [mcp_servers."dotted.name"]
        command = "/bin/dot"
        """
        try original.write(to: file, atomically: true, encoding: .utf8)

        var definitions = AgentIntegration.mcpDefinitions(agent: "codex", configURL: file)
        XCTAssertEqual(definitions.map(\.name), ["dotted.name", "other"])
        let other = try XCTUnwrap(definitions.first { $0.name == "other" })
        XCTAssertEqual(other.config.command, "/bin/other")
        XCTAssertEqual(other.config.args, ["--one", "two"])
        XCTAssertEqual(other.config.env, ["OTHER_TOKEN": "keep"])
        XCTAssertEqual(other.config.startupTimeoutSec, 30)
        XCTAssertEqual(other.config.toolTimeoutSec, 90)
        let dotted = try XCTUnwrap(definitions.first { $0.name == "dotted.name" })
        XCTAssertEqual(dotted.config.command, "/bin/dot")

        let docs = MCPServerDefinition(
            name: "docs",
            config: MCPServerConfig(
                command: "/opt/docs/bin",
                args: ["--serve"],
                env: ["TOKEN": "a\"b,c"],
                startupTimeoutSec: 45,
                toolTimeoutSec: 120
            )
        )
        _ = try AgentIntegration.setMCPServer(docs, named: "docs", agent: "codex", configURL: file, enabled: true)
        definitions = AgentIntegration.mcpDefinitions(agent: "codex", configURL: file)
        let reloadedDocs = try XCTUnwrap(definitions.first { $0.name == "docs" })
        XCTAssertEqual(reloadedDocs.config.command, "/opt/docs/bin")
        XCTAssertEqual(reloadedDocs.config.args, ["--serve"])
        XCTAssertEqual(reloadedDocs.config.env, ["TOKEN": "a\"b,c"])
        XCTAssertEqual(reloadedDocs.config.startupTimeoutSec, 45)
        XCTAssertEqual(reloadedDocs.config.toolTimeoutSec, 120)
        let textAfterAdd = try read(file)
        XCTAssertTrue(textAfterAdd.contains("model = \"gpt-5\""))
        XCTAssertTrue(textAfterAdd.contains("OTHER_TOKEN = \"keep\""))
        XCTAssertTrue(textAfterAdd.contains("[mcp_servers.\"dotted.name\"]"))

        _ = try AgentIntegration.setMCPServer(nil, named: "docs", agent: "codex", configURL: file, enabled: false)
        let textAfterDocsRemoval = try read(file)
        XCTAssertFalse(textAfterDocsRemoval.contains("mcp_servers.docs"))
        XCTAssertTrue(textAfterDocsRemoval.contains("OTHER_TOKEN = \"keep\""))
        XCTAssertTrue(textAfterDocsRemoval.contains("[mcp_servers.\"dotted.name\"]"))

        _ = try AgentIntegration.setMCPServer(nil, named: "dotted.name", agent: "codex", configURL: file, enabled: false)
        let textAfterDottedRemoval = try read(file)
        XCTAssertFalse(textAfterDottedRemoval.contains("dotted.name"))
        XCTAssertTrue(textAfterDottedRemoval.contains("OTHER_TOKEN = \"keep\""))
        XCTAssertTrue(textAfterDottedRemoval.contains("model = \"gpt-5\""))
        XCTAssertEqual(try backups(root).count, 3)
    }

    func testURLOnlyServerCanBeEnabledAndReadInEveryFormat() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = MCPServerDefinition(
            name: "remote",
            config: MCPServerConfig(url: "https://mcp.example.com/mcp", transport: "http")
        )
        let files: [(String, URL)] = [
            ("codex", root.appendingPathComponent("config.toml")),
            ("dsh", root.appendingPathComponent("cordis.patch.yml")),
            ("cursor", root.appendingPathComponent("cursor/mcp.json")),
            ("antigravity", root.appendingPathComponent("antigravity/mcp_config.json")),
            ("claude", root.appendingPathComponent(".claude.json"))
        ]
        for (agent, file) in files {
            _ = try AgentIntegration.setMCPServer(remote, named: "remote", agent: agent, configURL: file, enabled: true)
            let definition = try XCTUnwrap(
                AgentIntegration.mcpDefinitions(agent: agent, configURL: file).first { $0.name == "remote" },
                "Missing URL-only server for \(agent)"
            )
            XCTAssertEqual(definition.config.url, "https://mcp.example.com/mcp", agent)
            XCTAssertNil(definition.config.command, agent)
            XCTAssertTrue(definition.config.isHTTP, agent)
            XCTAssertEqual(try read(file).contains("command"), false, "URL-only config should not contain a command for \(agent)")
            if agent == "codex" {
                XCTAssertTrue(try read(file).contains("url = \"https://mcp.example.com/mcp\""))
            }
            if agent == "dsh" {
                let written = try read(file)
                XCTAssertTrue(written.contains("transport: streamable-http"))
                XCTAssertTrue(written.contains("url: \"https://mcp.example.com/mcp\""))
            }
            if ["cursor", "antigravity", "claude"].contains(agent) {
                let entry = try XCTUnwrap(try servers(file)["remote"] as? [String: Any])
                XCTAssertEqual(entry["url"] as? String ?? entry["serverUrl"] as? String, "https://mcp.example.com/mcp")
                XCTAssertNil(entry["command"])
                XCTAssertNil(entry["args"])
                XCTAssertNil(entry["env"])
                XCTAssertNil(entry["headers"])
                switch agent {
                case "cursor":
                    XCTAssertNil(entry["type"])
                    XCTAssertNil(entry["serverUrl"])
                case "antigravity":
                    XCTAssertEqual(entry["serverUrl"] as? String, "https://mcp.example.com/mcp")
                    XCTAssertNil(entry["type"])
                    XCTAssertNil(entry["url"])
                default:
                    XCTAssertEqual(entry["type"] as? String, "http")
                    XCTAssertNil(entry["serverUrl"])
                }
            }
            XCTAssertEqual(definition.config.summary, "mcp.example.com", agent)
        }
        for (agent, file) in files {
            _ = try AgentIntegration.setMCPServer(nil, named: "remote", agent: agent, configURL: file, enabled: false)
            XCTAssertTrue(AgentIntegration.mcpDefinitions(agent: agent, configURL: file).isEmpty, agent)
        }
    }

    func testDSHRemovalKeepsSiblingServersAndUnrelatedLists() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("cordis.patch.yml")
        let original = """
        # user patches
        - insert:
            - id: other
              name: '@deepseek-ai/dsh-mcp-client'
              config:
                serverName: other
                transport: stdio
                command: "/bin/other"
                args: ["--one"]
            - id: docs
              name: '@deepseek-ai/dsh-mcp-client'
              config:
                serverName: docs
                transport: stdio
                command: "/bin/docs"
        - insert:
            - id: unrelated
              name: '@acme/other'
              config:
                foo: bar
        """
        try original.write(to: file, atomically: true, encoding: .utf8)

        XCTAssertEqual(AgentIntegration.mcpDefinitions(agent: "dsh", configURL: file).map(\.name), ["other", "docs"])
        let extra = MCPServerDefinition(
            name: "extra",
            config: MCPServerConfig(command: "/bin/extra", args: ["--x,1"], env: ["K": "v,w"], toolTimeoutSec: 75)
        )
        _ = try AgentIntegration.setMCPServer(extra, named: "extra", agent: "dsh", configURL: file, enabled: true)
        var definitions = AgentIntegration.mcpDefinitions(agent: "dsh", configURL: file)
        XCTAssertEqual(definitions.map(\.name), ["other", "docs", "extra"])
        let writtenExtra = try XCTUnwrap(definitions.first { $0.name == "extra" })
        XCTAssertEqual(writtenExtra.config.command, "/bin/extra")
        XCTAssertEqual(writtenExtra.config.args, ["--x,1"])
        XCTAssertEqual(writtenExtra.config.env, ["K": "v,w"])
        XCTAssertEqual(writtenExtra.config.toolTimeoutSec, 75)

        _ = try AgentIntegration.setMCPServer(nil, named: "extra", agent: "dsh", configURL: file, enabled: false)
        XCTAssertEqual(try read(file), original, "Removing the only item in an added insert block should drop the whole block")

        _ = try AgentIntegration.setMCPServer(nil, named: "docs", agent: "dsh", configURL: file, enabled: false)
        definitions = AgentIntegration.mcpDefinitions(agent: "dsh", configURL: file)
        XCTAssertEqual(definitions.map(\.name), ["other"])
        let afterDocs = try read(file)
        XCTAssertTrue(afterDocs.contains("id: other"))
        XCTAssertTrue(afterDocs.contains("id: unrelated"))
        XCTAssertTrue(afterDocs.contains("foo: bar"))
        XCTAssertFalse(afterDocs.contains("serverName: docs"))

        _ = try AgentIntegration.setMCPServer(nil, named: "other", agent: "dsh", configURL: file, enabled: false)
        let afterOther = try read(file)
        XCTAssertFalse(afterOther.contains("dsh-mcp-client"))
        XCTAssertTrue(afterOther.contains("id: unrelated"))
        XCTAssertTrue(afterOther.contains("# user patches"))
        XCTAssertTrue(AgentIntegration.mcpDefinitions(agent: "dsh", configURL: file).isEmpty)
    }

    func testDSHURLOnlyEntryAndManagedServerProtection() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("cordis.patch.yml")
        let existing = """
        - insert:
            - id: remote
              name: '@deepseek-ai/dsh-mcp-client'
              config:
                serverName: remote
                transport: streamable-http
                url: "https://mcp.example.com/mcp"
        """
        try existing.write(to: file, atomically: true, encoding: .utf8)
        let remote = try XCTUnwrap(AgentIntegration.mcpDefinitions(agent: "dsh", configURL: file).first)
        XCTAssertEqual(remote.name, "remote")
        XCTAssertEqual(remote.config.url, "https://mcp.example.com/mcp")
        XCTAssertEqual(remote.config.transport, "streamable-http")
        XCTAssertNil(remote.config.command)

        let definition = MCPServerDefinition(name: "contextweave", config: MCPServerConfig(command: "/bin/true"))
        XCTAssertThrowsError(try AgentIntegration.setMCPServer(definition, named: "contextweave", agent: "dsh", configURL: file, enabled: true))
        XCTAssertThrowsError(try AgentIntegration.setMCPServer(nil, named: "contextweave", agent: "codex", configURL: root.appendingPathComponent("config.toml"), enabled: false))
        XCTAssertThrowsError(try AgentIntegration.setMCPServer(definition, named: "bad.name", agent: "dsh", configURL: file, enabled: true))
        XCTAssertThrowsError(try AgentIntegration.setMCPServer(definition, named: "name", agent: "unknown", configURL: file, enabled: true))
        let empty = MCPServerDefinition(name: "empty", config: MCPServerConfig())
        XCTAssertThrowsError(try AgentIntegration.setMCPServer(empty, named: "empty", agent: "codex", configURL: root.appendingPathComponent("config.toml"), enabled: true))
        XCTAssertThrowsError(try AgentIntegration.setMCPServer(empty, named: "empty", agent: "dsh", configURL: file, enabled: true))

        let ambiguous = MCPServerDefinition(
            name: "ambiguous",
            config: MCPServerConfig(command: "/bin/true", url: "https://example.com/mcp")
        )
        let ambiguousFiles: [(String, URL)] = [
            ("codex", root.appendingPathComponent("ambiguous/config.toml")),
            ("dsh", root.appendingPathComponent("ambiguous/cordis.patch.yml")),
            ("cursor", root.appendingPathComponent("ambiguous/mcp.json")),
            ("antigravity", root.appendingPathComponent("ambiguous/mcp_config.json")),
            ("claude", root.appendingPathComponent("ambiguous/.claude.json"))
        ]
        for (agent, target) in ambiguousFiles {
            XCTAssertThrowsError(try AgentIntegration.setMCPServer(ambiguous, named: "ambiguous", agent: agent, configURL: target, enabled: true), agent)
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), agent)
        }
    }

    func testCrossAgentRemoteCopyUsesTargetShapeAndPreservesHeaders() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cursorFile = root.appendingPathComponent("cursor/mcp.json")
        try FileManager.default.createDirectory(at: cursorFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cursorJSON = """
        {
          "mcpServers": {
            "cursor-remote": {"url": "https://cursor.example/mcp", "headers": {"Authorization": "Bearer cur"}},
            "sse-only": {"url": "https://sse.example/sse", "type": "sse"}
          }
        }
        """
        try cursorJSON.write(to: cursorFile, atomically: true, encoding: .utf8)
        let antigravityFile = root.appendingPathComponent("antigravity/mcp_config.json")
        try FileManager.default.createDirectory(at: antigravityFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let antigravityJSON = """
        {
          "mcpServers": {
            "antigravity-remote": {
              "serverUrl": "https://agy.example/mcp",
              "headers": {"X-API-Key": "agy-key"},
              "timeoutSeconds": 600
            }
          }
        }
        """
        try antigravityJSON.write(to: antigravityFile, atomically: true, encoding: .utf8)
        let cursorDefinitions = AgentIntegration.mcpDefinitions(agent: "cursor", configURL: cursorFile)
        let cursorRemote = try XCTUnwrap(cursorDefinitions.first { $0.name == "cursor-remote" })
        XCTAssertEqual(cursorRemote.config.headers, ["Authorization": "Bearer cur"])
        XCTAssertNil(cursorRemote.config.transport)
        let sse = try XCTUnwrap(cursorDefinitions.first { $0.name == "sse-only" })
        XCTAssertEqual(sse.config.transport, "sse")

        let claude = root.appendingPathComponent(".claude.json")
        let codex = root.appendingPathComponent("codex/config.toml")
        let dsh = root.appendingPathComponent("dsh/cordis.patch.yml")
        let antigravityTarget = root.appendingPathComponent("antigravity-target/mcp_config.json")
        let cursorTarget = root.appendingPathComponent("cursor-target/mcp.json")
        for (agent, file) in [("claude", claude), ("codex", codex), ("dsh", dsh), ("antigravity", antigravityTarget)] {
            _ = try AgentIntegration.setMCPServer(cursorRemote, named: "cursor-remote", agent: agent, configURL: file, enabled: true)
        }

        let claudeEntry = try XCTUnwrap(try servers(claude)["cursor-remote"] as? [String: Any])
        XCTAssertEqual(claudeEntry["type"] as? String, "http")
        XCTAssertEqual(claudeEntry["url"] as? String, "https://cursor.example/mcp")
        XCTAssertEqual((claudeEntry["headers"] as? [String: Any])?["Authorization"] as? String, "Bearer cur")
        XCTAssertNil(claudeEntry["serverUrl"])
        let agyEntry = try XCTUnwrap(try servers(antigravityTarget)["cursor-remote"] as? [String: Any])
        XCTAssertEqual(agyEntry["serverUrl"] as? String, "https://cursor.example/mcp")
        XCTAssertNil(agyEntry["type"])
        XCTAssertNil(agyEntry["url"])
        XCTAssertEqual((agyEntry["headers"] as? [String: Any])?["Authorization"] as? String, "Bearer cur")
        let codexText = try read(codex)
        XCTAssertTrue(codexText.contains("url = \"https://cursor.example/mcp\""))
        XCTAssertTrue(codexText.contains("http_headers = { \"Authorization\" = \"Bearer cur\" }"))
        let dshText = try read(dsh)
        XCTAssertTrue(dshText.contains("transport: streamable-http"))
        XCTAssertTrue(dshText.contains("headers:"))
        XCTAssertTrue(dshText.contains("\"Authorization\": \"Bearer cur\""))

        let expectedTransports: [(String, URL, String?)] = [
            ("claude", claude, "http"),
            ("codex", codex, "http"),
            ("dsh", dsh, "streamable-http"),
            ("antigravity", antigravityTarget, nil)
        ]
        for (agent, file, expectedTransport) in expectedTransports {
            let loaded = try XCTUnwrap(AgentIntegration.mcpDefinitions(agent: agent, configURL: file).first { $0.name == "cursor-remote" }, agent)
            XCTAssertEqual(loaded.config.url, "https://cursor.example/mcp", agent)
            XCTAssertEqual(loaded.config.headers, ["Authorization": "Bearer cur"], agent)
            XCTAssertNil(loaded.config.command, agent)
            XCTAssertTrue(loaded.config.isHTTP, agent)
            XCTAssertEqual(loaded.config.transport, expectedTransport, agent)
        }

        // Antigravity's serverUrl entry converts to the shapes Claude and Cursor expect.
        let agyDefinitions = AgentIntegration.mcpDefinitions(agent: "antigravity", configURL: antigravityFile)
        let agyRemote = try XCTUnwrap(agyDefinitions.first { $0.name == "antigravity-remote" })
        XCTAssertEqual(agyRemote.config.headers, ["X-API-Key": "agy-key"])
        let claudeAgyFile = root.appendingPathComponent("claude-agy.json")
        for (agent, file) in [("claude", claudeAgyFile), ("cursor", cursorTarget)] {
            _ = try AgentIntegration.setMCPServer(agyRemote, named: "antigravity-remote", agent: agent, configURL: file, enabled: true)
        }
        let claudeAgy = try XCTUnwrap(try servers(claudeAgyFile)["antigravity-remote"] as? [String: Any])
        XCTAssertEqual(claudeAgy["url"] as? String, "https://agy.example/mcp")
        XCTAssertEqual(claudeAgy["type"] as? String, "http")
        XCTAssertEqual((claudeAgy["headers"] as? [String: Any])?["X-API-Key"] as? String, "agy-key")
        XCTAssertNil(claudeAgy["serverUrl"])
        let cursorAgy = try XCTUnwrap(try servers(cursorTarget)["antigravity-remote"] as? [String: Any])
        XCTAssertEqual(cursorAgy["url"] as? String, "https://agy.example/mcp")
        XCTAssertNil(cursorAgy["type"])
        XCTAssertNil(cursorAgy["serverUrl"])
        XCTAssertEqual((cursorAgy["headers"] as? [String: Any])?["X-API-Key"] as? String, "agy-key")
    }

    func testLegacySSERemoteIsRejectedByStreamableHTTPOnlyAgents() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sse = MCPServerDefinition(
            name: "sse-server",
            config: MCPServerConfig(url: "https://sse.example/sse", transport: "sse")
        )
        let rejected: [(String, URL)] = [
            ("antigravity", root.appendingPathComponent("antigravity/mcp_config.json")),
            ("codex", root.appendingPathComponent("codex/config.toml")),
            ("dsh", root.appendingPathComponent("dsh/cordis.patch.yml"))
        ]
        for (agent, file) in rejected {
            XCTAssertThrowsError(
                try AgentIntegration.setMCPServer(sse, named: "sse-server", agent: agent, configURL: file, enabled: true),
                agent
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), agent)
        }
        let claude = root.appendingPathComponent(".claude.json")
        let cursor = root.appendingPathComponent("cursor/mcp.json")
        _ = try AgentIntegration.setMCPServer(sse, named: "sse-server", agent: "claude", configURL: claude, enabled: true)
        _ = try AgentIntegration.setMCPServer(sse, named: "sse-server", agent: "cursor", configURL: cursor, enabled: true)
        let claudeEntry = try XCTUnwrap(try servers(claude)["sse-server"] as? [String: Any])
        XCTAssertEqual(claudeEntry["type"] as? String, "sse")
        XCTAssertEqual(claudeEntry["url"] as? String, "https://sse.example/sse")
        let cursorEntry = try XCTUnwrap(try servers(cursor)["sse-server"] as? [String: Any])
        XCTAssertNil(cursorEntry["type"])
        XCTAssertEqual(cursorEntry["url"] as? String, "https://sse.example/sse")
    }

    func testManagedContextWeaveRegistrationIsVisibleToTheMatrix() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let expected = [("cursor", "mcp.json"), ("codex", "config.toml"), ("dsh", "cordis.patch.yml")]
        for (agent, filename) in expected {
            _ = try AgentIntegration.configure(agent: agent, executable: "/usr/bin/true", home: root)
            let names = AgentIntegration.mcpDefinitions(agent: agent, configURL: root.appendingPathComponent(filename)).map(\.name)
            XCTAssertTrue(names.contains("contextweave"), agent)
        }
    }
}
