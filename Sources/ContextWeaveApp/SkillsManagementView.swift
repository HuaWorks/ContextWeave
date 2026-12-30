import SwiftUI
import ContextWeaveCore

struct SkillsManagementPage: View {
    @EnvironmentObject private var store: SettingsStore
    @State private var installed: [String: Set<String>] = [:]
    @State private var catalog: [String: AgentSkillEntry] = [:]
    @State private var installedAgents: Set<String>?
    @State private var feedback: SkillsMatrixFeedback?
    @State private var hoveredKey: String?
    @State private var backups: [SkillBackupEntry] = []
    @State private var pendingDelete: SkillBackupEntry?
    @State private var retentionLimit: Int =
        UserDefaults.standard.object(forKey: Self.retentionKey) as? Int
            ?? SkillBackupStore.defaultRetentionLimit

    private static let agentColumn: CGFloat = 104
    private static let retentionKey = "skills.backup.retentionLimit"

    private var files: [(agent: String, url: URL)] {
        [
            ("codex", AppPaths.codexSkills),
            ("dsh", AppPaths.dshSkills),
            ("cursor", AppPaths.cursorSkills),
            ("antigravity", AppPaths.antigravitySkills),
            ("claude", AppPaths.claudeSkills)
        ]
    }

    private var enabledAgents: [String] {
        let installed = installedAgents ?? []
        return files.map { $0.agent }.filter {
            installed.contains($0) && store.settings.agentShown($0)
        }
    }

