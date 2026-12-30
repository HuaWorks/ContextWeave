import Foundation

/// User-editable configuration shared by the app and the separately launched MCP helper.
/// It is stored as JSON so both processes resolve the same session folders and database.
public struct AppSettings: Codable, Equatable, Sendable {
    /// Absolute path, or empty to use `CODEX_HOME` / the home directory default.
    public var codexSessionsPath: String
    /// Absolute path, or empty to use `DSH_HOME` / the home directory default.
    public var dshSessionsPath: String
    /// Cursor User directory, or empty to use its macOS default.
    public var cursorUserPath: String
    /// Claude project transcripts, or empty to use `CLAUDE_CONFIG_DIR/projects` / `~/.claude/projects`.
    public var claudeProjectsPath: String
    /// Antigravity app data directory, or empty to use `ANTIGRAVITY_HOME` / `~/.gemini/antigravity`.
    public var antigravityPath: String
    /// Absolute file path, or empty to use `CONTEXTWEAVE_DB` / Application Support.
    public var databasePath: String
    public var watchAutomatically: Bool
    public var scanIntervalSeconds: Int
    /// GUI-only preference; the MCP helper ignores it.
    public var appearance: AppearancePreference
    /// GUI-only preference; the MCP helper ignores it.
    public var language: LanguagePreference
    /// GUI-only preference; the MCP helper ignores it.
    public var notificationsEnabled: Bool
    /// API accounts whose keys live in the Keychain. Local Claude and Codex logins are not stored here.
    public var apiAccounts: [ManagedAPIAccount]
    /// Provider chosen for each agent. The API key lives in the Keychain, not here.
    public var agentProviders: [String: AgentProviderProfile]
    /// Reusable model provider profiles. API keys live in the Keychain, not here.
    public var modelProviders: [ModelProvider]
    /// Provider profile chosen for each agent (profile id). Absent means the official login.
    public var agentProviderSelections: [String: String]
    /// Rich per-agent selection: provider profile, wire format, and model.
    public var agentModelSelections: [String: AgentModelSelection]
    /// Model providers switched on for each agent. The conversation asks which
    /// enabled provider to answer with; nothing is written to the agent's own
    /// config. An absent key enables every compatible provider by default.
    public var agentEnabledProviders: [String: [String]]
    /// Known agents the user turned off. An absent key keeps every agent on.
    public var disabledAgents: Set<String>
    /// Enabled agents hidden from the rail and filter chips. They still capture.
    public var hiddenAgents: Set<String>

    public static let defaultScanIntervalSeconds = 300
    public static let scanIntervalChoices = [15, 30, 60, 300, 900, 1800]

    public init(
        codexSessionsPath: String = "",
        dshSessionsPath: String = "",
        cursorUserPath: String = "",
        antigravityPath: String = "",
        claudeProjectsPath: String = "",
        databasePath: String = "",
        watchAutomatically: Bool = true,
        scanIntervalSeconds: Int = AppSettings.defaultScanIntervalSeconds,
        appearance: AppearancePreference = .system,
        language: LanguagePreference = .system,
        notificationsEnabled: Bool = true,
        apiAccounts: [ManagedAPIAccount] = [],
        agentProviders: [String: AgentProviderProfile] = [:],
        modelProviders: [ModelProvider] = [],
        agentProviderSelections: [String: String] = [:],
        agentModelSelections: [String: AgentModelSelection] = [:],
        agentEnabledProviders: [String: [String]] = [:],
        disabledAgents: Set<String> = [],
        hiddenAgents: Set<String> = []
    ) {
        self.codexSessionsPath = codexSessionsPath
        self.dshSessionsPath = dshSessionsPath
        self.cursorUserPath = cursorUserPath
        self.antigravityPath = antigravityPath
        self.claudeProjectsPath = claudeProjectsPath
        self.databasePath = databasePath
        self.watchAutomatically = watchAutomatically
        self.scanIntervalSeconds = scanIntervalSeconds
        self.appearance = appearance
        self.language = language
        self.notificationsEnabled = notificationsEnabled
        self.apiAccounts = apiAccounts
        self.agentProviders = agentProviders
        self.modelProviders = modelProviders
        let resolvedSelections = agentModelSelections.isEmpty
            ? Self.migratedSelections(from: agentProviderSelections, providers: modelProviders)
            : agentModelSelections
        self.agentModelSelections = resolvedSelections
        self.agentProviderSelections = resolvedSelections.mapValues(\.providerID)
        if agentEnabledProviders.isEmpty && !resolvedSelections.isEmpty {
            self.agentEnabledProviders = Self.migratedEnabledProviders(from: resolvedSelections)
        } else {
            self.agentEnabledProviders = agentEnabledProviders
        }
        self.disabledAgents = disabledAgents
        self.hiddenAgents = hiddenAgents
    }

