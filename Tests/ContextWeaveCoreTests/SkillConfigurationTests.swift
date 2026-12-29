import XCTest
@testable import ContextWeaveCore

final class SkillConfigurationTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("skill-matrix-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func resolved(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    @discardableResult
    private func writeSkill(
        _ name: String,
        in directory: URL,
        description: String = "Demo skill",
        markdown: String? = nil
    ) throws -> URL {
        let skill = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        let text = markdown ?? """
        ---
        name: \(name)
        description: \(description)
        ---

        # \(name)

        Body.
        """
        try text.write(to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        return skill
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func backupDirectories(_ root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
               !url.pathExtension.hasSuffix("md"),
               FileManager.default.fileExists(atPath: url.appendingPathComponent("SKILL.md").path) {
                result.append(url)
            }
        }
        return result
    }

    func testCatalogScansLibrariesAndAgentDirectories() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("agents-skills")
        let claude = root.appendingPathComponent("claude")
        let codex = root.appendingPathComponent("codex")
        try writeSkill("alpha", in: shared, description: "Alpha shared skill")
        try writeSkill("beta", in: shared, description: "\"Quoted description with: colon\"")
        try writeSkill("local-only", in: claude, description: "Local only")
        try writeSkill("alpha", in: claude, description: "Agent alpha description")
        try writeSkill("folded", in: codex, markdown: """
        ---
        name: folded
        description: >-
          Folded line one
          line two.

          Second paragraph
        license: MIT
        ---

        # Folded
        """)
        try writeSkill("plain", in: codex, markdown: """
        ---
        name: plain
        description: First line
          second line
        license: MIT
        ---

        # Plain
        """)
        // Shared library entries win as the stable source.
        try FileManager.default.createSymbolicLink(
            at: claude.appendingPathComponent("beta"),
            withDestinationURL: shared.appendingPathComponent("beta")
        )
        // Non-skill, hidden, file, and broken entries must be ignored.
        try FileManager.default.createDirectory(at: shared.appendingPathComponent("invalid"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: claude.appendingPathComponent(".system"),
            withIntermediateDirectories: true
        )
        try "ignored".write(to: claude.appendingPathComponent(".system/SKILL.md"), atomically: true, encoding: .utf8)
        try "not a skill".write(to: shared.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: claude.appendingPathComponent("broken"),
            withDestinationURL: root.appendingPathComponent("does-not-exist")
        )

        let catalog = AgentIntegration.skillCatalog(
            sharedDirectories: [shared],
            agentDirectories: [claude, codex]
        )
        XCTAssertEqual(catalog.map(\.name), ["alpha", "beta", "folded", "local-only", "plain"])
        let alpha = try XCTUnwrap(catalog.first { $0.name == "alpha" })
        XCTAssertEqual(alpha.summary, "Alpha shared skill")
        XCTAssertEqual(alpha.sourceURL, resolved(shared.appendingPathComponent("alpha")))
        let beta = try XCTUnwrap(catalog.first { $0.name == "beta" })
        XCTAssertEqual(beta.summary, "Quoted description with: colon")
        XCTAssertEqual(beta.sourceURL, resolved(shared.appendingPathComponent("beta")))
        let localOnly = try XCTUnwrap(catalog.first { $0.name == "local-only" })
        XCTAssertEqual(localOnly.summary, "Local only")
        XCTAssertEqual(localOnly.sourceURL, resolved(claude.appendingPathComponent("local-only")))
        let folded = try XCTUnwrap(catalog.first { $0.name == "folded" })
        XCTAssertEqual(folded.summary, "Folded line one line two. Second paragraph")
        let plain = try XCTUnwrap(catalog.first { $0.name == "plain" })
        XCTAssertEqual(plain.summary, "First line second line")

        XCTAssertEqual(AgentIntegration.skillEntries(in: claude).map(\.name), ["alpha", "beta", "local-only"])
        XCTAssertTrue(AgentIntegration.hasSkill(named: "alpha", in: claude))
        XCTAssertTrue(AgentIntegration.hasSkill(named: "beta", in: claude))
        XCTAssertFalse(AgentIntegration.hasSkill(named: "broken", in: claude))
        XCTAssertFalse(AgentIntegration.hasSkill(named: "../alpha", in: claude))
    }

    func testEnablingCreatesSymlinkAndDisablingRemovesOnlyLink() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("agents-skills")
        let codex = root.appendingPathComponent("codex")
        let backups = root.appendingPathComponent("backups")
        let source = try writeSkill("alpha", in: shared)

        let messages = try AgentIntegration.setSkill(
            source,
            named: "alpha",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(messages.contains { $0.hasPrefix("Linked:") })
        let target = codex.appendingPathComponent("alpha")
        XCTAssertTrue(isSymbolicLink(target))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: target.path),
            resolved(source).path
        )
        XCTAssertTrue(AgentIntegration.hasSkill(named: "alpha", in: codex))
        XCTAssertEqual(AgentIntegration.skillEntries(in: codex).map(\.name), ["alpha"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("SKILL.md").path))

        let duplicate = try AgentIntegration.setSkill(
            source,
            named: "alpha",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertEqual(duplicate, ["Already configured: \(target.path)"])

        let removed = try AgentIntegration.setSkill(
            nil,
            named: "alpha",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertTrue(removed.contains { $0.hasPrefix("Removed link:") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertFalse(isSymbolicLink(target))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("SKILL.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path), "Removing a symlink should not create a backup")

        let again = try AgentIntegration.setSkill(
            nil,
            named: "alpha",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertEqual(again, ["Not configured: \(target.path)"])

        // A stale source URL falls back to the shared library when enabling again.
        let reenabled = try AgentIntegration.setSkill(
            root.appendingPathComponent("missing"),
            named: "alpha",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(reenabled.contains { $0.hasPrefix("Linked:") })
        XCTAssertTrue(AgentIntegration.hasSkill(named: "alpha", in: codex))
    }

    func testAgentLocalSourceIsImportedBeforeLinking() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = root.appendingPathComponent("codex")
        let claude = root.appendingPathComponent("claude")
        let shared = root.appendingPathComponent("agents-skills")
        let backups = root.appendingPathComponent("backups")
        let source = try writeSkill("local-skill", in: codex, description: "Lives in Codex")

        let catalog = AgentIntegration.skillCatalog(sharedDirectories: [shared], agentDirectories: [codex, claude])
        let entry = try XCTUnwrap(catalog.first { $0.name == "local-skill" })
        XCTAssertEqual(entry.sourceURL, resolved(source))

        let added = try AgentIntegration.setSkill(
            entry.sourceURL,
            named: "local-skill",
            agent: "claude",
            skillsURL: claude,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(added.contains { $0.hasPrefix("Imported:") })
        XCTAssertTrue(added.contains { $0.hasPrefix("Linked:") })
        let sharedCopy = shared.appendingPathComponent("local-skill")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedCopy.appendingPathComponent("SKILL.md").path))
        let claudeTarget = claude.appendingPathComponent("local-skill")
        XCTAssertTrue(isSymbolicLink(claudeTarget))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: claudeTarget.path),
            resolved(sharedCopy).path
        )

        // Removing the original real directory must not break the new agent's link.
        let removed = try AgentIntegration.setSkill(
            nil,
            named: "local-skill",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertTrue(removed.contains { $0.hasPrefix("Backup:") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(AgentIntegration.hasSkill(named: "local-skill", in: claude))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedCopy.appendingPathComponent("SKILL.md").path))
        XCTAssertEqual(try backupDirectories(backups).count, 1)
        XCTAssertTrue(AgentIntegration.skillEntries(in: codex).isEmpty)

        // Removing the link keeps the shared copy for a later re-enable.
        _ = try AgentIntegration.setSkill(
            nil,
            named: "local-skill",
            agent: "claude",
            skillsURL: claude,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertFalse(AgentIntegration.hasSkill(named: "local-skill", in: claude))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedCopy.appendingPathComponent("SKILL.md").path))

        let reenabled = try AgentIntegration.setSkill(
            nil,
            named: "local-skill",
            agent: "claude",
            skillsURL: claude,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(reenabled.contains { $0.hasPrefix("Linked:") })
        XCTAssertTrue(AgentIntegration.hasSkill(named: "local-skill", in: claude))
    }

    func testEnablingFromExternallyLinkedAgentSkillImportsIntoSharedLibrary() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let external = root.appendingPathComponent("other-tool-library")
        let shared = root.appendingPathComponent("agents-skills")
        let codex = root.appendingPathComponent("codex")
        let claude = root.appendingPathComponent("claude")
        let backups = root.appendingPathComponent("backups")
        let externalSkill = try writeSkill("migrated", in: external, description: "Lives in another tool's library")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: codex.appendingPathComponent("migrated"),
            withDestinationURL: externalSkill
        )

        let catalog = AgentIntegration.skillCatalog(sharedDirectories: [shared], agentDirectories: [codex, claude])
        let entry = try XCTUnwrap(catalog.first { $0.name == "migrated" })
        XCTAssertEqual(entry.sourceURL, resolved(externalSkill))

        let added = try AgentIntegration.setSkill(
            entry.sourceURL,
            named: "migrated",
            agent: "claude",
            skillsURL: claude,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(added.contains { $0.hasPrefix("Imported:") })
        XCTAssertTrue(added.contains { $0.hasPrefix("Linked:") })
        let sharedCopy = shared.appendingPathComponent("migrated")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedCopy.appendingPathComponent("SKILL.md").path))
        let claudeTarget = claude.appendingPathComponent("migrated")
        XCTAssertTrue(isSymbolicLink(claudeTarget))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: claudeTarget.path),
            resolved(sharedCopy).path
        )
        XCTAssertNotEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: claudeTarget.path),
            resolved(externalSkill).path
        )

        // The pre-existing agent link belongs to the other tool; ContextWeave only unlinks its own target.
        _ = try AgentIntegration.setSkill(
            nil,
            named: "migrated",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertFalse(isSymbolicLink(codex.appendingPathComponent("migrated")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalSkill.appendingPathComponent("SKILL.md").path))
        XCTAssertTrue(AgentIntegration.hasSkill(named: "migrated", in: claude))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedCopy.appendingPathComponent("SKILL.md").path))
    }

    func testDisablingRealDirectoryImportsBeforeBackupAndAllowsReenable() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = root.appendingPathComponent("codex")
        let cursor = root.appendingPathComponent("cursor")
        let shared = root.appendingPathComponent("agents-skills")
        let backups = root.appendingPathComponent("backups")
        let source = try writeSkill("orphan", in: codex, description: "Only copy")

        let removed = try AgentIntegration.setSkill(
            nil,
            named: "orphan",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertTrue(removed.contains { $0.hasPrefix("Imported:") })
        XCTAssertTrue(removed.contains { $0.hasPrefix("Backup:") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let sharedCopy = shared.appendingPathComponent("orphan")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedCopy.appendingPathComponent("SKILL.md").path))
        XCTAssertEqual(try backupDirectories(backups).count, 1)

        let reenabled = try AgentIntegration.setSkill(
            nil,
            named: "orphan",
            agent: "cursor",
            skillsURL: cursor,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(reenabled.contains { $0.hasPrefix("Linked:") })
        XCTAssertTrue(AgentIntegration.hasSkill(named: "orphan", in: cursor))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: cursor.appendingPathComponent("orphan").path),
            resolved(sharedCopy).path
        )
    }

    func testAntigravityUsesRealDirectoryCopyAndBacksItUp() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("agents-skills")
        let antigravity = root.appendingPathComponent("antigravity")
        let backups = root.appendingPathComponent("backups")
        let source = try writeSkill("copy-skill", in: shared, description: "Source")

        let added = try AgentIntegration.setSkill(
            source,
            named: "copy-skill",
            agent: "antigravity",
            skillsURL: antigravity,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(added.contains { $0.hasPrefix("Copied:") })
        let target = antigravity.appendingPathComponent("copy-skill")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("SKILL.md").path))
        XCTAssertFalse(isSymbolicLink(target))
        XCTAssertTrue(AgentIntegration.hasSkill(named: "copy-skill", in: antigravity))

        // The copy is independent from the shared library.
        let marker = "\nOnly in the copied directory.\n"
        let targetMarkdown = target.appendingPathComponent("SKILL.md")
        let original = try String(contentsOf: targetMarkdown, encoding: .utf8)
        try (original + marker).write(to: targetMarkdown, atomically: true, encoding: .utf8)
        let sourceText = try String(contentsOf: source.appendingPathComponent("SKILL.md"), encoding: .utf8)
        XCTAssertFalse(sourceText.contains("Only in the copied directory."))

        let removed = try AgentIntegration.setSkill(
            nil,
            named: "copy-skill",
            agent: "antigravity",
            skillsURL: antigravity,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertTrue(removed.contains { $0.hasPrefix("Backup:") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("SKILL.md").path))
        let backupsFound = try backupDirectories(backups)
        XCTAssertEqual(backupsFound.count, 1)
        let backedUpMarkdown = try String(
            contentsOf: try XCTUnwrap(backupsFound.first).appendingPathComponent("SKILL.md"),
            encoding: .utf8
        )
        XCTAssertTrue(backedUpMarkdown.contains("Only in the copied directory."))
    }

    func testInvalidNamesConflictsAndBrokenLinks() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("agents-skills")
        let codex = root.appendingPathComponent("codex")
        let backups = root.appendingPathComponent("backups")
        let source = try writeSkill("good", in: shared)
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)

        for name in ["", ".", "..", ".hidden", "a/b", "a\\b"] {
            XCTAssertThrowsError(
                try AgentIntegration.setSkill(
                    source,
                    named: name,
                    agent: "codex",
                    skillsURL: codex,
                    sharedLibrary: shared,
                    backupRoot: backups,
                    enabled: true
                ),
                "Expected invalid name: \(name)"
            )
        }

        let blockedFile = codex.appendingPathComponent("blocked")
        try "user file".write(to: blockedFile, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AgentIntegration.setSkill(
            source,
            named: "blocked",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        ))
        XCTAssertEqual(try String(contentsOf: blockedFile, encoding: .utf8), "user file")
        XCTAssertThrowsError(try AgentIntegration.setSkill(
            nil,
            named: "blocked",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        ))
        XCTAssertEqual(try String(contentsOf: blockedFile, encoding: .utf8), "user file")

        let blockedDirectory = codex.appendingPathComponent("not-a-skill")
        try FileManager.default.createDirectory(at: blockedDirectory, withIntermediateDirectories: true)
        try "keep".write(to: blockedDirectory.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AgentIntegration.setSkill(
            source,
            named: "not-a-skill",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: blockedDirectory.appendingPathComponent("note.txt").path))

        XCTAssertTrue(AgentIntegration.skillCatalog(sharedDirectories: [], agentDirectories: []).isEmpty)
        let missingTarget = codex.appendingPathComponent("missing")
        XCTAssertThrowsError(try AgentIntegration.setSkill(
            nil,
            named: "missing",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: nil,
            backupRoot: backups,
            enabled: true
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))

        // A dangling link is not a valid skill and is repaired when the skill is enabled again.
        let repairSource = try writeSkill("repair", in: shared)
        let repairTarget = codex.appendingPathComponent("repair")
        try FileManager.default.createSymbolicLink(at: repairTarget, withDestinationURL: root.appendingPathComponent("gone"))
        XCTAssertFalse(AgentIntegration.hasSkill(named: "repair", in: codex))
        XCTAssertTrue(AgentIntegration.skillEntries(in: codex).isEmpty)
        let repaired = try AgentIntegration.setSkill(
            repairSource,
            named: "repair",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(repaired.contains { $0.hasPrefix("Linked:") })
        XCTAssertTrue(AgentIntegration.hasSkill(named: "repair", in: codex))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: repairTarget.path),
            resolved(repairSource).path
        )
    }
}
