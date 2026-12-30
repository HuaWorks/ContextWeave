import Foundation

/// One valid skill folder discovered in a user-level skills directory.
public struct AgentSkillEntry: Equatable, Sendable, Identifiable {
    public let name: String
    /// Description parsed from the SKILL.md front matter, when present.
    public let summary: String
    /// Resolved directory that contains SKILL.md, used as the source when enabling.
    public let sourceURL: URL
    public var id: String { name }

    public init(name: String, summary: String, sourceURL: URL) {
        self.name = name
        self.summary = summary
        self.sourceURL = sourceURL
    }
}

extension AgentIntegration {
    /// Scans one skills directory one level deep. Only folders with a readable SKILL.md are returned.
    public static func skillEntries(in directory: URL) -> [AgentSkillEntry] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap(skillEntry(at:))
    }

    /// Merges shared skill libraries and agent directories, preferring shared copies as stable sources.
    public static func skillCatalog(sharedDirectories: [URL], agentDirectories: [URL]) -> [AgentSkillEntry] {
        var byName: [String: AgentSkillEntry] = [:]
        for directory in sharedDirectories + agentDirectories {
            for entry in skillEntries(in: directory) {
                if let existing = byName[entry.name] {
                    if existing.summary.isEmpty, !entry.summary.isEmpty {
                        byName[entry.name] = AgentSkillEntry(
                            name: existing.name,
                            summary: entry.summary,
                            sourceURL: existing.sourceURL
                        )
                    }
                } else {
                    byName[entry.name] = entry
                }
            }
        }
        return byName.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// True when a valid skill folder exists in the given agent skills directory.
    public static func hasSkill(named name: String, in skillsURL: URL) -> Bool {
        isValidSkillName(name) && isSkillDirectory(skillsURL.appendingPathComponent(name, isDirectory: true))
    }

    /// Adds or removes one skill entry for one agent.
    ///
    /// The cross-tool shared library (normally `~/.agents/skills`) is the canonical source.
    /// A skill that only exists in an agent directory is copied there before it is linked,
    /// so ContextWeave never depends on another app's library.
    ///
    /// - Enabling creates a symlink to the shared copy when possible. Antigravity receives
    ///   a real directory copy because older builds do not read linked skills.
    ///   Anything the enable step replaces (for example a dangling symlink) is first
    ///   preserved in `backupRoot`, so no user content is ever lost.
    /// - Disabling removes only the agent's entry. A real directory is moved to `backupRoot`;
    ///   a symlink is unlinked without touching its target (its content lives elsewhere).
    ///
    /// Every backup message is prefixed with `"Backup: "` followed by the backup path.
    public static func setSkill(
        _ source: URL?,
        named name: String,
        agent: String,
        skillsURL: URL,
        sharedLibrary: URL? = nil,
        backupRoot: URL,
        retentionLimit: Int = SkillBackupStore.defaultRetentionLimit,
        enabled: Bool
    ) throws -> [String] {
        guard isValidSkillName(name) else {
            throw CaptureError.invalid("Invalid skill name: \(name)")
        }
        let backupStore = SkillBackupStore(root: backupRoot, retentionLimit: retentionLimit)
        let target = skillsURL.appendingPathComponent(name, isDirectory: true)
        if enabled {
            var messages: [String] = []
            if isSkillDirectory(target) { return ["Already configured: \(target.path)"] }
            if entryExists(at: target), !isSymbolicLink(at: target) {
                throw CaptureError.invalid("An entry named \(name) already exists at \(target.path) but is not a valid skill; rename or remove it manually")
            }

            let candidates = [source, sharedLibrary?.appendingPathComponent(name, isDirectory: true)]
            guard var useSource = candidates.compactMap({ $0 }).first(where: { isSkillDirectory($0) }) else {
                throw CaptureError.invalid("Skill \(name) has no valid source; copy it into the shared library or an agent directory first")
            }
            useSource = useSource.resolvingSymlinksInPath().standardizedFileURL

            if let sharedLibrary {
                let sharedRoot = sharedLibrary.resolvingSymlinksInPath().standardizedFileURL
                let librarySkill = sharedRoot.appendingPathComponent(name, isDirectory: true)
                let isAlreadyShared = useSource.path == librarySkill.path || useSource.path.hasPrefix(sharedRoot.path + "/")
                if !isAlreadyShared {
                    if entryExists(at: librarySkill) {
                        if !isSkillDirectory(librarySkill) {
                            throw CaptureError.invalid("The shared skill library already contains a non-skill entry named \(name): \(librarySkill.path)")
                        }
                    } else {
                        try copyDirectory(useSource, to: librarySkill)
                        messages.append("Imported: \(librarySkill.path)")
                    }
                    useSource = librarySkill.resolvingSymlinksInPath().standardizedFileURL
                }
            }

            try FileManager.default.createDirectory(at: skillsURL, withIntermediateDirectories: true)
            if isSymbolicLink(at: target) {
                // A dangling or non-skill link is safe to replace, but preserve it first.
                let replaced = try backupStore.backupItem(at: target, skillName: name, agent: agent)
                messages.append("Backup: \(replaced.url.path)")
            }
            if agent == "antigravity" {
                try copyDirectory(useSource, to: target)
                messages.append("Copied: \(target.path)")
            } else {
                do {
                    try FileManager.default.createSymbolicLink(at: target, withDestinationURL: useSource)
                    messages.append("Linked: \(target.path)")
                } catch {
                    guard !entryExists(at: target) else { throw error }
                    try copyDirectory(useSource, to: target)
                    messages.append("Copied: \(target.path)")
                }
            }
            return messages
        }

        guard entryExists(at: target) else { return ["Not configured: \(target.path)"] }
        if isSymbolicLink(at: target) {
            try FileManager.default.removeItem(at: target)
            return ["Removed link: \(target.path)"]
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CaptureError.invalid("\(target.path) is not a skill directory; it was not removed")
        }

        var messages: [String] = []
        let resolvedTarget = target.resolvingSymlinksInPath().standardizedFileURL
        if let sharedLibrary {
            let sharedRoot = sharedLibrary.resolvingSymlinksInPath().standardizedFileURL
            let librarySkill = sharedRoot.appendingPathComponent(name, isDirectory: true)
            if !isSkillDirectory(librarySkill) {
                if entryExists(at: librarySkill) {
                    throw CaptureError.invalid("The shared skill library already contains a non-skill entry named \(name): \(librarySkill.path)")
                }
                try copyDirectory(resolvedTarget, to: librarySkill)
                messages.append("Imported: \(librarySkill.path)")
            }
        }
        let backup = try backupStore.backupItem(at: target, skillName: name, agent: agent)
        messages.append("Backup: \(backup.url.path)")
        return messages
    }
}

