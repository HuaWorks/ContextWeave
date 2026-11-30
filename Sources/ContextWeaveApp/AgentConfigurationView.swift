import SwiftUI
import AppKit
import ContextWeaveCore

struct AgentConfigurationPage: View {
    @EnvironmentObject private var store: SettingsStore
    @State private var installs: [AgentInstallInfo] = []
    @State private var statuses: [AgentConnectionStatus] = []
    @State private var selectedAgent: String?
    @State private var feedback: AgentConfigFeedback?
    @State private var probeGeneration = 0

    private static let versionColumn: CGFloat = 86
    private static let toggleColumn: CGFloat = 48
    private var currentHelper: String { AppPaths.helperExecutable }
    private var helperAvailable: Bool { AppPaths.helperAvailable }
    private var installed: [AgentInstallInfo] { installs.filter(\.installed) }
    private var missing: [AgentInstallInfo] { installs.filter { !$0.installed } }

    var body: some View {
        HStack(spacing: 0) {
            list
            Divider()
            detail
        }
        .background(Weave.canvas)
        .onAppear { reload() }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                section(title: AppLanguage.text("agents.page.installed"), count: installed.count, showsColumns: true) {
                    ForEach(Array(installed.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider() }
                        row(item)
                    }
                }
                if !missing.isEmpty {
                    section(title: AppLanguage.text("agents.page.notInstalled"), count: missing.count, showsColumns: true) {
                        ForEach(Array(missing.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider() }
                            row(item)
                        }
                    }
                }
                memoryControl
                if let feedback {
                    Text(feedback.text)
                        .font(.caption)
                        .foregroundStyle(feedback.isError ? Color.red : Weave.muted)
                        .textSelection(.enabled)
                }
            }
            .padding(16)
        }
        .frame(minWidth: 380, idealWidth: 460)
        .frame(maxWidth: 520, maxHeight: .infinity)
        .background(Weave.sidebar)
    }

    private var detail: some View {
        Group {
            if let selectedAgent, let item = installs.first(where: { $0.agent == selectedAgent }) {
                agentDetail(item)
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Weave.canvas)
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Weave.muted)
            Text(AppLanguage.text("agents.page.placeholderTitle"))
                .font(.title3.weight(.semibold))
            Text(AppLanguage.text("agents.page.placeholder"))
                .font(.callout)
                .foregroundStyle(Weave.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func agentDetail(_ item: AgentInstallInfo) -> some View {
        let spec = AgentAppCatalog.spec(item.agent)
        let status = statuses.first { $0.agent == item.agent }
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    AgentMark(agent: item.agent, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(HandoffModel.agentName(item.agent)).font(.title2.bold())
                        Text(subtitle(item))
                            .font(.caption)
                            .foregroundStyle(Weave.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if !item.installed, let command = spec?.installCommand {
                        Button(AppLanguage.text("agents.page.install")) {
                            do { try AgentAppCatalog.openInstallTerminal(id: item.agent, command: command) }
                            catch { feedback = AgentConfigFeedback(text: error.localizedDescription, isError: true) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                configCard(AppLanguage.text("agents.page.provider")) {
                    AgentProviderEditor(agent: item.agent)
                    if ["claude", "codex", "gemini", "grokbuild", "antigravity"].contains(item.agent) {
                        AgentQuotaBlock(agent: item.agent)
                    }
                }
                if spec?.captures == true {
                    configCard(AppLanguage.text("agents.page.capture")) {
                        Toggle(AppLanguage.text("settings.agents.memoryAutoUpdate"), isOn: Binding(
                            get: { store.settings.memoryAutoUpdateAgents.contains(item.agent) },
                            set: { on in
                                store.update {
                                    if on { $0.memoryAutoUpdateAgents.insert(item.agent) }
                                    else { $0.memoryAutoUpdateAgents.remove(item.agent) }
                                }
                            }
                        ))
                        .toggleStyle(.switch)
                    }
                }
                if spec?.managesMCP == true {
                    configCard(AppLanguage.text("agents.page.mcp")) {
                        if let status {
                            Label(stateLabel(status), systemImage: status.state == .connected ? "checkmark.circle.fill" : "circle.dashed")
                                .font(.callout)
                                .foregroundStyle(status.state == .connected ? Color.green : Weave.muted)
                            Text(AppLanguage.text("agents.page.mcpFollowsSwitch"))
                                .font(.caption)
                                .foregroundStyle(Weave.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(AppLanguage.text("settings.agents.checking"))
                                .font(.caption)
                                .foregroundStyle(Weave.muted)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
        }
    }

    private func configCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Weave.muted)
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Weave.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
        }
    }

    private func section<Content: View>(title: String, count: Int, showsColumns: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("\(title) · \(count)")
                    .font(.caption.weight(.semibold))
                if showsColumns {
                    Image(systemName: "questionmark.circle")
                        .help(Text(AppLanguage.text("agents.page.displayHelp")))
                }
                Spacer(minLength: 12)
                if showsColumns {
                    Text(AppLanguage.text("agents.page.version"))
                        .frame(width: Self.versionColumn, alignment: .trailing)
                    Text(AppLanguage.text("agents.page.display"))
                        .frame(width: Self.toggleColumn, alignment: .center)
                }
            }
            .font(.caption)
            .foregroundStyle(Weave.muted)
            .padding(.horizontal, 12)
            VStack(spacing: 0) { content() }
                .background(Weave.card)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
        }
    }

    private func row(_ item: AgentInstallInfo) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                AgentMark(agent: item.agent, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(HandoffModel.agentName(item.agent))
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        if item.packageSource == "npm" {
                            Text("npm")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .overlay(Capsule().strokeBorder(Weave.line))
                        }
                    }
                    Text(subtitle(item))
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(versionText(item))
                    .font(.caption)
                    .foregroundStyle(item.installed ? Weave.ink : Weave.muted)
                    .lineLimit(1)
                    .frame(width: Self.versionColumn, alignment: .trailing)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                selectedAgent = selectedAgent == item.agent ? nil : item.agent
            }
            Toggle("", isOn: displayBinding(item))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!item.installed)
                .frame(width: Self.toggleColumn, alignment: .center)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selectedAgent == item.agent ? Color.primary.opacity(0.08) : Color.clear)
        )
    }

    private func subtitle(_ item: AgentInstallInfo) -> String {
        if let path = item.path { return AppPaths.abbreviate(path) }
        if let hint = AgentAppCatalog.spec(item.agent)?.hintKey { return AppLanguage.text(hint) }
        return AppLanguage.text("agents.page.notFound")
    }

    private func versionText(_ item: AgentInstallInfo) -> String {
        if !item.installed { return AppLanguage.text("agents.page.missing") }
        if let version = item.version, !version.isEmpty { return version }
        if item.readsVersion { return "…" }
        return AppLanguage.text("agents.page.connected")
    }

    private func displayBinding(_ item: AgentInstallInfo) -> Binding<Bool> {
        let captures = AgentAppCatalog.spec(item.agent)?.captures == true
        return Binding(
            get: {
                if captures { return store.settings.agentShown(item.agent) }
                return !store.settings.hiddenAgents.contains(item.agent)
            },
            set: { shown in
                guard item.installed else { return }
                let managesMCP = AgentAppCatalog.spec(item.agent)?.managesMCP == true
                if managesMCP {
                    guard !shown || helperAvailable else {
                        feedback = AgentConfigFeedback(text: AppLanguage.text("settings.agents.helperMissingHint"), isError: true)
                        return
                    }
                    configure(agents: [item.agent], removing: !shown)
                    guard feedback?.isError != true else { return }
                }
                store.update {
                    if shown {
                        $0.hiddenAgents.remove(item.agent)
                        $0.disabledAgents.remove(item.agent)
                    } else {
                        $0.hiddenAgents.insert(item.agent)
                        if captures { $0.disabledAgents.insert(item.agent) }
                    }
                }
            }
        )
    }

    private var memoryControl: some View {
        HStack {
            Text(AppLanguage.text("agents.page.memory"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Weave.muted)
            Picker(AppLanguage.text("settings.agents.memoryThreshold"), selection: Binding(
                get: { store.settings.memoryAutoUpdateMessageThreshold },
                set: { value in store.update { $0.memoryAutoUpdateMessageThreshold = value } }
            )) {
                ForEach(AppSettings.memoryMessageThresholdChoices, id: \.self) { count in
                    Text(String(format: AppLanguage.text("settings.agents.memoryThresholdCount"), count)).tag(count)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            Spacer()
            Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help(Text(AppLanguage.text("settings.agents.refresh")))
        }
    }

    private func reload() {
        probeGeneration += 1
        let generation = probeGeneration
        installs = AgentAppCatalog.snapshot()
        statuses = AgentIntegration.status(codexHome: AppPaths.codexHome, dshHome: AppPaths.dshHome)
            + [
                AgentIntegration.cursorStatus(home: AppPaths.cursorHome),
                AgentIntegration.antigravityStatus(home: AppPaths.antigravityConfigHome),
                AgentIntegration.claudeStatus(home: AppPaths.claudeConfigHome)
            ]
        let jobs = installs.compactMap { item -> (String, String)? in
            guard item.installed, item.readsVersion, item.version == nil, let path = item.path, !path.hasSuffix(".app") else { return nil }
            return (item.agent, path)
        }
        Task.detached {
            var found: [String: String] = [:]
            for (agent, path) in jobs {
                if let version = AgentAppCatalog.readVersion(executable: path) {
                    found[agent] = version
                }
            }
            await MainActor.run {
                guard generation == probeGeneration else { return }
                for index in installs.indices where installs[index].readsVersion {
                    installs[index].version = found[installs[index].agent]
                    installs[index].readsVersion = false
                }
            }
        }
    }

    private func configure(agents: [String], removing: Bool = false) {
        let homes = [
            "codex": AppPaths.codexHome,
            "dsh": AppPaths.dshHome,
            "cursor": AppPaths.cursorHome,
            "antigravity": AppPaths.antigravityConfigHome,
            "claude": AppPaths.claudeConfigHome
        ]
        var messages: [String] = []
        var failed = false
        for agent in agents {
            guard let home = homes[agent] else { continue }
            do {
                _ = try AgentIntegration.configure(agent: agent, executable: removing ? nil : currentHelper, home: home)
                messages.append("\(HandoffModel.agentName(agent)): \(AppLanguage.text(removing ? "settings.agents.removedOne" : "settings.agents.configuredOne"))")
            } catch {
                failed = true
                messages.append("\(HandoffModel.agentName(agent)): \(error.localizedDescription)")
            }
        }
        feedback = AgentConfigFeedback(text: messages.joined(separator: "\n"), isError: failed)
        reload()
    }

    private func stateLabel(_ status: AgentConnectionStatus) -> String {
        switch status.state {
        case .notConfigured:
            return AppLanguage.text("settings.agents.notConnected")
        case .unmanaged:
            return AppLanguage.text("settings.agents.unmanaged")
        case .unreadable:
            return AppLanguage.text("settings.agents.unreadable")
        case .connected:
            guard let helper = status.helperPath else { return AppLanguage.text("settings.agents.connected") }
            if !FileManager.default.isExecutableFile(atPath: helper) { return AppLanguage.text("settings.agents.helperMissing") }
            if helper != currentHelper { return AppLanguage.text("settings.agents.helperMismatch") }
            return AppLanguage.text("settings.agents.connected")
        }
    }
}

private struct AgentConfigFeedback {
    let text: String
    var isError = false
}

