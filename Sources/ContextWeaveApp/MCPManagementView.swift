import SwiftUI
import ContextWeaveCore

enum SideTool: String, CaseIterable, Identifiable {
    case agents
    case skills
    case mcp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agents: AppLanguage.text("rail.agents")
        case .mcp: AppLanguage.text("rail.mcp")
        case .skills: AppLanguage.text("rail.skills")
        }
    }

    var icon: String {
        switch self {
        case .agents: "square.stack.3d.up"
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .skills: "wand.and.stars"
        }
    }
}

struct MCPManagementPage: View {
    @EnvironmentObject private var store: SettingsStore
    @State private var servers: [MCPServerListing] = []
    @State private var pendingSync: MCPServerListing?
    @State private var feedback: String?
    @State private var failed = false

    private var visible: [MCPServerListing] {
        servers.filter { store.settings.agentEnabled($0.agent) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(AppLanguage.text("settings.mcp.title")).font(.title2.bold())
                Text(AppLanguage.text("settings.mcp.hint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if visible.isEmpty {
                    Text(AppLanguage.text("settings.mcp.empty"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(visible) { server in
                            if server.id != visible.first?.id { Divider() }
                            serverRow(server)
                        }
                    }
                    .background(Weave.card)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let feedback {
                    Text(feedback)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(failed ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Weave.canvas)
        .task { reload() }
        .confirmationDialog(
            Text(AppLanguage.text("settings.mcp.syncTitle")),
            isPresented: Binding(get: { pendingSync != nil }, set: { if !$0 { pendingSync = nil } }),
            titleVisibility: .visible
        ) {
            Button(AppLanguage.text("settings.mcp.sync")) { syncPending() }
            Button(AppLanguage.text("settings.cancel"), role: .cancel) {}
        } message: {
            Text(AppLanguage.text("settings.mcp.syncMessage"))
        }
    }

    private func serverRow(_ server: MCPServerListing) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AgentMark(agent: server.agent, size: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(server.name).font(.headline)
                Text(HandoffModel.agentName(server.agent))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !server.summary.isEmpty {
                    Text(server.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if ["claude", "cursor", "antigravity"].contains(server.agent) {
                Button(AppLanguage.text("settings.mcp.sync")) { pendingSync = server }
                    .controlSize(.small)
            }
        }
        .padding(12)
    }

    private func reload() {
        let files: [(String, URL)] = [
            ("codex", AppPaths.codexHome.appendingPathComponent("config.toml")),
            ("dsh", AppPaths.dshHome.appendingPathComponent("cordis.patch.yml")),
            ("cursor", AppPaths.cursorHome.appendingPathComponent("mcp.json")),
            ("antigravity", AppPaths.antigravityConfigHome.appendingPathComponent("mcp_config.json")),
            ("claude", ClaudePaths().configuration)
        ]
        servers = files.flatMap { agent, url in AgentIntegration.mcpInventory(agent: agent, configURL: url) }
    }

    private func syncPending() {
        guard let server = pendingSync else { return }
        let files: [String: URL] = [
            "cursor": AppPaths.cursorHome.appendingPathComponent("mcp.json"),
            "antigravity": AppPaths.antigravityConfigHome.appendingPathComponent("mcp_config.json"),
            "claude": ClaudePaths().configuration
        ]
        guard let source = files[server.agent] else { pendingSync = nil; return }
        let destinations = files.filter { $0.key != server.agent }.map(\.value)
        do {
            let messages = try AgentIntegration.copyJSONMCPServer(server.name, from: source, to: destinations)
            feedback = messages.joined(separator: "\n")
            failed = false
        } catch {
            feedback = error.localizedDescription
            failed = true
        }
        pendingSync = nil
        reload()
    }
}

struct SkillsPlaceholderPage: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Weave.muted)
            Text(AppLanguage.text("rail.skills"))
                .font(.title3.weight(.semibold))
            Text(AppLanguage.text("skills.placeholder"))
                .font(.callout)
                .foregroundStyle(Weave.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Weave.canvas)
    }
}