    private enum CodingKeys: String, CodingKey {
        case claudeProjectsPath, codexSessionsPath, dshSessionsPath, cursorUserPath, antigravityPath, databasePath, watchAutomatically, scanIntervalSeconds, appearance, language, notificationsEnabled, apiAccounts, agentProviders, modelProviders, agentProviderSelections, agentModelSelections, agentEnabledProviders, disabledAgents, hiddenAgents
    }

    /// Missing or unknown keys fall back to defaults so older files stay readable.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        codexSessionsPath = try container.decodeIfPresent(String.self, forKey: .codexSessionsPath) ?? ""
        dshSessionsPath = try container.decodeIfPresent(String.self, forKey: .dshSessionsPath) ?? ""
        cursorUserPath = try container.decodeIfPresent(String.self, forKey: .cursorUserPath) ?? ""
        antigravityPath = try container.decodeIfPresent(String.self, forKey: .antigravityPath) ?? ""
        claudeProjectsPath = try container.decodeIfPresent(String.self, forKey: .claudeProjectsPath) ?? ""
        databasePath = try container.decodeIfPresent(String.self, forKey: .databasePath) ?? ""
        watchAutomatically = try container.decodeIfPresent(Bool.self, forKey: .watchAutomatically) ?? true
        let interval = try container.decodeIfPresent(Int.self, forKey: .scanIntervalSeconds) ?? Self.defaultScanIntervalSeconds
        scanIntervalSeconds = Self.scanIntervalChoices.contains(interval) ? interval : Self.defaultScanIntervalSeconds
        let appearance = try container.decodeIfPresent(String.self, forKey: .appearance)
        self.appearance = appearance.flatMap(AppearancePreference.init(rawValue:)) ?? .system
        let language = try container.decodeIfPresent(String.self, forKey: .language)
        self.language = language.flatMap(LanguagePreference.init(rawValue:)) ?? .system
        notificationsEnabled = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        apiAccounts = try container.decodeIfPresent([ManagedAPIAccount].self, forKey: .apiAccounts) ?? []
        agentProviders = try container.decodeIfPresent([String: AgentProviderProfile].self, forKey: .agentProviders) ?? [:]
        modelProviders = try container.decodeIfPresent([ModelProvider].self, forKey: .modelProviders) ?? []
        let legacySelections = try container.decodeIfPresent([String: String].self, forKey: .agentProviderSelections) ?? [:]
        let decodedSelections = try container.decodeIfPresent([String: AgentModelSelection].self, forKey: .agentModelSelections) ?? [:]
        if decodedSelections.isEmpty {
            let migrated = Self.migratedSelections(from: legacySelections, providers: modelProviders)
            agentModelSelections = migrated
            agentProviderSelections = migrated.mapValues(\.providerID)
        } else {
            agentModelSelections = decodedSelections
            agentProviderSelections = decodedSelections.mapValues(\.providerID)
        }
        if let decodedEnabled = try container.decodeIfPresent([String: [String]].self, forKey: .agentEnabledProviders) {
            agentEnabledProviders = decodedEnabled
        } else {
            agentEnabledProviders = Self.migratedEnabledProviders(from: agentModelSelections)
        }
        disabledAgents = try container.decodeIfPresent(Set<String>.self, forKey: .disabledAgents) ?? []
        hiddenAgents = try container.decodeIfPresent(Set<String>.self, forKey: .hiddenAgents) ?? []
    }

    /// Selection for one agent. Falls back to the legacy provider-id map when
    /// settings were written by an older build or edited in tests.
    public func agentSelection(for agent: String) -> AgentModelSelection? {
        if let selection = agentModelSelections[agent] { return selection }
        guard let providerID = agentProviderSelections[agent],
              let provider = modelProviders.first(where: { $0.id == providerID }),
              let endpoint = provider.compatibleEndpoint(for: agent) ?? provider.endpoints.first else {
            return nil
        }
        return AgentModelSelection(providerID: providerID, format: endpoint.format, model: provider.defaultModel)
    }

    /// Updates both the rich selection map and the legacy provider-id map.
    public mutating func setAgentSelection(_ selection: AgentModelSelection?, for agent: String) {
        if let selection {
            agentModelSelections[agent] = selection
            agentProviderSelections[agent] = selection.providerID
        } else {
            agentModelSelections.removeValue(forKey: agent)
            agentProviderSelections.removeValue(forKey: agent)
        }
    }

    public func agentSelections(usingProviderID providerID: String) -> [String: AgentModelSelection] {
        var result: [String: AgentModelSelection] = [:]
        let agents = Set(agentModelSelections.keys).union(agentProviderSelections.keys)
        for agent in agents {
            if let selection = agentSelection(for: agent), selection.providerID == providerID {
                result[agent] = selection
            }
        }
        return result
    }

    // MARK: - Enabled model providers

    /// Providers switched on for an agent. When no explicit choice was saved,
    /// every custom provider compatible with that agent is enabled.
    public func enabledProviderIDs(for agent: String) -> Set<String> {
        let compatibleIDs = Set(
            modelProviders
                .filter { $0.kind == .custom && $0.isCompatible(with: agent) }
                .map(\.id)
        )
        if let explicit = agentEnabledProviders[agent] {
            return Set(explicit).intersection(compatibleIDs)
        }
        return compatibleIDs
    }

    /// Provider profiles, in their configured order, that the agent can use
    /// without mutating the agent's config.
    public func enabledProviders(for agent: String) -> [ModelProvider] {
        let ids = enabledProviderIDs(for: agent)
        return modelProviders.filter { $0.kind == .custom && ids.contains($0.id) }
    }

    public mutating func setProviderEnabled(_ providerID: String, _ enabled: Bool, for agent: String) {
        var ids = enabledProviderIDs(for: agent)
        if enabled {
            ids.insert(providerID)
        } else {
            ids.remove(providerID)
        }
        agentEnabledProviders[agent] = ids.sorted()
    }

    private static func migratedEnabledProviders(
        from selections: [String: AgentModelSelection]
    ) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (agent, selection) in selections where !selection.providerID.isEmpty {
            result[agent] = [selection.providerID]
        }
        return result
    }

    /// Migrates the pre-model-selection settings map (`agent -> provider id`)
    /// into a rich selection using the first compatible endpoint and model.
    private static func migratedSelections(
        from legacy: [String: String],
        providers: [ModelProvider]
    ) -> [String: AgentModelSelection] {
        var result: [String: AgentModelSelection] = [:]
        for (agent, providerID) in legacy {
            guard !providerID.isEmpty,
                  let provider = providers.first(where: { $0.id == providerID }),
                  let endpoint = provider.compatibleEndpoint(for: agent) ?? provider.endpoints.first else {
                continue
            }
            result[agent] = AgentModelSelection(
                providerID: providerID,
                format: endpoint.format,
                model: provider.defaultModel
            )
        }
        return result
    }

    public func agentEnabled(_ id: String) -> Bool {
        HandoffService.supportedAgents.contains(id) && !disabledAgents.contains(id) && !hiddenAgents.contains(id)
    }

    /// Sidebar entry. For a captured agent this stays aligned with capture: hidden means not collected.
    public func agentShown(_ id: String) -> Bool {
        agentEnabled(id)
    }

    public var hasCustomPaths: Bool {
        !codexSessionsPath.isEmpty || !dshSessionsPath.isEmpty || !cursorUserPath.isEmpty || !antigravityPath.isEmpty || !claudeProjectsPath.isEmpty || !databasePath.isEmpty
    }

    /// Explicit app settings win over environment variables; environment variables win over defaults.
    public func resolvedPaths(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ResolvedPaths {
        let codexHome = environment["CODEX_HOME"]
            .flatMap { Self.standardizedPath($0, home: home) }
            .map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".codex")
        let dshHome = environment["DSH_HOME"]
            .flatMap { Self.standardizedPath($0, home: home) }
            .map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".dsh")
        let antigravityHome = environment["ANTIGRAVITY_HOME"]
            .flatMap { Self.standardizedPath($0, home: home) }
            .map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".gemini/antigravity")
        let defaultDatabase = environment["CONTEXTWEAVE_DB"]
            .flatMap { Self.standardizedPath($0, home: home) }
            .map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("Library/Application Support/ContextWeave/contextweave.sqlite")

        func resolve(_ raw: String, fallback: URL) -> URL {
            Self.standardizedPath(raw, home: home).map { URL(fileURLWithPath: $0) } ?? fallback
        }

        return ResolvedPaths(
            codexSessions: resolve(codexSessionsPath, fallback: codexHome.appendingPathComponent("sessions")),
            dshSessions: resolve(dshSessionsPath, fallback: dshHome.appendingPathComponent("sessions")),
            database: resolve(databasePath, fallback: defaultDatabase),
            cursorUser: resolve(cursorUserPath, fallback: home.appendingPathComponent("Library/Application Support/Cursor/User")),
            antigravityRoot: resolve(antigravityPath, fallback: antigravityHome),
            claudeProjects: resolve(claudeProjectsPath, fallback: ClaudePaths(environment: environment, home: home).projects)
        )
    }

    public func captureConfiguration(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> CaptureConfiguration {
        let paths = resolvedPaths(environment: environment, home: home)
        let data = environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".local/share")
        let grok = environment["GROK_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".grok")
        let additional = [
            "opencode": data.appendingPathComponent("opencode/opencode.db"),
            "mimo": data.appendingPathComponent("mimocode/mimocode.db"),
            "zcode": home.appendingPathComponent(".zcode/cli/db/db.sqlite"),
            "grokbuild": grok.appendingPathComponent("sessions")
        ].filter { agentEnabled($0.key) }
        return CaptureConfiguration(codexRoot: paths.codexSessions, dshRoot: paths.dshSessions, databaseURL: paths.database, deviceIdentityDirectory: SettingsFile.defaultURL(environment: environment, home: home).deletingLastPathComponent(), cursorUserRoot: paths.cursorUser, antigravityRoot: paths.antigravityRoot, claudeRoot: paths.claudeProjects, additionalRoots: additional)
    }

    /// Returns a standardized absolute path, or nil for blank/relative input.
    public static func standardizedPath(_ raw: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value == "~" {
            value = home.path
        } else if value.hasPrefix("~/") {
            value = home.path + String(value.dropFirst(1))
        }
        guard value.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: value).standardizedFileURL.path
    }
}

