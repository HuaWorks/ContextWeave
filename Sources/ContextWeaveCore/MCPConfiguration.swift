import Foundation

/// A provider-neutral MCP server definition used by the MCP matrix.
public struct MCPServerConfig: Equatable, Sendable {
    public var command: String?
    public var args: [String]
    public var env: [String: String]
    /// Static HTTP request headers for remote servers.
    public var headers: [String: String]
    public var url: String?
    public var transport: String?
    public var startupTimeoutSec: Int?
    public var toolTimeoutSec: Int?

    public init(
        command: String? = nil,
        args: [String] = [],
        env: [String: String] = [:],
        headers: [String: String] = [:],
        url: String? = nil,
        transport: String? = nil,
        startupTimeoutSec: Int? = nil,
        toolTimeoutSec: Int? = nil
    ) {
        self.command = command
        self.args = args
        self.env = env
        self.headers = headers
        self.url = url
        self.transport = transport
        self.startupTimeoutSec = startupTimeoutSec
        self.toolTimeoutSec = toolTimeoutSec
    }

    public var isHTTP: Bool { url != nil && command == nil }

    public var summary: String {
        if let command, !command.isEmpty {
            return URL(fileURLWithPath: command).lastPathComponent
        }
        if let url, let host = URL(string: url)?.host { return host }
        return ""
    }
}

public struct MCPServerDefinition: Equatable, Sendable, Identifiable {
    public let name: String
    public let config: MCPServerConfig
    public var id: String { name }

    public init(name: String, config: MCPServerConfig) {
        self.name = name
        self.config = config
    }
}

extension AgentIntegration {
    /// Read every MCP server definition from one agent's local configuration.
    /// `contextweave` is included here; the matrix shows it as a regular row and
    /// toggles it through the managed registration written by `configure`.
    public static func mcpDefinitions(agent: String, configURL: URL) -> [MCPServerDefinition] {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return [] }
        switch agent {
        case "opencode", "zcode", "mimo":
            guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String:Any],
                  let servers = try? agentServers(root, agent: agent),
                  let entry = servers.entries["contextweave"] as? [String:Any],
                  entry["enabled"] as? Bool != false,
                  let command = (entry["command"] as? [String])?.first ?? entry["command"] as? String else { return [] }
            return [MCPServerDefinition(name: "contextweave", config: MCPServerConfig(command: command))]
        case "codex", "grokbuild":
            return mcpCodexDefinitions(text)
        case "dsh":
            return mcpDSHDefinitions(text)
        default:
            return mcpJSONDefinitions(text)
        }
    }

    /// Add or remove one server from one agent's configuration. Existing servers are
    /// never overwritten while enabling; disabling removes only the named entry.
    public static func setMCPServer(
        _ definition: MCPServerDefinition?,
        named name: String,
        agent: String,
        configURL: URL,
        enabled: Bool
    ) throws -> [String] {
        guard !name.isEmpty, name != "contextweave" else {
            throw CaptureError.invalid("Manage the ContextWeave MCP server from the MCP matrix")
        }
        switch agent {
        case "cursor", "antigravity", "claude":
            return try mcpSetJSON(definition, name: name, agent: agent, url: configURL, enabled: enabled)
        case "codex", "grokbuild":
            return try mcpSetCodex(definition, name: name, url: configURL, enabled: enabled)
        case "dsh":
            return try mcpSetDSH(definition, name: name, url: configURL, enabled: enabled)
        default:
            throw CaptureError.invalid("Unsupported MCP agent: \(agent)")
        }
    }
}

// MARK: - JSON agents

