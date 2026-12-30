import Foundation

/// One preserved copy of a skill entry that was replaced or removed.
///
/// Backups live under `<root>/<agent>/<skillName>-<timestamp>-<unique>/` and carry a
/// sidecar metadata file (`<dirname>.meta.json`) next to the backup directory. Legacy
/// backups created before this store existed (`<skillName>-<UUID>/`, no metadata) are
/// still listed and restorable.
public struct SkillBackupEntry: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        /// A real directory whose contents sit at the top level of the backup directory.
        case directory
        /// A single file preserved inside the backup directory.
        case file
        /// A symbolic link; only its destination is recorded in the metadata.
        case symlink
    }

    public let agent: String
    public let skillName: String
    public let createdAt: Date
    /// Absolute path the entry was taken from, when recorded.
    public let originalPath: String?
    public let kind: Kind
    /// Destination of the preserved symbolic link, for `kind == .symlink`.
    public let symlinkDestination: String?
    /// Backup directory on disk.
    public let url: URL

    public var id: String { url.path }

    /// A sidecar can describe a backup, but cannot choose a write destination.
    public func restoreTarget(in skillsDirectory: URL) -> URL? {
        guard !skillName.isEmpty, !skillName.hasPrefix("."), !skillName.contains("/"),
              !skillName.contains("\\"), !skillName.contains("\0"),
              SkillBackupStore.parseBackupDirectoryName(url.lastPathComponent)?.skillName == skillName else { return nil }
        return skillsDirectory.appendingPathComponent(skillName, isDirectory: kind != .file)
    }
}

/// Lists, creates, restores, and prunes skill backups below one backup root.
///
/// Retention keeps at most `retentionLimit` backups per agent (default 10); older
/// backups are deleted automatically whenever a new backup is created.
public struct SkillBackupStore: Sendable {
    public static let defaultRetentionLimit = 10

    /// Sidecar metadata file name, written next to (never inside) a backup directory
    /// so a skill's own payload — including hidden files — is preserved untouched.
    static let metadataSuffix = ".meta.json"

    public let root: URL
    public var retentionLimit: Int

    public init(root: URL, retentionLimit: Int = SkillBackupStore.defaultRetentionLimit) {
        self.root = root
        self.retentionLimit = max(1, retentionLimit)
    }

    // MARK: - Naming

    /// Builds a stable, human-readable backup directory name:
    /// `<skillName>-<yyyyMMddHHmmss (UTC)>-<8 hex>`.
    public static func backupDirectoryName(
        skillName: String,
        createdAt: Date = Date(),
        unique: String = String(UUID().uuidString.prefix(8)).uppercased()
    ) -> String {
        "\(skillName)-\(timestampFormatter.string(from: createdAt))-\(unique.uppercased())"
    }

