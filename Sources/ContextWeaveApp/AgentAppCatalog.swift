import AppKit
import Foundation

struct AgentInstallInfo: Identifiable, Equatable, Sendable {
    let agent: String
    var path: String?
    var version: String?
    var installed: Bool
    var packageSource: String?
    /// True when the version still has to be read from the executable.
    var readsVersion: Bool

    var id: String { agent }
}

struct AgentAppSpec: Equatable, Sendable {
    let id: String
    let name: String
    let binaries: [String]
    let extraDirectories: [String]
    let bundleID: String?
    let configDirectory: String?
    let installCommand: String?
    let hintKey: String
    let captures: Bool
    let managesMCP: Bool
}

enum AgentAppCatalog {
    static let apps: [AgentAppSpec] = [
        spec("claude", "Claude Code", binaries: ["claude"], install: claudeInstall, hint: "agents.page.viaScript", captures: true, mcp: true),
        spec("codex", "Codex", binaries: ["codex"], install: "npm i -g @openai/codex@latest", hint: "agents.page.viaNpm", captures: true, mcp: true),
        spec("cursor", "Cursor", binaries: ["cursor"], hint: "agents.page.viaApp", captures: true, mcp: true),
        spec("gemini", "Gemini CLI", binaries: ["gemini"], install: "npm i -g @google/gemini-cli@latest", hint: "agents.page.viaNpm"),
        spec("grokbuild", "Grok Build", binaries: ["grok"], extraDirectories: [".grok/bin"], install: grokInstall, hint: "agents.page.viaNpm", captures: true),
        spec("opencode", "OpenCode", binaries: ["opencode"], extraDirectories: [".opencode/bin"], configDirectory: ".local/share/opencode", install: opencodeInstall, hint: "agents.page.viaScript", captures: true),
        spec("openclaw", "OpenClaw", binaries: ["openclaw"], install: "npm i -g openclaw@latest", hint: "agents.page.viaNpm"),
        spec("hermes", "Hermes", binaries: ["hermes"], install: hermesInstall, hint: "agents.page.viaScript"),
        spec("pi", "Pi", binaries: ["pi"], install: "npm i -g @earendil-works/pi-coding-agent@latest", hint: "agents.page.viaNpm"),
        spec("mcode", "MiniMax Code", binaries: ["mcode"], install: mcodeInstall, hint: "agents.page.viaScript"),
        spec("kimi", "Kimi Code", binaries: ["kimi"], install: kimiInstall, hint: "agents.page.viaScript"),
        spec("dsh", "DeepSeek Harness", binaries: ["dsh"], install: "npm i -g @deepseek-ai/dsh@latest --engine-strict", hint: "agents.page.viaNpm", captures: true, mcp: true),
        spec("antigravity", "Antigravity", binaries: ["agy"], install: agyInstall, hint: "agents.page.viaScript", captures: true, mcp: true),
        spec("omp", "Oh My Pi", binaries: ["omp"], install: "bun install -g @oh-my-pi/pi-coding-agent@latest", hint: "agents.page.viaBun"),
        spec("copilot", "GitHub Copilot CLI", binaries: ["copilot"], install: "npm i -g @github/copilot@latest", hint: "agents.page.viaNpm"),
        spec("workbuddy", "WorkBuddy", configDirectory: ".workbuddy", hint: "agents.page.viaConfig"),
        spec("codebuddy", "CodeBuddy", binaries: ["codebuddy"], install: "npm i -g @tencent-ai/codebuddy-code@latest", hint: "agents.page.viaNpm"),
        spec("mimo", "MiMo Code", binaries: ["mimo"], extraDirectories: [".mimo/bin", ".mimocode/bin"], configDirectory: ".local/share/mimocode", hint: "agents.page.viaConfig", captures: true),
        spec("zcode", "ZCode", binaries: ["zcode"], extraDirectories: [".zcode/bin"], configDirectory: ".zcode", hint: "agents.page.viaConfig", captures: true)
    ]

    static func name(_ id: String) -> String {
        apps.first { $0.id == id }?.name ?? id
    }

    static func spec(_ id: String) -> AgentAppSpec? {
        apps.first { $0.id == id }
    }

    static func snapshot() -> [AgentInstallInfo] {
        apps.map(locate)
    }

    @MainActor private static var installedCache: (ids: Set<String>, timestamp: Date)?

    @MainActor
    static func installedIDs() -> Set<String> {
        if let cached = installedCache, Date().timeIntervalSince(cached.timestamp) < 5 {
            return cached.ids
        }
        let ids = Set(snapshot().filter(\.installed).map(\.agent))
        installedCache = (ids, Date())
        return ids
    }

    @MainActor
    static func invalidateInstalledCache() {
        installedCache = nil
    }