private extension AgentIntegration {
    static func mcpJSONDefinitions(_ text: String) -> [MCPServerDefinition] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any] else { return [] }
        return servers.keys.sorted().compactMap { name in
            guard let entry = servers[name] as? [String: Any] else { return nil }
            return MCPServerDefinition(name: name, config: mcpConfig(fromJSON: entry))
        }
    }

    static func mcpStringMap(_ raw: [String: Any]?) -> [String: String] {
        var map: [String: String] = [:]
        for (key, value) in raw ?? [:] {
            if let string = value as? String { map[key] = string }
            else if let number = value as? NSNumber { map[key] = number.stringValue }
        }
        return map
    }

    static func mcpConfig(fromJSON entry: [String: Any]) -> MCPServerConfig {
        let command = entry["command"] as? String
        let args = (entry["args"] as? [Any])?.compactMap { $0 as? String } ?? []
        let env = mcpStringMap(entry["env"] as? [String: Any])
        let headers = mcpStringMap(entry["headers"] as? [String: Any])
        let url = (entry["url"] as? String) ?? (entry["serverUrl"] as? String)
        let transport = (entry["type"] as? String) ?? (entry["transport"] as? String)
        return MCPServerConfig(command: command, args: args, env: env, headers: headers, url: url, transport: transport)
    }

    static func mcpJSONEntry(_ definition: MCPServerDefinition, agent: String) throws -> [String: Any] {
        let config = definition.config
        let remote = try mcpRequireTransport(config, name: definition.name)
        var entry: [String: Any] = [:]
        if remote {
            guard let endpoint = config.url, !endpoint.isEmpty else {
                throw CaptureError.invalid("MCP server \(definition.name) has no URL")
            }
            switch agent {
            case "cursor":
                entry["url"] = endpoint
            case "antigravity":
                try mcpRequireStreamableHTTP(config, name: definition.name, target: "Antigravity")
                entry["serverUrl"] = endpoint
            case "claude":
                entry["url"] = endpoint
                entry["type"] = mcpClaudeTransport(config.transport)
            default:
                entry["url"] = endpoint
            }
            if !config.headers.isEmpty { entry["headers"] = config.headers }
        } else {
            if let command = config.command, !command.isEmpty { entry["command"] = command }
            if !config.args.isEmpty { entry["args"] = config.args }
            if !config.env.isEmpty { entry["env"] = config.env }
            if agent == "claude" { entry["type"] = "stdio" }
        }
        return entry
    }

    static func mcpClaudeTransport(_ transport: String?) -> String {
        switch transport?.lowercased() {
        case "sse": return "sse"
        case "ws": return "ws"
        default: return "http"
        }
    }

    static func mcpSetJSON(
        _ definition: MCPServerDefinition?,
        name: String,
        agent: String,
        url: URL,
        enabled: Bool
    ) throws -> [String] {
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var root: [String: Any] = [:]
        if !old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(old.utf8)) as? [String: Any] else {
                throw CaptureError.invalid("Unreadable MCP configuration: \(url.path)")
            }
            root = parsed
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        let present = servers[name] != nil
        if enabled && present { return ["Already configured: \(url.lastPathComponent)"] }
        if !enabled && !present { return ["Not configured: \(url.lastPathComponent)"] }
        if enabled {
            guard let definition else { throw CaptureError.invalid("Missing MCP definition for \(name)") }
            servers[name] = try mcpJSONEntry(definition, agent: agent)
        } else {
            servers.removeValue(forKey: name)
        }
        root["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let rendered = String(decoding: data, as: UTF8.self) + "\n"
        return try mcpWrite(url: url, old: old, new: rendered)
    }
}

// MARK: - Codex TOML

private extension AgentIntegration {
    static func mcpCodexDefinitions(_ text: String) -> [MCPServerDefinition] {
        let sections = mcpTomlSections(text)
        var fields: [String: [String: String]] = [:]
        var environments: [String: [String: String]] = [:]
        var headerMaps: [String: [String: String]] = [:]

        for section in sections {
            guard let key = mcpTomlServerKey(section.name), !key.name.isEmpty else { continue }
            if key.sub == nil {
                fields[key.name] = mcpTomlAssignments(section.body)
            } else if key.sub == "env" {
                environments[key.name] = mcpTomlAssignments(section.body).compactMapValues { mcpTomlString($0) }
            } else if key.sub == "http_headers" {
                headerMaps[key.name] = mcpTomlAssignments(section.body).compactMapValues { mcpTomlString($0) }
            }
        }

        return fields.keys.sorted().compactMap { name in
            guard let values = fields[name] else { return nil }
            let command = values["command"].flatMap(mcpTomlString)
            let args = values["args"].flatMap(mcpTomlArray) ?? []
            let url = values["url"].flatMap(mcpTomlString)
            var env = environments[name] ?? [:]
            if let inline = values["env"].flatMap(mcpTomlInlineEnv) { env.merge(inline) { _, new in new } }
            var headers = headerMaps[name] ?? [:]
            if let inline = values["http_headers"].flatMap(mcpTomlInlineEnv) { headers.merge(inline) { _, new in new } }
            let config = MCPServerConfig(
                command: command,
                args: args,
                env: env,
                headers: headers,
                url: url,
                transport: url == nil ? "stdio" : "http",
                startupTimeoutSec: values["startup_timeout_sec"].flatMap { Int($0) },
                toolTimeoutSec: values["tool_timeout_sec"].flatMap { Int($0) }
            )
            return MCPServerDefinition(name: name, config: config)
        }
    }

