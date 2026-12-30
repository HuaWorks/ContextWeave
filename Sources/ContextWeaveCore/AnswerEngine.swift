import Foundation

/// Per-invocation model provider override for a direct answer.
///
/// The endpoint, key and model are passed to the agent CLI for this one process
/// only (Claude: a private temporary `--settings` file, Codex: `-c` config plus
/// an environment variable, DSH: an isolated temporary home). The agent's own
/// config files are never modified, so choosing a provider in a conversation
/// stays local to that request.
public struct AnswerProviderRoute: Sendable, Equatable {
    public let name: String
    public let format: ModelProviderFormat
    public let baseURL: String
    public let apiKey: String
    public let model: String

    public init(name: String, format: ModelProviderFormat, baseURL: String, apiKey: String, model: String) {
        self.name = name
        self.format = format
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }
}

/// One direct-answer exchange shown under a captured session.
public struct AnswerExchange: Sendable, Equatable, Identifiable {
    public let id: UUID
    public static func merging(saved: [Self], local: [Self]) -> [Self] {
        let ids = Set(saved.map(\.id))
        return saved + local.filter { !ids.contains($0.id) }
    }

    public let question: String
    public let agent: String
    public var answer: String?
    public var failure: String?
    public var finishedAt: Date?

    public init(id: UUID = UUID(), question: String, agent: String, answer: String? = nil, failure: String? = nil, finishedAt: Date? = nil) {
        self.id = id
        self.question = question
        self.agent = agent
        self.answer = answer
        self.failure = failure
        self.finishedAt = finishedAt
    }
}

/// Prompt that turns an agent CLI into ContextWeave's direct answer engine.
/// The prompt embeds the captured context because headless runs may not load MCP tools.
public enum AnswerPrompt {
    public static func build(context: String?, question: String, chinese: Bool) -> String {
        let excerpt = (context ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if chinese {
            var parts: [String] = []
            parts.append(
                """
                你是 ContextWeave 的直接回答助手。用户正在查看一条已捕获的 agent 会话，并直接向你提问。\
                请只回答问题本身：不要修改文件、不要执行命令、不要调用工具。回答直接、简洁，使用中文。
                """
            )
            if !excerpt.isEmpty {
                parts.append(
                    """
                    下面是该会话与项目的上下文摘录（可能经过路径脱敏；[PROJECT] 表示项目内相对路径前缀）：

                    \(excerpt)
                    """
                )
            }
            parts.append("用户问题：\(question)")
            return parts.joined(separator: "\n\n")
        }
        var parts: [String] = []
        parts.append(
            """
            You are ContextWeave's direct answer assistant. The user is viewing a captured agent \
            conversation and asks you a question directly. Answer the question only: do not modify \
            files, run commands, or call tools. Be direct and concise.
            """
        )
        if !excerpt.isEmpty {
            parts.append(
                """
                Below is an excerpt of the captured conversation and project context (paths may be \
                redacted; [PROJECT] marks the project-relative path prefix):

                \(excerpt)
                """
            )
        }
        parts.append("User question: \(question)")
        return parts.joined(separator: "\n\n")
    }
}

/// Per-agent headless invocation: command line plus output decoding.
public enum AnswerAgent {
    /// Agents that can answer directly in headless mode, in picker order.
    public static let supported: [String] = ["claude", "codex", "dsh"]
    /// Environment variable that carries Codex's per-invocation bearer key, so
    /// the key never appears in the process argument list.
    public static let codexAPIKeyEnvironment = "CONTEXTWEAVE_CODEX_ANSWER_KEY"

    public static func executableNames(for agent: String) -> [String] {
        switch agent {
        case "claude": ["claude"]
        case "codex": ["codex"]
        case "dsh": ["dsh"]
        default: []
        }
    }

    /// Whether the agent's own built-in login can answer without a model
    /// provider. DSH headless runs use an isolated profile that requires an
    /// explicitly chosen provider.
    public static func supportsLocalLogin(_ agent: String) -> Bool {
        ["claude", "codex"].contains(agent)
    }

    /// Wire formats a headless answer can use for this agent.
    public static func supportedFormats(for agent: String) -> [ModelProviderFormat] {
        switch agent {
        case "claude": [.anthropic]
        // Current Codex CLI only accepts `wire_api = "responses"`; a
        // Chat-Completions-only endpoint cannot serve it.
        case "codex": [.openAIResponses]
        case "dsh": ModelProviderFormat.allCases
        default: []
        }
    }