// MARK: - Helpers

private extension AgentIntegration {
    static func isValidSkillName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix(".") else { return false }
        return !name.contains("/") && !name.contains("\\")
    }

    static func skillEntry(at url: URL) -> AgentSkillEntry? {
        let name = url.lastPathComponent
        guard isValidSkillName(name) else { return nil }
        let markdown = url.appendingPathComponent("SKILL.md")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: markdown.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let text = try? String(contentsOf: markdown, encoding: .utf8) else { return nil }
        return AgentSkillEntry(
            name: name,
            summary: skillSummary(from: text),
            sourceURL: url.resolvingSymlinksInPath().standardizedFileURL
        )
    }

    static func isSkillDirectory(_ url: URL) -> Bool {
        let markdown = url.appendingPathComponent("SKILL.md")
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: markdown.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    static func isSymbolicLink(at url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    static func entryExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || isSymbolicLink(at: url)
    }

    static func copyDirectory(_ source: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !entryExists(at: destination) else {
            throw CaptureError.invalid("Destination already exists: \(destination.path)")
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    /// Reads the `description` field from SKILL.md front matter without pulling in a YAML dependency.
    static func skillSummary(from markdown: String) -> String {
        let lines = markdown.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return "" }
        let inner = Array(lines.dropFirst())
        guard let end = inner.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return "" }
        let frontMatter = Array(inner[..<end])
        guard let start = frontMatter.firstIndex(where: { $0.hasPrefix("description:") }) else { return "" }
        let header = String(frontMatter[start].dropFirst("description:".count)).trimmingCharacters(in: .whitespaces)
        let isBlock = header.hasPrefix(">") || header.hasPrefix("|")

        var raw: [String] = []
        if !isBlock, !header.isEmpty { raw.append(skillUnquote(header)) }
        var index = start + 1
        while index < frontMatter.count {
            let line = frontMatter[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                raw.append("")
            } else if line.first == " " || line.first == "\t" {
                raw.append(line.trimmingCharacters(in: .whitespaces))
            } else {
                break
            }
            index += 1
        }

        let collapsed = raw
            .flatMap { $0.components(separatedBy: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > 320 else { return collapsed }
        return String(collapsed.prefix(319)) + "…"
    }

    static func skillUnquote(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, let first = trimmed.first, let last = trimmed.last,
              first == last, (first == "\"" || first == "'") else { return trimmed }
        let inner = String(trimmed.dropFirst().dropLast())
        if first == "\"" {
            return inner
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return inner.replacingOccurrences(of: "''", with: "'")
    }
}