    private var names: [String] {
        catalog.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(AppLanguage.text("skills.title")).font(.title2.bold())
                Text(AppLanguage.text("skills.hint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if installedAgents != nil {
                    if enabledAgents.isEmpty {
                        notice(AppLanguage.text("skills.noAgents"))
                    } else if names.isEmpty {
                        notice(AppLanguage.text("skills.empty"))
                    } else {
                        matrix
                    }
                }
                if let feedback {
                    Text(feedback.text)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(feedback.isError ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                }
                backupSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Weave.canvas)
        .task { reload() }
        .onChange(of: store.settings) { _ in reload() }
        .alert(
            AppLanguage.text("skills.backup.deleteTitle"),
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { presented in if !presented { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { entry in
            Button(role: .destructive) {
                deleteBackup(entry)
                pendingDelete = nil
            } label: {
                Text(AppLanguage.text("skills.backup.deleteConfirmAction"))
            }
            Button(role: .cancel) {
                pendingDelete = nil
            } label: {
                Text(AppLanguage.text("skills.backup.cancel"))
            }
        } message: { entry in
            Text(String(format: AppLanguage.text("skills.backup.deleteConfirm"), entry.skillName))
        }
    }

    private var matrix: some View {
        VStack(spacing: 0) {
            matrixHeader
            Divider()
            ForEach(names, id: \.self) { name in
                matrixRow(name)
                if name != names.last { Divider() }
            }
        }
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
    }

    private var matrixHeader: some View {
        HStack(spacing: 0) {
            Text(AppLanguage.text("skills.column"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Weave.muted)
                .padding(.leading, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(enabledAgents, id: \.self) { agent in
                VStack(spacing: 4) {
                    AgentMark(agent: agent, size: 22)
                    Text(HandoffModel.agentName(agent))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Weave.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(width: Self.agentColumn)
            }
        }
        .padding(.vertical, 10)
        .background(Weave.canvas.opacity(0.45))
    }

    private func matrixRow(_ name: String) -> some View {
        let entry = catalog[name]
        let configured = enabledAgents.filter { installed[$0]?.contains(name) == true }.count
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Text(String(format: AppLanguage.text("skills.configuredCount"), configured, enabledAgents.count))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Weave.muted)
                }
                if let summary = entry?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(2)
                        .help(Text(summary))
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(enabledAgents, id: \.self) { agent in
                checkbox(agent: agent, name: name)
            }
        }
        .padding(.vertical, 9)
    }

    private func checkbox(agent: String, name: String) -> some View {
        let key = "\(agent)|\(name)"
        let isOn = installed[agent]?.contains(name) == true
        return Button {
            toggle(agent: agent, name: name)
        } label: {
            Image(systemName: isOn ? "checkmark.square.fill" : "square")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(isOn ? Weave.thread : Weave.muted)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hoveredKey == key ? Weave.sidebar.opacity(0.6) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(width: Self.agentColumn)
        .help(Text(cellHelp(agent: agent, name: name, isOn: isOn)))
        .onHover { hovering in
            if hovering {
                hoveredKey = key
            } else if hoveredKey == key {
                hoveredKey = nil
            }
        }
        .accessibilityLabel(Text("\(HandoffModel.agentName(agent)) · \(name)"))
        .accessibilityValue(Text(AppLanguage.text(isOn ? "skills.configured" : "skills.notConfigured")))
    }

    // MARK: - Backup management

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(AppLanguage.text("skills.backup.title"))
                    .font(.title3.bold())
                Spacer()
                Text(String(format: AppLanguage.text("skills.backup.retention"), retentionLimit))
                    .font(.caption)
                    .foregroundStyle(Weave.muted)
                Stepper(
                    AppLanguage.text("skills.backup.retentionLabel"),
                    value: $retentionLimit,
                    in: 1 ... 50
                )
                .labelsHidden()
                .fixedSize()
                .help(Text(AppLanguage.text("skills.backup.retentionHelp")))
                .onChange(of: retentionLimit) { value in
                    UserDefaults.standard.set(value, forKey: Self.retentionKey)
                }
            }
            Text(AppLanguage.text("skills.backup.hint"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if backups.isEmpty {
                notice(AppLanguage.text("skills.backup.empty"))
            } else {
                backupList
            }
        }
    }

    private var backupList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(AppLanguage.text("skills.backup.column.agent"))
                    .frame(width: Self.agentColumn, alignment: .leading)
                Text(AppLanguage.text("skills.backup.column.skill"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppLanguage.text("skills.backup.column.created"))
                    .frame(width: 150, alignment: .leading)
                Text(AppLanguage.text("skills.backup.column.original"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppLanguage.text("skills.backup.column.actions"))
                    .frame(width: 150, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Weave.muted)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Weave.canvas.opacity(0.45))
            Divider()
            ForEach(backups) { entry in
                backupRow(entry)
                if entry.id != backups.last?.id { Divider() }
            }
        }
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
    }

    private func backupRow(_ entry: SkillBackupEntry) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                AgentMark(agent: entry.agent, size: 18)
                Text(HandoffModel.agentName(entry.agent))
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(width: Self.agentColumn, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.skillName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if entry.kind == .symlink, let destination = entry.symlinkDestination {
                    Text(String(format: AppLanguage.text("skills.backup.kindLink"), destination))
                        .font(.caption2)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                        .help(Text(destination))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Weave.muted)
                .frame(width: 150, alignment: .leading)
            Text(entry.originalPath ?? "—")
                .font(.caption2)
                .foregroundStyle(Weave.muted)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(entry.originalPath ?? ""))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button(AppLanguage.text("skills.backup.restore")) {
                    restore(entry)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button(AppLanguage.text("skills.backup.delete"), role: .destructive) {
                    pendingDelete = entry
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func backupStore() -> SkillBackupStore {
        SkillBackupStore(root: AppPaths.skillBackupRoot, retentionLimit: retentionLimit)
    }

    private func restore(_ entry: SkillBackupEntry) {
        guard let directory = files.first(where: { $0.agent == entry.agent })?.url,
              let target = entry.restoreTarget(in: directory) else {
            feedback = SkillsMatrixFeedback(
                text: AppLanguage.text("skills.backup.unknownAgent"),
                isError: true
            )
            return
        }
        do {
            let displaced = try backupStore().restore(entry, to: target)
            reload()
            let key = displaced == nil ? "skills.backup.restored" : "skills.backup.restoredPreserved"
            feedback = SkillsMatrixFeedback(
                text: String(
                    format: AppLanguage.text(key),
                    entry.skillName,
                    HandoffModel.agentName(entry.agent)
                ),
                isError: false
            )
        } catch {
            reload()
            feedback = SkillsMatrixFeedback(text: error.localizedDescription, isError: true)
        }
    }

    private func deleteBackup(_ entry: SkillBackupEntry) {
        do {
            try backupStore().deleteBackup(entry)
            reload()
            feedback = SkillsMatrixFeedback(
                text: String(format: AppLanguage.text("skills.backup.deleted"), entry.skillName),
                isError: false
            )
        } catch {
            reload()
            feedback = SkillsMatrixFeedback(text: error.localizedDescription, isError: true)
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Weave.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
    }

    private func cellHelp(agent: String, name: String, isOn: Bool) -> String {
        let format = AppLanguage.text(isOn ? "skills.removeHelp" : "skills.addHelp")
        return String(format: format, HandoffModel.agentName(agent), name)
    }

    private func reload() {
        installedAgents = AgentAppCatalog.installedIDs()
        var loaded: [String: Set<String>] = [:]
        for (agent, url) in files {
            loaded[agent] = Set(AgentIntegration.skillEntries(in: url).map(\.name))
        }
        let scanned = AgentIntegration.skillCatalog(
            sharedDirectories: [AppPaths.sharedSkillDirectory],
            agentDirectories: files.map(\.url)
        )
        var merged = catalog
        for entry in scanned {
            merged[entry.name] = entry
        }
        installed = loaded
        catalog = merged
        backups = backupStore().listBackups()
    }

    private func toggle(agent: String, name: String) {
        guard let url = files.first(where: { $0.agent == agent })?.url else { return }
        let isOn = installed[agent]?.contains(name) == true
        let source = catalog[name]?.sourceURL
        do {
            let messages = try AgentIntegration.setSkill(
                isOn ? nil : source,
                named: name,
                agent: agent,
                skillsURL: url,
                sharedLibrary: AppPaths.sharedSkillDirectory,
                backupRoot: AppPaths.skillBackupRoot,
                retentionLimit: retentionLimit,
                enabled: !isOn
            )
            reload()
            let backedUp = messages.contains { $0.hasPrefix("Backup:") }
            let key = isOn ? (backedUp ? "skills.removedBackedUp" : "skills.removed") : "skills.added"
            let format = AppLanguage.text(key)
            feedback = SkillsMatrixFeedback(
                text: String(format: format, name, HandoffModel.agentName(agent)),
                isError: false
            )
        } catch {
            reload()
            feedback = SkillsMatrixFeedback(text: error.localizedDescription, isError: true)
        }
    }
}

private struct SkillsMatrixFeedback {
    let text: String
    let isError: Bool
}