    static func mcpSetCodex(_ definition: MCPServerDefinition?, name: String, url: URL, enabled: Bool) throws -> [String] {
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let existing = Set(mcpCodexDefinitions(old).map(\.name))
        if enabled && existing.contains(name) { return ["Already configured: \(url.lastPathComponent)"] }
        if !enabled && !existing.contains(name) { return ["Not configured: \(url.lastPathComponent)"] }
        guard enabled else {
            let new = mcpRemoveTomlServer(old, name: name)
            return try mcpWrite(url: url, old: old, new: new)
        }
        guard let definition else { throw CaptureError.invalid("Missing MCP definition for \(name)") }
        let config = definition.config
        let remote = try mcpRequireTransport(config, name: name)
        if remote { try mcpRequireStreamableHTTP(config, name: name, target: "Codex") }
        let safeName = name.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil ? name : mcpTomlQuote(name)
        var lines = [
            "[mcp_servers.\(safeName)]"
        ]
        if let command = config.command, !command.isEmpty {
            lines.append("command = \(mcpTomlQuote(command))")
            lines.append("args = [\(config.args.map(mcpTomlQuote).joined(separator: ", "))]")
        }
        if let url = config.url, !url.isEmpty { lines.append("url = \(mcpTomlQuote(url))") }
        if remote, !config.headers.isEmpty {
            lines.append("http_headers = { " + config.headers.keys.sorted().map { "\(mcpTomlQuote($0)) = \(mcpTomlQuote(config.headers[$0] ?? ""))" }.joined(separator: ", ") + " }")
        }
        if !config.env.isEmpty {
            lines.append("env = { " + config.env.keys.sorted().map { "\(mcpTomlQuote($0)) = \(mcpTomlQuote(config.env[$0] ?? ""))" }.joined(separator: ", ") + " }")
        }
        if let timeout = config.startupTimeoutSec { lines.append("startup_timeout_sec = \(timeout)") }
        if let timeout = config.toolTimeoutSec { lines.append("tool_timeout_sec = \(timeout)") }
        let block = lines.joined(separator: "\n") + "\n"
        let trimmed = old.trimmingCharacters(in: .newlines)
        let new = (trimmed.isEmpty ? "" : trimmed + "\n\n") + block
        return try mcpWrite(url: url, old: old, new: new)
    }