    public static func supports(format: ModelProviderFormat, for agent: String) -> Bool {
        supportedFormats(for: agent).contains(format)
    }

    /// Arguments for a one-shot headless run that prints the final answer.
    ///
    /// Session persistence is explicitly disabled: these are throwaway answers,
    /// and saving them would push the Q&A into the agent's own history and get
    /// it re-captured by ContextWeave as a new session.
    public static func arguments(
        for agent: String,
        prompt: String,
        provider: AnswerProviderRoute? = nil,
        claudeSettingsPath: String? = nil
    ) -> [String]? {
        if let provider, !supports(format: provider.format, for: agent) { return nil }
        switch agent {
        case "claude":
            var args = ["-p", "--output-format", "json", "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--disable-slash-commands"]
            if let provider {
                // The private settings file is prepared by AnswerRunner; its
                // path (not the key) appears on the command line.
                guard let claudeSettingsPath else { return nil }
                args += ["--settings", claudeSettingsPath]
                if !provider.model.isEmpty {
                    args += ["--model", provider.model]
                }
            }
            args.append(prompt)
            return args
        case "codex":
            var args = ["exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral"]
            if let provider {
                // One-off config overrides: Codex's `-c` values are parsed as
                // TOML, so strings are quoted/escaped.
                args += ["-c", "model_provider=\"contextweave\""]
                args += ["-c", "model_providers.contextweave.name=\"ContextWeave\""]
                args += ["-c", "model_providers.contextweave.base_url=\(tomlString(provider.baseURL))"]
                args += ["-c", "model_providers.contextweave.wire_api=\"responses\""]
                args += ["-c", "model_providers.contextweave.env_key=\(tomlString(codexAPIKeyEnvironment))"]
                args += ["-c", "model_providers.contextweave.requires_openai_auth=false"]
                if !provider.model.isEmpty {
                    args += ["--model", provider.model]
                }
            }
            args.append(prompt)
            return args
        case "dsh":
            // The provider endpoint/model/key are injected through a throwaway
            // DSH_HOME profile (see DSHAnswerProfile), never the real config.
            guard provider != nil else { return nil }
            return [
                "--profile", "headless",
                "--permission-mode", "read-only",
                "--approval-policy", "never",
                prompt
            ]
        default: return nil
        }
    }

    private static func tomlString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    /// Extracts the final answer from the agent's standard output.
    public static func parse(_ agent: String, stdout: String) throws -> String {
        switch agent {
        case "claude": return try parseClaude(stdout)
        case "codex": return try parseCodex(stdout)
        case "dsh":
            let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw AnswerEngineError.failed("empty agent output") }
            return trimmed
        default: throw AnswerEngineError.unsupportedAgent(agent)
        }
    }

    /// Finds the agent executable in PATH and common install locations, mirroring the app catalog.
    public static func resolveExecutable(_ agent: String) -> String? {
        resolveExecutable(names: executableNames(for: agent))
    }

    public static func resolveExecutable(names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var directories = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        directories.append(home.appendingPathComponent(".local/bin").path)
        for folder in [".opencode/bin", ".grok/bin", ".zcode/bin", ".mimo/bin", ".mimocode/bin", ".volta/bin", ".bun/bin"] {
            directories.append(home.appendingPathComponent(folder).path)
        }
        directories.append("/opt/homebrew/bin")
        directories.append("/usr/local/bin")
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? FileManager.default.contentsOfDirectory(at: nvm, includingPropertiesForKeys: nil) {
            directories.append(contentsOf: versions.map { $0.appendingPathComponent("bin").path })
        }
        var seen = Set<String>()
        for directory in directories where seen.insert(directory).inserted {
            for name in names {
                let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name).path
                if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
            }
        }
        return nil
    }

    /// Environment for a headless child process.
    ///
    /// GUI apps launched from Finder keep launchd's minimal PATH, which omits
    /// nvm/Homebrew directories. Codex and DSH launchers are
    /// `#!/usr/bin/env node` scripts, so without their own directory on PATH
    /// the kernel cannot find `node` even though we resolved the launcher.
    public static func childEnvironment(
        executable: String,
        overrides: [String: String],
        base: [String: String]
    ) -> [String: String] {
        var merged = base
        for (key, value) in overrides { merged[key] = value }
        let directory = URL(fileURLWithPath: executable).deletingLastPathComponent().path
        let current = merged["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let entries = current.split(separator: ":").map(String.init)
        if !directory.isEmpty, !entries.contains(directory) {
            merged["PATH"] = ([directory] + entries).joined(separator: ":")
        }
        return merged
    }

    /// Codex streams JSONL events (`item.completed` carries `agent_message` items).
    private static func parseCodex(_ stdout: String) throws -> String {
        var messages: [String] = []
        for line in stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = object["type"] as? String,
                  type == "item.completed",
                  let item = object["item"] as? [String: Any],
                  let itemType = item["type"] as? String,
                  itemType == "agent_message" || itemType == "assistant_message",
                  let text = (item["text"] as? String) ?? (item["content"] as? String) else { continue }
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty, !messages.contains(normalized) { messages.append(normalized) }
        }
        guard !messages.isEmpty else { throw AnswerEngineError.failed("no answer in agent output") }
        return messages.joined(separator: "\n\n")
    }

    /// Claude prints one JSON envelope with the final text in `result`.
    private static func parseClaude(_ stdout: String) throws -> String {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AnswerEngineError.failed("empty agent output") }
        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let isError = object["is_error"] as? Bool, isError {
                throw AnswerEngineError.failed("Agent reported an error")
            }
            if let result = object["result"] as? String,
               !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return result
            }
        }
        return trimmed
    }
}