    static func locate(_ app: AgentAppSpec) -> AgentInstallInfo {
        if let path = findExecutable(app.binaries, extraDirectories: app.extraDirectories) {
            let npm = path.contains("/.nvm/") || path.contains("/node_modules/") || path.contains("/node/")
            return AgentInstallInfo(agent: app.id, path: path, version: nil, installed: true, packageSource: npm ? "npm" : nil, readsVersion: true)
        }
        if let bundleID = app.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return AgentInstallInfo(agent: app.id, path: url.path, version: bundleVersion(url), installed: true, packageSource: nil, readsVersion: false)
        }
        if let directory = app.configDirectory {
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(directory)
            if FileManager.default.fileExists(atPath: url.path) {
                return AgentInstallInfo(agent: app.id, path: url.path, version: nil, installed: true, packageSource: nil, readsVersion: false)
            }
        }
        return AgentInstallInfo(agent: app.id, path: nil, version: nil, installed: false, packageSource: nil, readsVersion: false)
    }

    static func openInstallTerminal(id: String, command: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("contextweave-install-\(id).command")
        let script = "#!/bin/bash\nset -euo pipefail\n\(command)\n\(linkStep(binary: spec(id)?.binaries.first))\nprintf '\\n安装结束，可以关闭这个窗口。\\n'\n"
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        NSWorkspace.shared.open(url)
    }

    /// npm drops global CLIs into its prefix bin, which is often off PATH. Link
    /// the fresh CLI into ~/.local/bin so the terminal and this app both see it.
    private static func linkStep(binary: String?) -> String {
        guard let binary, !binary.isEmpty else { return "" }
        return """
        npm_bin="$(npm prefix -g 2>/dev/null || true)/bin"
        if [ -x "$npm_bin/\(binary)" ] && [ ! -e "$HOME/.local/bin/\(binary)" ]; then
            mkdir -p "$HOME/.local/bin"
            ln -s "$npm_bin/\(binary)" "$HOME/.local/bin/\(binary)"
            printf '已链接 %s 到 ~/.local/bin\\n' '\(binary)'
        fi
        """
    }

    static func readVersion(executable path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(6)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile() + errors.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        return firstVersion(in: text)
    }

    static func firstVersion(in text: String) -> String? {
        guard let match = text.range(of: #"\d+\.\d+(?:\.\d+)?(?:[-+][0-9A-Za-z.]+)?"#, options: .regularExpression) else { return nil }
        return String(text[match])
    }

    private static func findExecutable(_ names: [String], extraDirectories: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var directories = extraDirectories.map { home.appendingPathComponent($0).path }
        directories.append(contentsOf: (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init))
        directories.append(home.appendingPathComponent(".local/bin").path)
        directories.append("/opt/homebrew/bin")
        directories.append("/usr/local/bin")
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? FileManager.default.contentsOfDirectory(at: nvm, includingPropertiesForKeys: nil) {
            directories.append(contentsOf: versions.map { $0.appendingPathComponent("bin").path })
        }
        // npm installs global CLIs into a prefix bin that is not always on PATH
        // (a standalone node under ~/.local/lib, for example). Whenever node or
        // npm is visible here, probe the real directory behind its link too.
        for directory in directories {
            for tool in ["npm", "node"] {
                let link = URL(fileURLWithPath: directory).appendingPathComponent(tool)
                if FileManager.default.isExecutableFile(atPath: link.path) {
                    directories.append(link.resolvingSymlinksInPath().deletingLastPathComponent().path)
                }
            }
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

    private static func bundleVersion(_ url: URL) -> String? {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return root["CFBundleShortVersionString"] as? String
    }

    private static func spec(
        _ id: String,
        _ name: String,
        binaries: [String] = [],
        extraDirectories: [String] = [],
        bundleID: String? = nil,
        configDirectory: String? = nil,
        install: String? = nil,
        hint: String,
        captures: Bool = false,
        mcp: Bool = false
    ) -> AgentAppSpec {
        AgentAppSpec(
            id: id,
            name: name,
            binaries: binaries,
            extraDirectories: extraDirectories,
            bundleID: bundleID,
            configDirectory: configDirectory,
            installCommand: install,
            hintKey: hint,
            captures: captures,
            managesMCP: mcp
        )
    }

    private static let claudeInstall = "bash -c 'tmp=$(mktemp) && curl -fsSL https://claude.ai/install.sh -o \"$tmp\" && bash \"$tmp\"; status=$?; rm -f \"$tmp\"; exit $status' || npm i -g @anthropic-ai/claude-code@latest --ignore-scripts=false --include=optional --allow-scripts=@anthropic-ai/claude-code"
    private static let grokInstall = "npm i -g @xai-official/grok@latest --ignore-scripts=false --include=optional --allow-scripts=@xai-official/grok"
    private static let opencodeInstall = "bash -c 'tmp=$(mktemp) && curl -fsSL https://opencode.ai/install -o \"$tmp\" && bash \"$tmp\"; status=$?; rm -f \"$tmp\"; exit $status' || npm i -g opencode-ai@latest --ignore-scripts=false --include=optional --allow-scripts=opencode-ai"
    private static let hermesInstall = "bash -c 'tmp=$(mktemp) && curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh -o \"$tmp\" && bash \"$tmp\"; status=$?; rm -f \"$tmp\"; exit $status'"
    private static let mcodeInstall = "bash -c 'tmp=$(mktemp) && curl -fsSL https://filecdn.minimax.chat/public/install.sh -o \"$tmp\" && bash \"$tmp\"; status=$?; rm -f \"$tmp\"; exit $status' || npm i -g @minimax-ai/code@latest --ignore-scripts=false --include=optional \"--allow-scripts=@minimax-ai/code,better-sqlite3\""
    private static let kimiInstall = "bash -c 'tmp=$(mktemp) && curl -fsSL https://code.kimi.com/kimi-code/install.sh -o \"$tmp\" && bash \"$tmp\"; status=$?; rm -f \"$tmp\"; exit $status'"
    private static let agyInstall = "bash -c 'tmp=$(mktemp) && curl -fsSL https://antigravity.google/cli/install.sh -o \"$tmp\" && bash \"$tmp\"; status=$?; rm -f \"$tmp\"; exit $status'"
}