    static func mcpTomlSections(_ text: String) -> [(name: String, body: [String])] {
        var sections: [(String, [String])] = []
        var current: String?
        var body: [String] = []
        func flush() {
            if let current { sections.append((current, body)) }
            body = []
        }
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.hasPrefix("[[") {
                flush()
                current = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            } else {
                body.append(line)
            }
        }
        flush()
        return sections
    }

    static func mcpTomlAssignments(_ lines: [String]) -> [String: String] {
        var result: [String: String] = [:]
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            result[key] = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    static func mcpRemoveTomlServer(_ text: String, name: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        var output: [String] = []
        var skipping = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.hasPrefix("[[") {
                let table = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                skipping = mcpTomlServerKey(table)?.name == name
            }
            if !skipping { output.append(line) }
        }
        return output.joined(separator: "\n")
    }

    static func mcpTomlString(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("\"") {
            return (try? JSONDecoder().decode(String.self, from: Data(trimmed.utf8))) ?? nil
        }
        if trimmed.hasPrefix("'"), trimmed.hasSuffix("'"), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    static func mcpTomlQuote(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(value)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    static func mcpTomlArray(_ value: String) -> [String]? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { return nil }
        if let data = trimmed.data(using: .utf8), let decoded = try? JSONDecoder().decode([String].self, from: data) {
            return decoded
        }
        let inner = String(trimmed.dropFirst().dropLast())
        let pattern = #""((?:\\.|[^"\\])*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = inner as NSString
        return regex.matches(in: inner, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            return (try? JSONDecoder().decode(String.self, from: Data(("\"\(ns.substring(with: match.range(at: 1)))\"").utf8))) ?? nil
        }
    }

    static func mcpTomlInlineEnv(_ value: String) -> [String: String]? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return nil }
        let inner = String(trimmed.dropFirst().dropLast())
        let parts = mcpSplitOutsideQuotes(inner, separator: ",")
        var env: [String: String] = [:]
        for part in parts {
            let pieces = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pieces.count == 2, let key = mcpUnquote(pieces[0].trimmingCharacters(in: .whitespaces)) else { continue }
            env[key] = mcpTomlString(pieces[1]) ?? pieces[1].trimmingCharacters(in: .whitespaces)
        }
        return env
    }

    static func mcpUnquote(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("\""), let decoded = try? JSONDecoder().decode(String.self, from: Data(trimmed.utf8)) {
            return decoded
        }
        if trimmed.hasPrefix("'"), trimmed.hasSuffix("'"), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    /// Splits a TOML table path such as `mcp_servers."my.server"` or
    /// `mcp_servers.my_server.env` into the server name and optional sub-table.
    static func mcpTomlServerKey(_ table: String) -> (name: String, sub: String?)? {
        let prefix = "mcp_servers."
        guard table.hasPrefix(prefix) else { return nil }
        let rest = String(table.dropFirst(prefix.count))
        guard !rest.isEmpty else { return nil }
        if rest.hasPrefix("\"") || rest.hasPrefix("'") {
            let quote = rest.first!
            var index = rest.index(after: rest.startIndex)
            var raw = String(quote)
            var escaped = false
            while index < rest.endIndex {
                let character = rest[index]
                raw.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" && quote == "\"" {
                    escaped = true
                } else if character == quote {
                    index = rest.index(after: index)
                    break
                }
                index = rest.index(after: index)
            }
            guard let name = mcpUnquote(raw), !name.isEmpty else { return nil }
            let remainder = String(rest[index...])
            if remainder.isEmpty { return (name, nil) }
            guard remainder.hasPrefix(".") else { return nil }
            return (name, String(remainder.dropFirst()))
        }
        guard let dot = rest.firstIndex(of: ".") else { return (rest, nil) }
        return (String(rest[..<dot]), String(rest[rest.index(after: dot)...]))
    }
}

// MARK: - DeepSeek Harness YAML patch

private extension AgentIntegration {
    private struct DSHListEntry {
        let serverName: String?
        let entry: Range<Int>
        let owner: Range<Int>
        let ownerIsInsert: Bool
    }

    /// Scans root-level patch list items. MCP registrations may be nested under
    /// `- insert:` or be a root-level `- id:` item.
    private static func mcpDSHEntries(_ lines: [String]) -> [DSHListEntry] {
        let roots = lines.indices.filter { index in
            let line = lines[index]
            guard let first = line.first, first != " ", first != "\t" else { return false }
            return line.trimmingCharacters(in: .whitespaces).hasPrefix("- ")
        }
        var entries: [DSHListEntry] = []
        for (position, start) in roots.enumerated() {
            let end = position + 1 < roots.count ? roots[position + 1] : lines.count
            let head = lines[start].trimmingCharacters(in: .whitespaces)
            if head.hasPrefix("- insert:") {
                var starts: [Int] = []
                for index in (start + 1)..<end {
                    if lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("- id:") {
                        starts.append(index)
                    }
                }
                for (index, entryStart) in starts.enumerated() {
                    let entryEnd = index + 1 < starts.count ? starts[index + 1] : end
                    let entry = Array(lines[entryStart..<entryEnd])
                    entries.append(DSHListEntry(
                        serverName: entry.compactMap { mcpYAMLField($0, "serverName:") }.first,
                        entry: entryStart..<entryEnd,
                        owner: start..<end,
                        ownerIsInsert: true
                    ))
                }
            } else if head.hasPrefix("- id:") {
                let entry = Array(lines[start..<end])
                entries.append(DSHListEntry(
                    serverName: entry.compactMap { mcpYAMLField($0, "serverName:") }.first,
                    entry: start..<end,
                    owner: start..<end,
                    ownerIsInsert: false
                ))
            }
        }
        return entries
    }