    /// Parses a backup directory name into the skill name and, for the current naming
    /// scheme, the creation timestamp. Recognizes the legacy `<skillName>-<UUID>` scheme
    /// as well (timestamp `nil`, filled in from the directory's creation date at listing).
    /// Returns `nil` when the name matches neither scheme.
    public static func parseBackupDirectoryName(_ name: String) -> (skillName: String, createdAt: Date?)? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        // Current scheme: <skillName>-<yyyyMMddHHmmss>-<8 hex>.
        if parts.count >= 3,
           parts[parts.count - 1].count == 8,
           parts[parts.count - 1].allSatisfy(\.isHexDigit),
           parts[parts.count - 2].count == 14,
           parts[parts.count - 2].allSatisfy(\.isNumber),
           let date = timestampFormatter.date(from: parts[parts.count - 2]) {
            let skillName = parts.dropLast(2).joined(separator: "-")
            guard !skillName.isEmpty else { return nil }
            return (skillName, date)
        }
        // Legacy scheme: <skillName>-<UUID>.
        if parts.count >= 6 {
            let uuid = parts.suffix(5).joined(separator: "-")
            if UUID(uuidString: uuid) != nil {
                let skillName = parts.dropLast(5).joined(separator: "-")
                guard !skillName.isEmpty else { return nil }
                return (skillName, nil)
            }
        }
        return nil
    }

    // MARK: - Listing

    /// All known backups, newest first. Optional filters match the agent and skill name.
    public func listBackups(agent: String? = nil, skillName: String? = nil) -> [SkillBackupEntry] {
        let fm = FileManager.default
        guard let agentDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var entries: [SkillBackupEntry] = []
        for agentDir in agentDirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let agentName = agentDir.lastPathComponent
            if let agent, agentName != agent { continue }
            guard !Self.isSymbolicLink(agentDir), (try? agentDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let backups = try? fm.contentsOfDirectory(
                    at: agentDir,
                    includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
                    options: [.skipsHiddenFiles]
                  ) else { continue }
            for backupDir in backups {
                let dirName = backupDir.lastPathComponent
                guard dirName.hasSuffix(Self.metadataSuffix) == false else { continue }
                guard !Self.isSymbolicLink(backupDir) else { continue }
                let metadata = readMetadata(for: backupDir)
                // Early builds moved regular files directly to the backup path.
                guard metadata?.kind == "file" ||
                      (try? backupDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                guard let parsed = Self.parseBackupDirectoryName(dirName),
                      metadata == nil || metadata?.skillName == parsed.skillName else { continue }
                let name = parsed.skillName
                if let skillName, name != skillName { continue }
                let created = metadata?.createdAt
                    ?? parsed.createdAt
                    ?? (try? backupDir.resourceValues(forKeys: [.creationDateKey]).creationDate)
                    ?? Date(timeIntervalSince1970: 0)
                entries.append(SkillBackupEntry(
                    agent: agentName,
                    skillName: name,
                    createdAt: created,
                    originalPath: metadata?.originalPath,
                    kind: metadata.map { Self.kind(from: $0.kind) } ?? .directory,
                    symlinkDestination: metadata?.symlinkDestination,
                    url: Self.canonical(backupDir)
                ))
            }
        }
        return entries.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.url.lastPathComponent > $1.url.lastPathComponent
        }
    }

    // MARK: - Creating

    /// Preserves `source` inside the store and removes it from its current location,
    /// exactly like the historical "move aside on remove" behavior.
    ///
    /// Real directories are moved into the backup directory; a single file is kept
    /// inside it; a symbolic link is recorded by its destination. Missing sources throw.
    @discardableResult
    public func backupItem(
        at source: URL,
        skillName: String,
        agent: String,
        createdAt: Date = Date()
    ) throws -> SkillBackupEntry {
        let entry = try snapshot(source, skillName: skillName, agent: agent, createdAt: createdAt)
        try FileManager.default.removeItem(at: source)
        pruneAfterSuccess(keeping: entry)
        return entry
    }

    // Never remove the live entry before the payload and its metadata are durable.
    private func snapshot(_ source: URL, skillName: String, agent: String, createdAt: Date) throws -> SkillBackupEntry {
        let fm = FileManager.default
        guard [agent, skillName].allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0") }) else {
            throw CaptureError.invalid("Invalid backup name")
        }
        guard entryExists(source) else {
            throw CaptureError.invalid("Nothing to back up at \(source.path)")
        }
        let agentDir = root.appendingPathComponent(agent, isDirectory: true)
        guard !Self.isSymbolicLink(agentDir) else { throw CaptureError.invalid("Invalid backup directory") }
        try fm.createDirectory(at: agentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var backupURL = agentDir.appendingPathComponent(
            Self.backupDirectoryName(skillName: skillName, createdAt: createdAt),
            isDirectory: true
        )
        var attempts = 0
        while entryExists(backupURL) || metadataExists(for: backupURL) {
            attempts += 1
            backupURL = agentDir.appendingPathComponent(
                Self.backupDirectoryName(
                    skillName: skillName,
                    createdAt: createdAt,
                    unique: String(format: "%08X", UInt32.random(in: .min ... .max) ^ UInt32(attempts))
                ),
                isDirectory: true
            )
        }

        try fm.createDirectory(at: backupURL, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var complete = false
        defer { if !complete { try? fm.removeItem(at: backupURL) } }
        let kind: SkillBackupEntry.Kind
        var symlinkDestination: String?
        if Self.isSymbolicLink(source) {
            kind = .symlink
            symlinkDestination = try fm.destinationOfSymbolicLink(atPath: source.path)
        } else if try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            kind = .directory
            for child in try payloadItems(of: source) {
                try fm.copyItem(at: child, to: backupURL.appendingPathComponent(child.lastPathComponent))
            }
        } else {
            kind = .file
            try fm.copyItem(at: source, to: backupURL.appendingPathComponent(source.lastPathComponent))
        }

        let metadata = BackupMetadata(
            version: 1,
            skillName: skillName,
            agent: agent,
            originalPath: source.standardizedFileURL.path,
            createdAt: createdAt,
            kind: kind.rawValue,
            symlinkDestination: symlinkDestination
        )
        try writeMetadata(metadata, for: backupURL)

        complete = true

        return SkillBackupEntry(
            agent: agent,
            skillName: skillName,
            createdAt: createdAt,
            originalPath: metadata.originalPath,
            kind: kind,
            symlinkDestination: symlinkDestination,
            url: Self.canonical(backupURL)
        )
    }

    // MARK: - Restoring

    /// Restores one backup to `target`.
    ///
    /// Stage on the destination volume, snapshot the current skill, then swap
    /// atomically. Retention runs only after successful installation.
    @discardableResult
    public func restore(_ entry: SkillBackupEntry, to target: URL) throws -> SkillBackupEntry? {
        let fm = FileManager.default
        guard entryExists(entry.url), !Self.isSymbolicLink(entry.url),
              Self.canonical(entry.url).path.hasPrefix(Self.canonical(root).path + "/") else {
            throw CaptureError.invalid("Missing or invalid skill backup")
        }
        let parent = target.deletingLastPathComponent()
        let targetPath = Self.canonical(parent).appendingPathComponent(target.lastPathComponent).path
        let rootPath = Self.canonical(root).path
        guard targetPath != rootPath, !targetPath.hasPrefix(rootPath + "/"), !rootPath.hasPrefix(targetPath + "/") else {
            throw CaptureError.invalid("Cannot restore inside the backup store")
        }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let scratch = parent.appendingPathComponent(".cw-restore-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let staged = scratch.appendingPathComponent("payload")
        switch entry.kind {
        case .symlink:
            guard let destination = entry.symlinkDestination else {
                throw CaptureError.invalid("Backup records no link destination")
            }
            try fm.createSymbolicLink(atPath: staged.path, withDestinationPath: destination)
        case .directory:
            try fm.copyItem(at: entry.url, to: staged)
        case .file:
            var source = entry.url
            if try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                let items = try payloadItems(of: source)
                guard items.count == 1, let item = items.first else { throw CaptureError.invalid("Invalid file backup") }
                source = item
            }
            try fm.copyItem(at: source, to: staged)
        }
        let displaced = entryExists(target)
            ? try snapshot(target, skillName: entry.skillName, agent: entry.agent, createdAt: Date()) : nil
        let flags = displaced == nil ? RENAME_EXCL : RENAME_SWAP
        guard renamex_np(staged.path, target.path, UInt32(flags)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if let displaced { pruneAfterSuccess(keeping: displaced) }
        return displaced
    }

    private func pruneAfterSuccess(keeping newest: SkillBackupEntry) {
        let others = listBackups(agent: newest.agent).filter { $0.id != newest.id }
        for old in others.dropFirst(max(0, retentionLimit - 1)) { try? deleteBackup(old) }
    }

    // MARK: - Deleting & pruning

    public func deleteBackup(_ entry: SkillBackupEntry) throws {
        let fm = FileManager.default
        let path = Self.canonical(entry.url).path
        let rootPath = Self.canonical(root).path
        guard path.hasPrefix(rootPath + "/") else {
            throw CaptureError.invalid("Refusing to delete a backup outside the backup root: \(path)")
        }
        try fm.removeItem(at: entry.url)
        try? fm.removeItem(at: Self.metadataURL(for: entry.url))
    }

    /// Deletes the oldest backups of one agent beyond `retentionLimit`.
    /// - Returns: the deleted entries, oldest first.
    @discardableResult
    public func pruneBackups(agent: String) throws -> [SkillBackupEntry] {
        let excess = Array(listBackups(agent: agent).dropFirst(retentionLimit).reversed())
        for entry in excess {
            try deleteBackup(entry)
        }
        return excess
    }

    /// Applies retention to every agent.
    @discardableResult
    public func pruneBackups() throws -> [SkillBackupEntry] {
        var deleted: [SkillBackupEntry] = []
        for agent in Set(listBackups().map(\.agent)) {
            deleted.append(contentsOf: try pruneBackups(agent: agent))
        }
        return deleted
    }

    // MARK: - Metadata

    struct BackupMetadata: Codable, Equatable {
        var version: Int
        var skillName: String
        var agent: String
        var originalPath: String?
        var createdAt: Date
        var kind: String
        var symlinkDestination: String?
    }

    static func metadataURL(for backupURL: URL) -> URL {
        backupURL.deletingLastPathComponent()
            .appendingPathComponent(backupURL.lastPathComponent + metadataSuffix)
    }

    private func metadataExists(for backupURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: Self.metadataURL(for: backupURL).path)
    }

    private func readMetadata(for backupURL: URL) -> BackupMetadata? {
        let url = Self.metadataURL(for: backupURL)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.metadataDecoder.decode(BackupMetadata.self, from: data)
    }

    private func writeMetadata(_ metadata: BackupMetadata, for backupURL: URL) throws {
        let data = try Self.metadataEncoder.encode(metadata)
        try data.write(to: Self.metadataURL(for: backupURL), options: .atomic)
    }

    private func payloadItems(of backupURL: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: backupURL,
            includingPropertiesForKeys: nil,
            options: []
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func kind(from raw: String) -> SkillBackupEntry.Kind {
        SkillBackupEntry.Kind(rawValue: raw) ?? .directory
    }

    /// Stable path form so `/var/...` and `/private/var/...` compare equal.
    static func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private static let metadataEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let metadataDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter
    }()
}

// MARK: - Filesystem helpers

private extension SkillBackupStore {
    static func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    func entryExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || Self.isSymbolicLink(url)
    }
}
