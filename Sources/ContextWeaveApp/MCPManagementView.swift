import SwiftUI
import ContextWeaveCore

enum SideTool: String, CaseIterable, Identifiable {
    case models
    case agents
    case skills
    case mcp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .models: AppLanguage.text("rail.models")
        case .agents: AppLanguage.text("rail.agents")
        case .mcp: AppLanguage.text("rail.mcp")
        case .skills: AppLanguage.text("rail.skills")
        }
    }

    var icon: String {
        switch self {
        case .models: "cpu"
        case .agents: "square.stack.3d.up"
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .skills: "wand.and.stars"
        }
    }
}

struct MCPManagementPage: View {
    @EnvironmentObject private var store: SettingsStore
    @State private var definitions: [String: [String: MCPServerDefinition]] = [:]
    @State private var catalog: [String: MCPServerDefinition] = [:]
    @State private var installedAgents: Set<String>?
    @State private var feedback: MCPMatrixFeedback?
    @State private var hoveredKey: String?

    private static let agentColumn: CGFloat = 104

    private var files: [(agent: String, url: URL)] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment
        let config = env["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".config")
        let grok = env["GROK_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".grok")
        let mimo = env["MIMOCODE_HOME"].map { URL(fileURLWithPath: $0) } ?? config.appendingPathComponent("mimocode")
        return [
            ("opencode", config.appendingPathComponent("opencode/opencode.json")),
            ("mimo", mimo.appendingPathComponent("mimocode.json")),
            ("zcode", home.appendingPathComponent(".zcode/cli/config.json")),
            ("grokbuild", grok.appendingPathComponent("config.toml")),
            ("codex", AppPaths.codexHome.appendingPathComponent("config.toml")),
            ("dsh", AppPaths.dshHome.appendingPathComponent("cordis.patch.yml")),
            ("cursor", AppPaths.cursorHome.appendingPathComponent("mcp.json")),
            ("antigravity", AppPaths.antigravityConfigHome.appendingPathComponent("mcp_config.json")),
            ("claude", ClaudePaths().configuration)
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
                Text(AppLanguage.text("settings.mcp.title")).font(.title2.bold())
                Text(AppLanguage.text("settings.mcp.hint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if installedAgents != nil {
                    if enabledAgents.isEmpty {
                        notice(AppLanguage.text("settings.mcp.noAgents"))
                    } else {
                        ScrollView(.horizontal) {
                            matrix.frame(minWidth: CGFloat(enabledAgents.count) * Self.agentColumn + 260)
                        }
                    }
                }
                if let feedback {
                    Text(feedback.text)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(feedback.isError ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Weave.canvas)
        .task { reload() }
        .onChange(of: store.settings) { _ in reload() }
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
            Text(AppLanguage.text("settings.mcp.server"))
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
        let definition = catalog[name]
        let configured = enabledAgents.filter { definitions[$0]?[name] != nil }.count
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let summary = definition?.config.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Weave.muted)
                            .lineLimit(1)
                    }
                    Text(String(format: AppLanguage.text("settings.mcp.configuredCount"), configured, enabledAgents.count))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Weave.muted)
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
        let isOn = definitions[agent]?[name] != nil
        let supported = Self.isSupportedName(name, agent: agent)
        return Button {
            toggle(agent: agent, name: name)
        } label: {
            Image(systemName: isOn ? "checkmark.square.fill" : "square")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(isOn ? Weave.thread : (supported ? Weave.muted : Weave.muted.opacity(0.35)))
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hoveredKey == key ? Weave.sidebar.opacity(0.6) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!supported)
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
        .accessibilityValue(Text(AppLanguage.text(isOn ? "settings.mcp.configured" : "settings.mcp.notConfigured")))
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
        guard Self.isSupportedName(name, agent: agent) else {
            return AppLanguage.text("settings.mcp.nameUnsupported")
        }
        let format = AppLanguage.text(isOn ? "settings.mcp.removeHelp" : "settings.mcp.addHelp")
        return String(format: format, HandoffModel.agentName(agent), name)
    }

    private static func isSupportedName(_ name: String, agent: String) -> Bool {
        if ["opencode", "mimo", "zcode"].contains(agent) { return name == "contextweave" }
        guard agent == "dsh" else { return true }
        return name.range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil
    }

    private func reload() {
        installedAgents = AgentAppCatalog.installedIDs()
        var loaded: [String: [String: MCPServerDefinition]] = [:]
        var merged = catalog
        // The ContextWeave MCP row is always available in the matrix; real
        // registrations below replace this placeholder with their own summary.
        merged["contextweave"] = MCPServerDefinition(
            name: "contextweave",
            config: MCPServerConfig(command: AppPaths.helperExecutable)
        )
        for (agent, url) in files {
            let list = AgentIntegration.mcpDefinitions(agent: agent, configURL: url)
            var entries: [String: MCPServerDefinition] = [:]
            for definition in list {
                entries[definition.name] = definition
                // Keep a known definition so a row stays visible after its last checkbox is
                // cleared, and can be configured again without recreating the page.
                merged[definition.name] = definition
            }
            loaded[agent] = entries
        }
        definitions = loaded
        catalog = merged
    }

    private func configURL(for agent: String) -> URL? {
        files.first { $0.agent == agent }?.url
    }

    private func sourceDefinition(for name: String) -> MCPServerDefinition? {
        HandoffService.supportedAgents.compactMap { definitions[$0]?[name] }.first ?? catalog[name]
    }

    private func toggle(agent: String, name: String) {
        guard let url = configURL(for: agent) else { return }
        let isOn = definitions[agent]?[name] != nil
        if name == "contextweave" {
            toggleContextWeave(agent: agent, url: url, removing: isOn)
            return
        }
        let definition = sourceDefinition(for: name)
        do {
            _ = try AgentIntegration.setMCPServer(
                isOn ? nil : definition,
                named: name,
                agent: agent,
                configURL: url,
                enabled: !isOn
            )
            reload()
            let format = AppLanguage.text(isOn ? "settings.mcp.removed" : "settings.mcp.added")
            feedback = MCPMatrixFeedback(
                text: String(format: format, name, HandoffModel.agentName(agent)),
                isError: false
            )
        } catch {
            reload()
            feedback = MCPMatrixFeedback(text: error.localizedDescription, isError: true)
        }
    }

    /// The ContextWeave server is a managed registration (marker env on JSON
    /// agents, managed blocks on Codex/DSH), so it goes through `configure`
    /// rather than the generic per-server writer.
    private func toggleContextWeave(agent: String, url: URL, removing: Bool) {
        if !removing && !AppPaths.helperAvailable {
            feedback = MCPMatrixFeedback(text: AppLanguage.text("settings.mcp.helperMissing"), isError: true)
            return
        }
        do {
            _ = try AgentIntegration.configure(
                agent: agent,
                executable: removing ? nil : AppPaths.helperExecutable,
                home: url.deletingLastPathComponent()
            )
            reload()
            let format = AppLanguage.text(removing ? "settings.mcp.removed" : "settings.mcp.added")
            feedback = MCPMatrixFeedback(
                text: String(format: format, "contextweave", HandoffModel.agentName(agent)),
                isError: false
            )
        } catch {
            reload()
            feedback = MCPMatrixFeedback(text: error.localizedDescription, isError: true)
        }
    }
}

private struct MCPMatrixFeedback {
    let text: String
    let isError: Bool
}