public struct ResolvedPaths: Equatable, Sendable {
    public let codexSessions: URL
    public let dshSessions: URL
    public let database: URL
    public let cursorUser: URL
    public let claudeProjects: URL
    public let antigravityRoot: URL

    public init(
        codexSessions: URL,
        dshSessions: URL,
        database: URL,
        cursorUser: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Cursor/User"),
        antigravityRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity"),
        claudeProjects: URL = ClaudePaths().projects
    ) {
        self.codexSessions = codexSessions
        self.dshSessions = dshSessions
        self.database = database
        self.cursorUser = cursorUser
        self.antigravityRoot = antigravityRoot
        self.claudeProjects = claudeProjects
    }
}

/// The JSON file read by both the app and the MCP helper.
public enum SettingsFile {
    public static func defaultURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let override = environment["CONTEXTWEAVE_SETTINGS"],
           let path = AppSettings.standardizedPath(override, home: home) {
            return URL(fileURLWithPath: path)
        }
        return home.appendingPathComponent("Library/Application Support/ContextWeave/settings.json")
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AppSettings {
        (try? read(from: defaultURL(environment: environment, home: home))) ?? AppSettings()
    }

    public static func read(from url: URL) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: url))
    }

    public static func write(_ settings: AppSettings, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".settings-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let data = try encoder.encode(settings)
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
