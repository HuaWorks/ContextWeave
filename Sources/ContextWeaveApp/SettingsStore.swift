import Foundation
import Combine
import ContextWeaveCore

/// Persists settings to the shared JSON file so the MCP helper resolves the same paths.
@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var settings: AppSettings
    @Published private(set) var error: String?
    let fileURL: URL
    private let writer = DispatchQueue(label: "contextweave.settings.writer", qos: .utility)
    private var writeRevision = 0

    init(fileURL: URL = SettingsFile.defaultURL()) {
        self.fileURL = fileURL
        var readError: Error?
        do {
            settings = try SettingsFile.read(from: fileURL)
        } catch {
            settings = AppSettings()
            if FileManager.default.fileExists(atPath: fileURL.path) { readError = error }
        }
        AppLanguage.apply(settings.language)
        if let readError {
            self.error = AppLanguage.text("settings.error.read") + " " + readError.localizedDescription
        }
    }

    /// Serialize with already queued settings writes. Publish only after the file is committed.
    func commitProvider(_ change: (inout AppSettings) -> Void) throws {
        var copy = settings
        change(&copy)
        guard copy != settings else { return }
        let url = fileURL
        let snapshot = copy
        try writer.sync { try SettingsFile.write(snapshot, to: url) }
        writeRevision += 1
        error = nil
        settings = copy
    }

    func update(_ change: (inout AppSettings) -> Void) {
        var copy = settings
        change(&copy)
        guard copy != settings else { return }
        let languageChanged = copy.language != settings.language
        settings = copy
        if languageChanged { AppLanguage.apply(copy.language) }
        writeRevision += 1
        let revision = writeRevision
        let url = fileURL
        let snapshot = copy
        writer.async { [weak self] in
            let failure: String?
            do { try SettingsFile.write(snapshot, to: url); failure = nil }
            catch { failure = error.localizedDescription }
            Task { @MainActor [weak self] in
                guard let self, self.writeRevision == revision else { return }
                self.error = failure.map { AppLanguage.text("settings.error.write") + " " + $0 }
            }
        }
    }
}

enum AppPaths {
    /// The helper lives beside the app binary inside a bundle, or beside the development executable.
    static var helperExecutable: String {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/contextweave-mcp").path
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        return URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("contextweave-mcp")
            .path
    }

    static var helperAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: helperExecutable)
    }

    static var codexHome: URL {
        environmentHome("CODEX_HOME", fallback: ".codex")
    }

    static var dshHome: URL {
        environmentHome("DSH_HOME", fallback: ".dsh")
    }

    static var claudeConfigHome: URL { ClaudePaths().configuration.deletingLastPathComponent() }

    static var claudeCLIAvailable: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        return paths.contains { FileManager.default.isExecutableFile(atPath: URL(fileURLWithPath: $0).appendingPathComponent("claude").path) }
    }

    static var cursorHome: URL {
        environmentHome("CURSOR_HOME", fallback: ".cursor")
    }

    static var antigravityConfigHome: URL {
        environmentHome("ANTIGRAVITY_CONFIG_HOME", fallback: ".gemini/config")
    }

    static var openClawConfigURL: URL {
        if let value = ProcessInfo.processInfo.environment["OPENCLAW_CONFIG_PATH"],
           let path = AppSettings.standardizedPath(value) {
            return URL(fileURLWithPath: path)
        }
        let directory = ProcessInfo.processInfo.environment["OPENCLAW_STATE_DIR"]
            .flatMap { AppSettings.standardizedPath($0) }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".openclaw", isDirectory: true)
        return directory.appendingPathComponent("openclaw.json")
    }

    static var openCodeConfigURL: URL {
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["OPENCODE_CONFIG"],
           let path = AppSettings.standardizedPath(value) {
            return URL(fileURLWithPath: path)
        }
        let directory: URL
        if let value = environment["OPENCODE_CONFIG_DIR"],
           let path = AppSettings.standardizedPath(value) {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            let configHome = environment["XDG_CONFIG_HOME"]
                .flatMap { AppSettings.standardizedPath($0) }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
            directory = configHome.appendingPathComponent("opencode", isDirectory: true)
        }
        let jsonc = directory.appendingPathComponent("opencode.jsonc")
        if FileManager.default.fileExists(atPath: jsonc.path) { return jsonc }
        return directory.appendingPathComponent("opencode.json")
    }

    static var claudeSkills: URL { ClaudePaths().directory.appendingPathComponent("skills", isDirectory: true) }
    static var codexSkills: URL { codexHome.appendingPathComponent("skills", isDirectory: true) }
    static var dshSkills: URL { dshHome.appendingPathComponent("skills", isDirectory: true) }
    static var cursorSkills: URL { cursorHome.appendingPathComponent("skills", isDirectory: true) }
    static var antigravitySkills: URL { antigravityConfigHome.appendingPathComponent("skills", isDirectory: true) }

    /// Cross-tool Agent Skills library shared by the supported agents.
    /// `CONTEXTWEAVE_SHARED_SKILLS` overrides it for local verification or custom setups.
    static var sharedSkillDirectory: URL {
        if let value = ProcessInfo.processInfo.environment["CONTEXTWEAVE_SHARED_SKILLS"],
           let path = AppSettings.standardizedPath(value) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agents/skills", isDirectory: true)
    }

    static var skillBackupRoot: URL {
        SettingsFile.defaultURL().deletingLastPathComponent().appendingPathComponent("skill-backups", isDirectory: true)
    }

    static var settingsURL: URL { SettingsFile.defaultURL() }

    static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + String(path.dropFirst(home.count)) }
        return path
    }

    private static func environmentHome(_ key: String, fallback: String) -> URL {
        if let value = ProcessInfo.processInfo.environment[key],
           let path = AppSettings.standardizedPath(value) {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(fallback)
    }
}
