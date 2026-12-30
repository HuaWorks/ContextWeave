import XCTest
@testable import ContextWeaveCore

final class SkillBackupTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("skill-backup-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @discardableResult
    private func writeSkill(
        _ name: String,
        in directory: URL,
        marker: String = "Original body."
    ) throws -> URL {
        let skill = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        let text = """
        ---
        name: \(name)
        description: Demo skill
        ---

        # \(name)

        \(marker)
        """
        try text.write(to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        return skill
    }

    private func skillBody(_ skill: URL) throws -> String {
        try String(contentsOf: skill.appendingPathComponent("SKILL.md"), encoding: .utf8)
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    func testRestoreOldestAtCapacityPreservesLiveCopy() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"), retentionLimit: 2)
        let skill = try writeSkill("alpha", in: root, marker: "oldest")
        let first = try store.backupItem(at: skill, skillName: "alpha", agent: "codex", createdAt: Date(timeIntervalSince1970: 10))
        try writeSkill("alpha", in: root, marker: "middle")
        _ = try store.backupItem(at: skill, skillName: "alpha", agent: "codex")
        try writeSkill("alpha", in: root, marker: "current")
        let displaced = try XCTUnwrap(store.restore(first, to: skill))
        XCTAssertTrue(try skillBody(skill).contains("oldest"))
        XCTAssertTrue(try skillBody(displaced.url).contains("current"))
        XCTAssertEqual(store.listBackups().count, 2)
    }

    func testRestoreTargetIgnoresSidecarPathAndPruningIgnoresUnrecognizedFolders() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"), retentionLimit: 1)
        let unrelated = store.root.appendingPathComponent("codex/unrelated")
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        let skill = try writeSkill("demo", in: root)
        let entry = try store.backupItem(at: skill, skillName: "demo", agent: "codex")
        let configured = root.appendingPathComponent("configured")
        XCTAssertEqual(entry.restoreTarget(in: configured)?.path, configured.appendingPathComponent("demo").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertEqual(store.listBackups().count, 1)
    }

    func testSingleFileBackupCanBeListedAndRestored() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"))
        let file = root.appendingPathComponent("demo.md")
        try "body".write(to: file, atomically: true, encoding: .utf8)
        _ = try store.backupItem(at: file, skillName: "demo", agent: "codex")
        let entry = try XCTUnwrap(store.listBackups().first)
        try store.restore(entry, to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "body")
        try FileManager.default.removeItem(at: entry.url)
        XCTAssertThrowsError(try store.restore(entry, to: file))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "body")
    }

    // MARK: - Naming and parsing

    func testBackupDirectoryNamingRoundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let name = SkillBackupStore.backupDirectoryName(skillName: "my-cool-skill", createdAt: date, unique: "ab12cd34")
        XCTAssertEqual(name, "my-cool-skill-20231114221320-AB12CD34")

        let parsed = try XCTUnwrap(SkillBackupStore.parseBackupDirectoryName(name))
        XCTAssertEqual(parsed.skillName, "my-cool-skill")
        XCTAssertEqual(parsed.createdAt, date)

        // A skill name without hyphens parses too.
        let plain = SkillBackupStore.backupDirectoryName(skillName: "alpha", createdAt: date, unique: "DEADBEEF")
        XCTAssertEqual(SkillBackupStore.parseBackupDirectoryName(plain)?.skillName, "alpha")

        // Arbitrary non-name directories are not parsed as backups.
        XCTAssertNil(SkillBackupStore.parseBackupDirectoryName("not-a-backup"))
        XCTAssertNil(SkillBackupStore.parseBackupDirectoryName("alpha-20231114221320-XYZ"))
    }

    func testLegacyUUIDBackupNamesStillParse() throws {
        let parsed = try XCTUnwrap(
            SkillBackupStore.parseBackupDirectoryName("alpha-3F2504E0-4F89-11D3-9A0C-0305E82C3301")
        )
        XCTAssertEqual(parsed.skillName, "alpha")
        XCTAssertNil(parsed.createdAt)

        let hyphenated = try XCTUnwrap(
            SkillBackupStore.parseBackupDirectoryName("my-cool-skill-3F2504E0-4F89-11D3-9A0C-0305E82C3301")
        )
        XCTAssertEqual(hyphenated.skillName, "my-cool-skill")
        XCTAssertNil(hyphenated.createdAt)
    }

    // MARK: - Listing

    func testListBackupsExposesSkillNameAgentTimeAndOriginalPath() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("src")
        let skill = try writeSkill("alpha", in: source)
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"))
        let created = Date(timeIntervalSince1970: 1_700_000_000)

        let entry = try store.backupItem(
            at: skill,
            skillName: "alpha",
            agent: "codex",
            createdAt: created
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: skill.path), "Backing up should move the source away")

        let listed = store.listBackups()
        XCTAssertEqual(listed.count, 1)
        let found = try XCTUnwrap(listed.first)
        XCTAssertEqual(found.id, entry.id)
        XCTAssertEqual(found.agent, "codex")
        XCTAssertEqual(found.skillName, "alpha")
        XCTAssertEqual(found.createdAt, created)
        XCTAssertEqual(found.originalPath, skill.standardizedFileURL.path)
        XCTAssertEqual(found.kind, .directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: found.url.appendingPathComponent("SKILL.md").path))

        XCTAssertEqual(store.listBackups(agent: "codex", skillName: "alpha").count, 1)
        XCTAssertTrue(store.listBackups(agent: "cursor").isEmpty)
        XCTAssertTrue(store.listBackups(skillName: "beta").isEmpty)
    }

    func testLegacyUUIDBackupDirectoriesAreListed() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root
            .appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("claude", isDirectory: true)
            .appendingPathComponent("alpha-3F2504E0-4F89-11D3-9A0C-0305E82C3301", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try "legacy".write(to: legacy.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let store = SkillBackupStore(root: root.appendingPathComponent("backups"))
        let listed = store.listBackups()
        XCTAssertEqual(listed.count, 1)
        let entry = try XCTUnwrap(listed.first)
        XCTAssertEqual(entry.agent, "claude")
        XCTAssertEqual(entry.skillName, "alpha")
        XCTAssertEqual(entry.kind, .directory)
        XCTAssertNil(entry.originalPath)
        XCTAssertNotNil(entry.createdAt, "Legacy entries fall back to the directory creation date")

        // Legacy entries can be restored like any other backup.
        let target = root.appendingPathComponent("claude-skills", isDirectory: true).appendingPathComponent("alpha")
        try store.restore(entry, to: target)
        XCTAssertEqual(try skillBody(target).trimmingCharacters(in: .whitespacesAndNewlines), "legacy")
    }

    // MARK: - Retention

    func testRetentionKeepsNewestBackupsPerAgent() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"), retentionLimit: 3)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        for index in 0 ..< 5 {
            let source = root.appendingPathComponent("src-\(index)")
            let skill = try writeSkill("alpha", in: source, marker: "Version \(index)")
            try store.backupItem(
                at: skill,
                skillName: "alpha",
                agent: "codex",
                createdAt: base.addingTimeInterval(Double(index))
            )
        }
        // Another agent keeps its own quota.
        let otherSource = root.appendingPathComponent("src-other")
        let otherSkill = try writeSkill("alpha", in: otherSource, marker: "Cursor copy")
        try store.backupItem(at: otherSkill, skillName: "alpha", agent: "cursor", createdAt: base)

        let kept = store.listBackups(agent: "codex")
        XCTAssertEqual(kept.count, 3, "Retention must never keep more than the limit")
        XCTAssertEqual(
            kept.map(\.createdAt),
            [4, 3, 2].map { base.addingTimeInterval(Double($0)) },
            "The oldest backups must be deleted first"
        )
        XCTAssertEqual(store.listBackups(agent: "cursor").count, 1, "Other agents are unaffected")
        XCTAssertEqual(store.listBackups().count, 4)
    }

    func testExplicitPruneAppliesLimit() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var store = SkillBackupStore(root: root.appendingPathComponent("backups"), retentionLimit: 10)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0 ..< 4 {
            let source = root.appendingPathComponent("src-\(index)")
            let skill = try writeSkill("alpha", in: source, marker: "Version \(index)")
            try store.backupItem(
                at: skill,
                skillName: "alpha",
                agent: "codex",
                createdAt: base.addingTimeInterval(Double(index))
            )
        }
        XCTAssertEqual(store.listBackups().count, 4)

        store.retentionLimit = 2
        let deleted = try store.pruneBackups(agent: "codex")
        XCTAssertEqual(deleted.count, 2)
        XCTAssertEqual(
            store.listBackups().map(\.createdAt),
            [3, 2].map { base.addingTimeInterval(Double($0)) }
        )
    }

    // MARK: - Restore

    func testRestorePutsContentBackAndBacksUpCurrentContentFirst() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"))
        let source = root.appendingPathComponent("src")
        let skill = try writeSkill("alpha", in: source, marker: "Version one")
        let backup = try store.backupItem(at: skill, skillName: "alpha", agent: "codex")

        // The user meanwhile created different content at the original location.
        let target = root.appendingPathComponent("codex-skills", isDirectory: true).appendingPathComponent("alpha")
        _ = try writeSkill("alpha", in: target.deletingLastPathComponent(), marker: "Version two")

        let displaced = try XCTUnwrap(store.restore(backup, to: target))
        XCTAssertTrue(try skillBody(target).contains("Version one"), "The backed-up content must be back in place")

        // The displaced content was preserved as a fresh backup and nothing was lost.
        XCTAssertEqual(displaced.skillName, "alpha")
        XCTAssertEqual(try skillBody(displaced.url).contains("Version two"), true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.url.appendingPathComponent("SKILL.md").path),
                      "The restored backup itself is kept in the store")
        XCTAssertEqual(store.listBackups().count, 2)
    }

    func testRestoreOverDanglingSymlinkBacksUpLinkAndReinstallsDirectory() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"))
        let source = root.appendingPathComponent("src")
        let skill = try writeSkill("alpha", in: source, marker: "Version one")
        let backup = try store.backupItem(at: skill, skillName: "alpha", agent: "codex")

        // The original location now holds a dangling link the user created.
        let target = root.appendingPathComponent("codex-skills", isDirectory: true).appendingPathComponent("alpha")
        let danglingDestination = root.appendingPathComponent("gone").path
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: danglingDestination)

        let displaced = try XCTUnwrap(store.restore(backup, to: target))
        XCTAssertFalse(isSymbolicLink(target), "The directory payload replaces the link")
        XCTAssertTrue(try skillBody(target).contains("Version one"))
        XCTAssertEqual(displaced.kind, .symlink)
        XCTAssertEqual(displaced.symlinkDestination, danglingDestination)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: SkillBackupStore.metadataURL(for: displaced.url).path),
            "The displaced link is recorded in backup metadata"
        )
    }

    func testSymlinkBackupRoundTrip() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"))
        let link = root.appendingPathComponent("codex-skills", isDirectory: true).appendingPathComponent("alpha")
        let destination = root.appendingPathComponent("gone").path
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: destination)

        let entry = try store.backupItem(at: link, skillName: "alpha", agent: "codex")
        XCTAssertEqual(entry.kind, .symlink)
        XCTAssertEqual(entry.symlinkDestination, destination)
        XCTAssertFalse(isSymbolicLink(link), "The link is moved aside")

        try store.restore(entry, to: link)
        XCTAssertTrue(isSymbolicLink(link))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), destination)
    }

    // MARK: - Deleting

    func testDeleteBackupRemovesOnlyThatEntry() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SkillBackupStore(root: root.appendingPathComponent("backups"))
        var entries: [SkillBackupEntry] = []
        for index in 0 ..< 2 {
            let source = root.appendingPathComponent("src-\(index)")
            let skill = try writeSkill("alpha", in: source, marker: "Version \(index)")
            entries.append(try store.backupItem(at: skill, skillName: "alpha", agent: "codex"))
        }

        try store.deleteBackup(entries[0])
        let remaining = store.listBackups()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.id, entries[1].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: entries[0].url.path))

        // Deleting a path outside the backup root must be refused.
        let outside = SkillBackupEntry(
            agent: "codex",
            skillName: "alpha",
            createdAt: Date(),
            originalPath: nil,
            kind: .directory,
            symlinkDestination: nil,
            url: root.appendingPathComponent("precious")
        )
        try "keep".write(to: outside.url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try store.deleteBackup(outside))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.url.path))
    }

    // MARK: - setSkill integration

    func testSetSkillRemovalBacksUpRealDirectoryButNotSymlink() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("agents-skills")
        let codex = root.appendingPathComponent("codex")
        let backups = root.appendingPathComponent("backups")
        let real = try writeSkill("real", in: codex, marker: "Only copy")
        let linkedSource = try writeSkill("linked", in: shared)

        let removedReal = try AgentIntegration.setSkill(
            nil,
            named: "real",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertTrue(removedReal.contains { $0.hasPrefix("Backup:") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: real.path))

        try FileManager.default.createSymbolicLink(
            at: codex.appendingPathComponent("linked"),
            withDestinationURL: linkedSource
        )
        let removedLink = try AgentIntegration.setSkill(
            nil,
            named: "linked",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: false
        )
        XCTAssertTrue(removedLink.contains { $0.hasPrefix("Removed link:") })
        XCTAssertFalse(removedLink.contains { $0.hasPrefix("Backup:") }, "Removing a symlink must not create a backup")
        XCTAssertTrue(FileManager.default.fileExists(atPath: linkedSource.appendingPathComponent("SKILL.md").path))

        let store = SkillBackupStore(root: backups)
        let listed = store.listBackups()
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed.first?.skillName, "real")
        XCTAssertEqual(try skillBody(try XCTUnwrap(listed.first?.url)).contains("Only copy"), true)
    }

    func testSetSkillEnableReplacesDanglingLinkOnlyAfterBackup() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("agents-skills")
        let codex = root.appendingPathComponent("codex")
        let backups = root.appendingPathComponent("backups")
        let source = try writeSkill("alpha", in: shared)
        let target = codex.appendingPathComponent("alpha")
        let danglingDestination = root.appendingPathComponent("gone").path
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: danglingDestination)

        let messages = try AgentIntegration.setSkill(
            source,
            named: "alpha",
            agent: "codex",
            skillsURL: codex,
            sharedLibrary: shared,
            backupRoot: backups,
            enabled: true
        )
        XCTAssertTrue(messages.contains { $0.hasPrefix("Backup:") }, "The replaced link must be preserved first")
        XCTAssertTrue(messages.contains { $0.hasPrefix("Linked:") })
        XCTAssertTrue(AgentIntegration.hasSkill(named: "alpha", in: codex))

        let store = SkillBackupStore(root: backups)
        let listed = store.listBackups()
        XCTAssertEqual(listed.count, 1)
        let entry = try XCTUnwrap(listed.first)
        XCTAssertEqual(entry.skillName, "alpha")
        XCTAssertEqual(entry.kind, .symlink)
        XCTAssertEqual(entry.symlinkDestination, danglingDestination)
    }

    func testSetSkillHonorsConfiguredRetentionLimit() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = root.appendingPathComponent("agents-skills")
        let codex = root.appendingPathComponent("codex")
        let backups = root.appendingPathComponent("backups")

        for index in 0 ..< 3 {
            let skill = try writeSkill("alpha", in: codex, marker: "Version \(index)")
            _ = try AgentIntegration.setSkill(
                nil,
                named: "alpha",
                agent: "codex",
                skillsURL: codex,
                sharedLibrary: shared,
                backupRoot: backups,
                retentionLimit: 2,
                enabled: false
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: skill.path))
        }

        let store = SkillBackupStore(root: backups)
        XCTAssertEqual(store.listBackups().count, 2, "Backups beyond the configured limit are pruned")
    }
}
