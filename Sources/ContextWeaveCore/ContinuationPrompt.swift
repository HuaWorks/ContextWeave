import Foundation

/// The selected conversation a handoff should continue. The MCP prompt names it and does not include the transcript.
public struct ContinuationBrief: Sendable, Equatable {
    public let projectID: String
    public let agent: String
    public let sessionID: String
    public let title: String

    public init(projectID: String, agent: String, sessionID: String, title: String) {
        self.projectID = projectID
        self.agent = agent
        self.sessionID = sessionID
        self.title = title
    }
}

/// A prompt that tells another agent which conversation to load through MCP.
public enum ContinuationPrompt {
    public static func normalized(_ title: String) -> String {
        title.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func text(_ brief: ContinuationBrief, chinese: Bool) -> String {
        let source = displayName(brief.agent)
        let title = brief.title.isEmpty ? brief.sessionID : brief.title
        if chinese {
            return """
            接续这一条已有对话。调用 memory_read_agent 读取它，并据此理解问题。不要改接到同项目里的其他对话。

            project: \(brief.projectID)
            agent: \(brief.agent)
            session_id: \(brief.sessionID)
            session_name: \(title)

            来源是 \(source)。session_id 是唯一编号；名称相同时以 session_id 为准。
            """
        }
        return """
        Continue this existing conversation. Call memory_read_agent, read it, and understand the problem from that result. Do not switch to another conversation in the same project.

        project: \(brief.projectID)
        agent: \(brief.agent)
        session_id: \(brief.sessionID)
        session_name: \(title)

        Source is \(source). session_id is the unique id; when names match, session_id wins.
        """
    }

    private static func displayName(_ agent: String) -> String {
        switch agent {
        case "dsh": "DeepSeek Harness"
        case "cursor": "Cursor"
        case "antigravity": "Antigravity"
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "opencode": "OpenCode"
        case "mimo": "MiMo Code"
        case "zcode": "ZCode"
        case "grokbuild": "Grok CLI"
        default: agent
        }
    }
}

public enum HandoffLaunch {
    public static let promptLimit = 96_000
    public static func command(_ id: String) -> [String]? {
        switch id {
        case "codex", "claude": [id]
        case "cursor": ["cursor-agent"]
        case "dsh": ["dsh", "headless"]
        case "antigravity": ["agy", "-i"]
        case "opencode", "mimo", "zcode": [id, "--prompt"]
        case "grokbuild": ["grok", "--prompt"]
        default: nil
        }
    }

    public static func mask(_ text: String) -> String {
        var value = text
        for pattern in [#"(?i)\b(sk-|ghp_|github_pat_|xox[baprs]-)[a-z0-9_-]{8,}"#,
                        #"(?i)\bbearer\s+[a-z0-9._~+/-]+=*"#,
                        #"(?i)\b(?:api[_-]?key|password|access[_-]?token|secret)\b[\\"]*\s*[:=]\s*[\\"]*[^\s"\\,}]+"#,
                        #"(?s)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----"#] {
            value = value.replacingOccurrences(of: pattern, with: "[REDACTED]", options: .regularExpression)
        }
        return value
    }

    public static func terminalScript(executable: String, target: String, workspace: String) throws -> String {
        guard let command = command(target), executable.hasPrefix("/"), workspace.hasPrefix("/") else {
            throw CaptureError.invalid("Invalid handoff target")
        }
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let args = ([executable] + command.dropFirst()).map(quote).joined(separator: " ")
        let folder = URL(fileURLWithPath: executable).deletingLastPathComponent().path
        return """
        #!/bin/bash
        set -eu
        dir=$(/usr/bin/dirname "$0")
        prompt=$(/bin/cat "$dir/prompt")
        /bin/rm -f "$dir/prompt" "$0"
        /bin/rmdir "$dir" || true
        export PATH=\(quote(folder)):"$PATH"
        cd -- \(quote(workspace))
        exec \(args) "$prompt"
        """
    }
}