    static func mcpDSHDefinitions(_ text: String) -> [MCPServerDefinition] {
        let lines = text.components(separatedBy: .newlines)
        return mcpDSHEntries(lines).compactMap { entry in
            guard let name = entry.serverName,
                  let config = mcpDSHConfig(Array(lines[entry.entry])) else { return nil }
            return MCPServerDefinition(name: name, config: config)
        }
    }

    static func mcpDSHConfig(_ block: [String]) -> MCPServerConfig? {
        let command = block.compactMap({ mcpYAMLField($0, "command:") }).first
        let url = block.compactMap({ mcpYAMLField($0, "url:") }).first
        guard command != nil || url != nil else { return nil }
        let args = block.compactMap({ mcpYAMLField($0, "args:") }).first.flatMap(mcpYAMLArray) ?? []
        let transport = block.compactMap({ mcpYAMLField($0, "transport:") }).first
        let timeout = block.compactMap({ mcpYAMLField($0, "toolCallTimeoutMs:") }).first.flatMap { Int($0) }
        return MCPServerConfig(
            command: command,
            args: args,
            env: mcpYAMLMap(block, key: "env"),
            headers: mcpYAMLMap(block, key: "headers"),
            url: url,
            transport: transport ?? (url == nil ? "stdio" : "streamable-http"),
            toolTimeoutSec: timeout.map { $0 / 1000 }
        )
    }