/// A short-lived, owner-only `--settings` file for one Claude answer run.
/// Keeping the token out of the command line prevents it from showing up in
/// process listings while the agent is running.
struct ClaudeAnswerSettingsFile {
    let url: URL

    static func prepare(provider: AnswerProviderRoute) throws -> ClaudeAnswerSettingsFile {
        let settings: [String: Any] = [
            "env": [
                "ANTHROPIC_BASE_URL": provider.baseURL,
                "ANTHROPIC_AUTH_TOKEN": provider.apiKey
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("contextweave-claude-answer-\(UUID().uuidString).json")
        let descriptor = open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return ClaudeAnswerSettingsFile(url: url)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }
}

public enum AnswerEngineError: LocalizedError {
    case unsupportedAgent(String)
    case executableNotFound(String)
    case failed(String)
    case timeout
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupportedAgent(let agent): "\(agent) cannot answer directly yet"
        case .executableNotFound(let agent): "No \(agent) executable found on this Mac"
        case .failed(let detail): detail
        case .timeout: "The agent did not answer in time"
        case .cancelled: "Cancelled"
        }
    }
}

public struct AnswerResult: Sendable, Equatable {
    public let agent: String
    public let text: String
    public let seconds: TimeInterval

    public init(agent: String, text: String, seconds: TimeInterval) {
        self.agent = agent
        self.text = text
        self.seconds = seconds
    }
}

/// Runs an agent CLI headless and returns its final answer.
public enum AnswerRunner {
    public static let defaultTimeout: TimeInterval = 300

    public static func run(
        agent: String,
        prompt: String,
        timeout: TimeInterval = defaultTimeout,
        executable: String? = nil,
        provider: AnswerProviderRoute? = nil
    ) async throws -> AnswerResult {
        try Task.checkCancellation()
        if let provider, !ModelProviderEndpoint.isSafe(provider.baseURL) {
            throw AnswerEngineError.failed("Unsafe model endpoint")
        }
        var dshProfile: DSHAnswerProfile?
        var claudeSettings: ClaudeAnswerSettingsFile?
        var environment: [String: String] = [:]
        if agent == "dsh" {
            guard let provider else {
                throw AnswerEngineError.failed("DeepSeek Harness needs a model provider for direct answers")
            }
            dshProfile = try DSHAnswerProfile.prepare(provider: provider)
            environment = dshProfile?.environment ?? [:]
        } else if agent == "codex", let provider {
            // Codex reads the key from this variable (`env_key` override), so it
            // never appears in the process arguments.
            environment[AnswerAgent.codexAPIKeyEnvironment] = provider.apiKey
        } else if agent == "claude", let provider {
            claudeSettings = try ClaudeAnswerSettingsFile.prepare(provider: provider)
        }
        defer {
            dshProfile?.cleanup()
            claudeSettings?.cleanup()
        }
        guard let arguments = AnswerAgent.arguments(
            for: agent,
            prompt: prompt,
            provider: provider,
            claudeSettingsPath: claudeSettings?.url.path
        ) else {
            throw AnswerEngineError.unsupportedAgent(agent)
        }
        let path: String
        if let executable {
            path = executable
        } else if let resolved = AnswerAgent.resolveExecutable(agent) {
            path = resolved
        } else {
            throw AnswerEngineError.executableNotFound(agent)
        }
        let started = Date()
        let text = try await AnswerProcess(
            agent: agent,
            executable: path,
            arguments: arguments,
            environment: environment
        )
            .run(timeout: timeout)
        try Task.checkCancellation()
        let safe = provider.flatMap { $0.apiKey.isEmpty ? nil : $0.apiKey }
            .map { text.replacingOccurrences(of: $0, with: "[REDACTED]") } ?? text
        return AnswerResult(agent: agent, text: safe, seconds: Date().timeIntervalSince(started))
    }
}