    /// Reads a nested YAML map such as `env:` or `headers:` from one plugin entry.
    static func mcpYAMLMap(_ block: [String], key: String) -> [String: String] {
        guard let start = block.firstIndex(where: {
            let trimmed = $0.trimmingCharacters(in: .whitespaces)
            return trimmed == "\(key):" || trimmed.hasPrefix("\(key): ")
        }) else { return [:] }
        let baseIndent = block[start].prefix { $0 == " " }.count
        var map: [String: String] = [:]
        for line in block[(start + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if line.prefix(while: { $0 == " " }).count <= baseIndent { break }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let field = mcpYAMLUnquote(String(trimmed[..<colon]))
            let value = mcpYAMLUnquote(String(trimmed[trimmed.index(after: colon)...]))
            if !field.isEmpty { map[field] = value }
        }
        return map
    }

    static func mcpYAMLField(_ line: String, _ prefix: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(prefix) else { return nil }
        return mcpYAMLUnquote(String(trimmed.dropFirst(prefix.count)))
    }

    static func mcpYAMLUnquote(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\""), let decoded = try? JSONDecoder().decode(String.self, from: Data(trimmed.utf8)) {
            return decoded
        }
        if trimmed.hasPrefix("'"), trimmed.hasSuffix("'"), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    static func mcpYAMLArray(_ value: String) -> [String] {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { return [] }
        let inner = String(trimmed.dropFirst().dropLast())
        return mcpSplitOutsideQuotes(inner, separator: ",").map(mcpYAMLUnquote).filter { !$0.isEmpty }
    }

    /// Splits inline TOML/YAML values without breaking commas inside quoted strings.
    static func mcpSplitOutsideQuotes(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        for character in text {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\", quote == "\"" {
                current.append(character)
                escaped = true
                continue
            }
            if let active = quote {
                current.append(character)
                if character == active { quote = nil }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                current.append(character)
                continue
            }
            if character == separator {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        return parts
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func mcpSetDSH(_ definition: MCPServerDefinition?, name: String, url: URL, enabled: Bool) throws -> [String] {
        guard name.range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil else {
            throw CaptureError.invalid("DeepSeek Harness MCP server names must use letters, numbers, underscores or hyphens (max 32 characters)")
        }
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let existing = Set(mcpDSHDefinitions(old).map(\.name))
        if enabled && existing.contains(name) { return ["Already configured: \(url.lastPathComponent)"] }
        if !enabled && !existing.contains(name) { return ["Not configured: \(url.lastPathComponent)"] }
        guard enabled else {
            let new = mcpRemoveDSHServer(old, name: name)
            return try mcpWrite(url: url, old: old, new: new)
        }
        guard let definition else { throw CaptureError.invalid("Missing MCP definition for \(name)") }
        let config = definition.config
        let remote = try mcpRequireTransport(config, name: name)
        if remote { try mcpRequireStreamableHTTP(config, name: name, target: "DeepSeek Harness") }
        var block = [
            "- insert:",
            "    - id: \(name)",
            "      name: '@deepseek-ai/dsh-mcp-client'",
            "      config:",
            "        serverName: \(name)",
            "        transport: \(remote ? "streamable-http" : "stdio")"
        ]
        if let command = config.command, !command.isEmpty {
            block.append("        command: \(mcpYAMLQuote(command))")
            block.append("        args: [\(config.args.map(mcpYAMLQuote).joined(separator: ", "))]")
        }
        if let endpoint = config.url, !endpoint.isEmpty { block.append("        url: \(mcpYAMLQuote(endpoint))") }
        if remote, !config.headers.isEmpty {
            block.append("        headers:")
            for key in config.headers.keys.sorted() {
                block.append("          \(mcpYAMLQuote(key)): \(mcpYAMLQuote(config.headers[key] ?? ""))")
            }
        }
        if !config.env.isEmpty {
            block.append("        env:")
            for key in config.env.keys.sorted() {
                block.append("          \(mcpYAMLQuote(key)): \(mcpYAMLQuote(config.env[key] ?? ""))")
            }
        }
        if let timeout = config.toolTimeoutSec {
            block.append("        toolCallTimeoutMs: \(timeout * 1000)")
        }
        let rendered = old.trimmingCharacters(in: .newlines)
        let new = (rendered.isEmpty ? "" : rendered + "\n") + block.joined(separator: "\n") + "\n"
        return try mcpWrite(url: url, old: old, new: new)
    }

    static func mcpRemoveDSHServer(_ text: String, name: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        let entries = mcpDSHEntries(lines)
        let matching = entries.filter { $0.serverName == name }
        guard !matching.isEmpty else { return text }
        var dropped = Set<Int>()
        for entry in matching {
            dropped.formUnion(entry.entry)
            if entry.ownerIsInsert {
                let siblings = entries.filter { $0.owner == entry.owner }
                if siblings.allSatisfy({ $0.serverName == name }) {
                    dropped.formUnion(entry.owner)
                }
            }
        }
        return lines.enumerated().filter { !dropped.contains($0.offset) }.map(\.element).joined(separator: "\n")
    }

    static func mcpYAMLQuote(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(value)) ?? Data("\"\"".utf8), as: UTF8.self)
    }
}

// MARK: - Files

private extension AgentIntegration {
    /// Validates that one server declares exactly one transport. Returns true for URL-based servers.
    static func mcpRequireTransport(_ config: MCPServerConfig, name: String) throws -> Bool {
        let hasCommand = config.command?.isEmpty == false
        let hasURL = config.url?.isEmpty == false
        if !hasCommand && !hasURL {
            throw CaptureError.invalid("MCP server \(name) has no command or URL")
        }
        if hasCommand && hasURL {
            throw CaptureError.invalid("MCP server \(name) defines both a command and a URL; keep only one")
        }
        return hasURL
    }

    static func mcpRequireStreamableHTTP(_ config: MCPServerConfig, name: String, target: String) throws {
        guard config.transport?.lowercased() != "sse" else {
            throw CaptureError.invalid("\(target) only supports Streamable HTTP for remote MCP servers; \(name) uses legacy SSE")
        }
    }

    static func mcpWrite(url: URL, old: String, new: String) throws -> [String] {
        guard old != new else { return ["Unchanged: \(url.path)"] }
        var messages: [String] = []
        if FileManager.default.fileExists(atPath: url.path) {
            let backup = url.path + ".bak-contextweave-" + UUID().uuidString
            try FileManager.default.copyItem(atPath: url.path, toPath: backup)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup)
            messages.append("Backup: \(backup)")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(new.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        messages.append("Updated: \(url.path)")
        return messages
    }
}