/// One headless process run with timeout and cooperative cancellation.
private final class AnswerProcess: @unchecked Sendable {
    private let agent: String
    private let executable: String
    private let arguments: [String]
    private let environment: [String: String]
    private let lock = NSLock()
    private var process: Process?
    private var continuation: CheckedContinuation<String, Error>?
    private var resumed = false

    init(agent: String, executable: String, arguments: [String], environment: [String: String] = [:]) {
        self.agent = agent
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }

    func run(timeout: TimeInterval) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(timeout: timeout, continuation: continuation)
            }
        } onCancel: {
            cancel()
        }
    }

    private func start(timeout: TimeInterval, continuation: CheckedContinuation<String, Error>) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        // Claude and Codex accept stdin. Keep question/history out of process listings.
        var base = ProcessInfo.processInfo.environment
        if agent == "claude", arguments.contains("--settings") {
            for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN"] {
                base.removeValue(forKey: key)
            }
        }
        process.environment = AnswerAgent.childEnvironment(
            executable: executable,
            overrides: environment,
            base: base
        )
        if agent == "dsh" {
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
        } else {
            process.arguments = Array(arguments.dropLast()) + (agent == "codex" ? ["-"] : [])
            // An unlinked, private file avoids pipe backpressure for long prompts.
            var path = Array((NSTemporaryDirectory() + "/cw-input.XXXXXX").utf8CString)
            let fd = mkstemp(&path)
            guard fd >= 0 else {
                continuation.resume(throwing: AnswerEngineError.failed("Cannot prepare input"))
                return
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                guard unlink(path) == 0 else { throw POSIXError(.EIO) }
                try handle.write(contentsOf: Data((arguments.last ?? "").utf8))
                try handle.seek(toOffset: 0)
                process.standardInput = handle
            } catch {
                continuation.resume(throwing: AnswerEngineError.failed("Cannot prepare input"))
                return
            }
        }
        let stdout = Pipe()
        process.standardOutput = stdout
        // Diagnostics can contain credentials and must never enter history.
        process.standardError = FileHandle.nullDevice

        lock.lock()
        guard !resumed else {
            lock.unlock()
            continuation.resume(throwing: AnswerEngineError.cancelled)
            return
        }
        self.continuation = continuation
        self.process = process
        do {
            try process.run()
            lock.unlock()
        } catch {
            lock.unlock()
            finish(.failure(AnswerEngineError.failed("Cannot start answer engine")))
            return
        }
        let workers = DispatchQueue.global(qos: .userInitiated)
        workers.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.stop(.timeout)
        }
        workers.async {
            do {
                var data = Data()
                while let part = try stdout.fileHandleForReading.read(upToCount: 65536), !part.isEmpty {
                    guard data.count + part.count <= 8 * 1024 * 1024 else {
                        self.stop(.failed("Agent output exceeded the size limit"))
                        return
                    }
                    data.append(part)
                }
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    self.finish(.failure(AnswerEngineError.failed("Agent exited with status \(process.terminationStatus)")))
                    return
                }
                self.finish(.success(try AnswerAgent.parse(self.agent, stdout: String(decoding: data, as: UTF8.self))))
            } catch {
                self.stop(.failed("Could not read the agent response"))
            }
        }
    }

    private func cancel() { stop(.cancelled) }

    private func stop(_ error: AnswerEngineError) {
        lock.lock()
        guard !resumed else { lock.unlock(); return }
        resumed = true
        let callback = continuation
        continuation = nil
        if let process, process.isRunning {
            let pid = process.processIdentifier
            // Only signal an isolated group owned by this invocation.
            if pid > 1 { kill(getpgid(pid) == pid ? -pid : pid, SIGKILL) }
        }
        lock.unlock()
        callback?.resume(throwing: error)
    }

    private func finish(_ result: Result<String, Error>) {
        lock.lock()
        let continuation = self.continuation
        let already = resumed
        resumed = true
        self.continuation = nil
        lock.unlock()
        guard !already, let continuation else { return }
        continuation.resume(with: result)
    }
}
