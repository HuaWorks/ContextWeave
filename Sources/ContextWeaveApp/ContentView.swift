import SwiftUI
import AppKit
import Combine
import ContextWeaveCore

struct ContentView: View {
    @EnvironmentObject private var model: HandoffModel
    @EnvironmentObject private var settings: SettingsStore
    @State private var selected: SessionID?
    @State private var collapsedProjects: Set<String> = []
    @State private var expandedSessionProjects: Set<String> = []
    private let sessionPreviewLimit = 3
    @State private var session: Session?
    @State private var sessionStart = 0
    @State private var sessionLoadGeneration = UUID()
    @State private var loadingEarlier = false
    @State private var copied = false
    @State private var copyFeedback = UUID()
    @State private var agentFilter: String?
    @State private var scrollTarget: SessionID?
    @State private var isAtBottom = true
    @State private var archivedAgentFilter: String?
    @State private var archivedPreview: SessionSummary?
    @State private var selectedTab: MainTab = .sessions
    @State private var sideTool: SideTool?
    @State private var showingSettings = false
    private static let transcriptBottomID = "transcript-bottom"
    private static let transcriptTopID = "transcript-top"
    @AppStorage("contextweave.agentRailShowsNames") private var showsAgentNames = true

    private var filtered: [SessionSummary] {
        model.sessions.filter { item in
            settings.settings.agentEnabled(item.source.id.agent)
                && (agentFilter == nil || item.source.id.agent == agentFilter)
        }
    }

    private var visibleAgents: [String] {
        let installed = AgentAppCatalog.installedIDs()
        return HandoffService.supportedAgents.filter {
            installed.contains($0) && settings.settings.agentShown($0)
        }
    }

    private struct ProjectGroup: Identifiable {
        let id: String
        let label: String
        let sessions: [SessionSummary]
    }
    private var projectGroups: [ProjectGroup] {
        var buckets = Dictionary(grouping: filtered.filter { !isIndependentChat($0) }, by: groupKey)
        var labels: [String: String] = [:]
        if agentFilter == "codex" {
            for (id, name) in model.codexProjects.names {
                let key = "codex-project/" + id
                labels[key] = name
                if buckets[key] == nil { buckets[key] = [] }
            }
        }
        return buckets.map { key, sessions in
            let ordered = sessions.sorted { lhs, rhs in
                if lhs.lastActivity != rhs.lastActivity { return lhs.lastActivity > rhs.lastActivity }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            return ProjectGroup(id: key, label: labels[key] ?? ordered.first.map { projectLabel(for: $0) } ?? key, sessions: ordered)
        }
        .sorted { lhs, rhs in
            let left = lhs.sessions.map(\.lastActivity).max() ?? 0
            let right = rhs.sessions.map(\.lastActivity).max() ?? 0
            if left != right { return left > right }
            return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
        }
    }
    private struct ProjectChoice: Identifiable {
        let id: String
        let label: String
    }
    private var projectChoices: [ProjectChoice] {
        let grouped = Dictionary(grouping: model.workspaces, by: \.projectID)
        let names = grouped.mapValues { bindings in
            bindings.map { URL(fileURLWithPath: $0.path).lastPathComponent }.sorted().first ?? "Project"
        }
        let counts = Dictionary(grouping: names.values, by: { $0 }).mapValues(\.count)
        return names.map { id, name in
            ProjectChoice(id: id, label: (counts[name] ?? 0) > 1 ? "\(name) · \(id.prefix(8))" : name)
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
    private func noteCopied() {
        copied = true
        let token = UUID()
        copyFeedback = token
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copyFeedback == token { copied = false }
        }
    }

    private func sessionTitle(_ session: Session) -> String {
        model.sessions.first { $0.id == session.source.id }?.title ?? session.source.id.externalID
    }

    private func projectLabel(_ id: String?) -> String {
        guard let id, let label = projectChoices.first(where: { $0.id == id })?.label else { return AppLanguage.text("handoff.noProject") }
        return label
    }
    private func projectLabel(for item: SessionSummary) -> String {
        if let id = item.stableProjectID, let label = projectChoices.first(where: { $0.id == id })?.label { return label }
        if let path = item.projectID, !path.isEmpty { return URL(fileURLWithPath: path).lastPathComponent }
        return AppLanguage.text("handoff.noProject")
    }

    var body: some View {
        HStack(spacing: 0) {
            AppRail(
                selectedTab: $selectedTab,
                sideTool: $sideTool,
                settingsPresented: showingSettings,
                onOpenSettings: { showingSettings = true }
            )
                // Rebuild cached accessibility labels and help text when the language changes.
                .id(settings.settings.language)
            content
        }
        .background(Weave.canvas)
        .tint(Weave.thread)
        .foregroundStyle(Weave.ink)
        .onAppear {
            WindowSizing.applyDefaultIfNeeded()
            if let request = model.sessionFocus { reveal(request.id) }
        }
        .onChange(of: model.sessionFocus) { request in
            guard let request else { return }
            reveal(request.id)
        }
        .onChange(of: model.revision) { _ in
            guard let selected, !model.sessions.contains(where: { $0.id == selected }) else { return }
            self.selected = nil
            session = nil
            sessionStart = 0
            loadingEarlier = false
            sessionLoadGeneration = UUID()
        }
        .sheet(isPresented: $showingSettings) {
            SettingsSheet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .contextWeaveOpenSettings)) { _ in
            showingSettings = true
        }
    }

    @ViewBuilder private var content: some View {
        if let sideTool {
            switch sideTool {
            case .models: ModelConfigurationPage()
            case .agents: AgentConfigurationPage()
            case .mcp: MCPManagementPage()
            case .skills: SkillsManagementPage()
            }
        } else {
            switch selectedTab {
            case .sessions: sessionsPage
            case .usage: UsagePage()
            case .archived: archivedPage
            }
        }
    }

    private var sessionsPage: some View {
        VStack(spacing: 0) {
            HSplitView {
                sessionList
                transcript
            }
        }
        .task { model.start() }
        .onChange(of: model.revision) { _ in
            Task {
                guard let selected, session?.source.id == selected, !loadingEarlier else { return }
                let generation = UUID()
                sessionLoadGeneration = generation
                let page = await model.load(selected)
                guard self.selected == selected, sessionLoadGeneration == generation, let page else { return }
                if let current = session, current.source.id == selected,
                   page.start <= sessionStart + current.messages.count {
                    let newIDs = Set(page.session.messages.map(\.id))
                    let earlier = current.messages.filter { !newIDs.contains($0.id) }
                    session = Session(source: page.session.source, projectID: page.session.projectID, messages: earlier + page.session.messages, stableProjectID: page.session.stableProjectID, runState: page.session.runState)
                    sessionStart = min(sessionStart, page.start)
                } else {
                    session = page.session
                    sessionStart = page.start
                }
            }
        }
        .task(id: selected) {
            copied = false
            session = nil
            sessionStart = 0
            loadingEarlier = false
            isAtBottom = true
            let generation = UUID()
            sessionLoadGeneration = generation
            if let selected {
                let page = await model.load(selected)
                guard self.selected == selected, sessionLoadGeneration == generation, let page else { return }
                session = page.session
                sessionStart = page.start
            }
        }
        .onChange(of: agentFilter) { _ in
            if let selected, !filtered.contains(where: { $0.id == selected }) { self.selected = nil }
        }
        .onChange(of: settings.settings.disabledAgents) { _ in reconcileAgentFilters() }
        .onChange(of: settings.settings.hiddenAgents) { _ in reconcileAgentFilters() }
    }

    private func reconcileAgentFilters() {
        if let agentFilter, !visibleAgents.contains(agentFilter) { self.agentFilter = nil }
        if let archivedAgentFilter, !visibleAgents.contains(archivedAgentFilter) { self.archivedAgentFilter = nil }
        if let selected, !filtered.contains(where: { $0.id == selected }) { self.selected = nil }
    }

    private var archivedFiltered: [SessionSummary] {
        model.archivedSessions
            .filter { settings.settings.agentEnabled($0.source.id.agent) }
            .filter { archivedAgentFilter == nil || $0.source.id.agent == archivedAgentFilter }
            .sorted {
                let left = $0.archivedAt ?? 0, right = $1.archivedAt ?? 0
                if left != right { return left > right }
                return $0.lastActivity > $1.lastActivity
            }
    }

    private var archivedPage: some View {
        VStack(spacing: 0) {
            archivedHeader
            Divider().overlay(Weave.line)
            ScrollView {
                if archivedFiltered.isEmpty {
                    archivedEmpty
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 14)],
                        alignment: .leading,
                        spacing: 14
                    ) {
                        ForEach(archivedFiltered) { item in
                            Button {
                                archivedPreview = item
                            } label: {
                                ArchivedSessionCard(item: item, project: projectLabel(item.stableProjectID))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 1180)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Weave.canvas)
        .task { model.start() }
        .sheet(item: $archivedPreview) { summary in
            ArchivedPreviewSheet(summary: summary)
                .environmentObject(model)
        }
        .onChange(of: model.archivedSessions.map(\.id)) { _ in
            if let preview = archivedPreview, !model.archivedSessions.contains(where: { $0.id == preview.id }) {
                archivedPreview = nil
            }
        }
    }

    private var archivedHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Weave.thread.opacity(0.12))
                    Image(systemName: "archivebox")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Weave.thread)
                }
                .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(AppLanguage.text("tab.archived"))
                        .font(.system(size: 22, weight: .semibold))
                    Text(AppLanguage.text("archive.subtitle"))
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 620, alignment: .leading)
                }
                Spacer(minLength: 8)
                Text(String(format: AppLanguage.text("archive.count"), archivedFiltered.count))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Weave.muted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Weave.card))
                if model.isManualScanning {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task { await model.refresh(manual: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Weave.muted)
                    .help(Text(AppLanguage.text("handoff.refresh")))
                }
            }
            HStack(spacing: 8) {
                archivedChip(nil, label: AppLanguage.text("handoff.agent.rail.all"))
                ForEach(visibleAgents, id: \.self) { agent in
                    archivedChip(agent, label: HandoffModel.agentName(agent))
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
    }

    private func archivedChip(_ agent: String?, label: String) -> some View {
        let selected = archivedAgentFilter == agent
        let tint = agent.map { Weave.agent($0) } ?? Weave.thread
        return Button {
            archivedAgentFilter = agent
        } label: {
            HStack(spacing: 5) {
                if let agent {
                    AgentMark(agent: agent, size: 14)
                } else {
                    Image(systemName: "circle.grid.2x2")
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(label)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(selected ? tint : Weave.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(selected ? tint.opacity(0.14) : Weave.card))
            .overlay(Capsule().strokeBorder(selected ? tint.opacity(0.45) : Weave.line))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var archivedEmpty: some View {
        VStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Weave.muted)
            Text(AppLanguage.text("archive.emptyTitle"))
                .font(.title3.weight(.semibold))
            Text(AppLanguage.text("archive.emptyBody"))
                .font(.callout)
                .foregroundStyle(Weave.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 110)
        .padding(.bottom, 40)
    }

    private var sessionList: some View {
        HStack(spacing: 0) {
            ProjectAgentRail(agentFilter: $agentFilter)
            projectList
        }
        .frame(
            minWidth: showsAgentNames ? 468 : 340,
            idealWidth: showsAgentNames ? 488 : 360,
            maxWidth: showsAgentNames ? 488 : 360
        )
        .animation(.easeInOut(duration: 0.16), value: showsAgentNames)
        .background(Weave.sidebar)
    }

    private func isIndependentChat(_ item: SessionSummary) -> Bool {
        guard agentFilter == "codex", item.source.id.agent == "codex" else { return false }
        let thread = item.source.id.externalID
        if let project = model.codexProjects.memberships[thread], model.codexProjects.names[project] != nil { return false }
        return model.codexProjects.projectlessThreads.contains(thread)
    }

    private func sessionButton(_ item: SessionSummary) -> some View {
        Button { selected = item.id } label: {
            SessionCard(item: item, active: selected == item.id)
        }
        .buttonStyle(.plain)
        .id(item.id)
        .accessibilityAddTraits(selected == item.id ? .isSelected : [])
    }

    private func groupKey(_ item: SessionSummary) -> String {
        if agentFilter == "codex", let id = model.codexProjects.memberships[item.source.id.externalID],
           model.codexProjects.names[id] != nil { return "codex-project/" + id }
        if let id = item.stableProjectID, !id.isEmpty { return id }
        if let path = item.projectID, !path.isEmpty { return path }
        return ""
    }

    private func reveal(_ id: SessionID) {
        selectedTab = .sessions
        if agentFilter != nil, agentFilter != id.agent { agentFilter = nil }
        if let item = model.sessions.first(where: { $0.id == id }) {
            let group = groupKey(item)
            collapsedProjects.remove(group)
            let rank = model.sessions
                .filter { groupKey($0) == group }
                .sorted { $0.lastActivity > $1.lastActivity }
                .firstIndex { $0.id == id } ?? 0
            if rank >= sessionPreviewLimit { expandedSessionProjects.insert(group) }
        }
        selected = id
        scrollTarget = id
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.title == "ContextWeave" && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }

    private var projectList: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                let independentChats = filtered.filter(isIndependentChat)
                if projectGroups.isEmpty && independentChats.isEmpty {
                    Text(AppLanguage.text("handoff.hint"))
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.top, 12)
                }
                ForEach(projectGroups) { group in
                    let expanded = !collapsedProjects.contains(group.id)
                    VStack(alignment: .leading, spacing: 8) {
                        ProjectSectionHeader(label: group.label, count: group.sessions.count, expanded: expanded) {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                if expanded { collapsedProjects.insert(group.id) } else { collapsedProjects.remove(group.id) }
                            }
                        }
                        if expanded {
                            let showAll = expandedSessionProjects.contains(group.id)
                            let visible = showAll ? group.sessions : Array(group.sessions.prefix(sessionPreviewLimit))
                            ForEach(visible) { item in
                                sessionButton(item)
                            }
                            if group.sessions.count > sessionPreviewLimit {
                                SessionOverflowButton(
                                    expanded: showAll,
                                    hiddenCount: group.sessions.count - sessionPreviewLimit
                                ) {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        if showAll { expandedSessionProjects.remove(group.id) } else { expandedSessionProjects.insert(group.id) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Weave.card.opacity(0.28))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Weave.line, lineWidth: 1)
                    )
                }
                ForEach(independentChats) { item in sessionButton(item) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
        }
        .onChange(of: scrollTarget) { id in
            guard let id else { return }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let session {
                transcriptBar(session)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if sessionStart > 0 {
                                Color.clear
                                    .frame(height: 1)
                                    .id(Self.transcriptTopID)
                                    .onAppear { autoLoadEarlier(session) }
                                Button(AppLanguage.text("handoff.earlier")) {
                                    Task { await loadEarlier(session.source.id) }
                                }
                                .disabled(loadingEarlier)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                            }
                            ForEach(TranscriptBuilder.entries(from: session.messages)) { entry in
                                switch entry {
                                case .message(let message):
                                    MessageCard(message: message, agent: session.source.id.agent)
                                case .tool(let activity):
                                    ToolCallCard(
                                        activity: activity,
                                        sessionActive: session.runState == .running || session.runState == .awaitingApproval
                                    )
                                }
                            }
                            Color.clear
                                .frame(height: 1)
                                .id(Self.transcriptBottomID)
                                .onAppear { isAtBottom = true }
                                .onDisappear { isAtBottom = false }
                        }
                        .padding(22)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .id(selected)
                    .onAppear {
                        isAtBottom = true
                        initialScrollToBottom(proxy)
                    }
                    .onChange(of: session.messages.last?.id) { _ in
                        if isAtBottom { scrollToTranscriptBottom(proxy) }
                    }
                    .onChange(of: session.messages.count) { _ in
                        if isAtBottom { scrollToTranscriptBottom(proxy) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !isAtBottom {
                            Button {
                                isAtBottom = true
                                scrollToTranscriptBottom(proxy)
                            } label: {
                                Label(AppLanguage.text("handoff.jumpToLatest"), systemImage: "arrow.down")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(Weave.card))
                                    .overlay(Capsule().strokeBorder(Weave.line))
                            }
                            .buttonStyle(.plain)
                            .padding(14)
                            .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.15), value: isAtBottom)
                }
            } else {
                emptyTranscript
            }
        }
        .frame(minWidth: 560, idealWidth: 820, maxWidth: .infinity, maxHeight: .infinity)
        .background(Weave.canvas)
    }

    private func autoLoadEarlier(_ session: Session) {
        guard !isAtBottom, sessionStart > 0, !loadingEarlier else { return }
        Task { await loadEarlier(session.source.id) }
    }

    private func initialScrollToBottom(_ proxy: ScrollViewProxy) {
        Task { @MainActor in
            for delay in [0, 80, 250, 600] {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                proxy.scrollTo(Self.transcriptBottomID, anchor: .bottom)
            }
        }
    }

    private func scrollToTranscriptBottom(_ proxy: ScrollViewProxy, animated: Bool = true, delay: Int = 30) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(delay))
            if animated {
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(Self.transcriptBottomID, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(Self.transcriptBottomID, anchor: .bottom)
            }
        }
    }

    private func loadEarlier(_ id: SessionID) async {
        guard sessionStart > 0, !loadingEarlier else { return }
        loadingEarlier = true
        defer { loadingEarlier = false }
        let before = sessionStart
        let generation = sessionLoadGeneration
        guard let page = await model.load(id, before: before), selected == id,
              generation == sessionLoadGeneration, let current = session, current.source.id == id,
              sessionStart == before else { return }
        session = Session(source: current.source, projectID: current.projectID, messages: page.session.messages + current.messages, stableProjectID: current.stableProjectID, runState: current.runState)
        sessionStart = page.start
    }

    private func transcriptBar(_ session: Session) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                AgentPill(agent: session.source.id.agent)
                if let state = model.sessions.first(where: { $0.id == session.source.id })?.runState {
                    RunBadge(state: state)
                }
                Text(sessionTitle(session))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Weave.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(projectLabel(session.stableProjectID))
                    .font(.caption)
                    .foregroundStyle(Weave.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 10) {
                SessionIdentityText(id: session.source.id.externalID)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    guard let projectID = session.stableProjectID else { return }
                    let id = session.source.id
                    Task {
                        if let context = await model.continuationText(project: projectID, session: id) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(context, forType: .string)
                            noteCopied()
                        }
                    }
                } label: {
                    Label(copied ? AppLanguage.text("handoff.copied") : AppLanguage.text("handoff.copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .fixedSize()
                .disabled(session.stableProjectID == nil || !model.workspaces.contains(where: { $0.projectID == session.stableProjectID }))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Weave.card.opacity(0.55))
        .overlay(alignment: .bottom) { Rectangle().fill(Weave.line).frame(height: 1) }
    }

    private var emptyTranscript: some View {
        EmptyHandoff()
    }

}

private struct EmptyHandoff: View {
    @EnvironmentObject private var settings: SettingsStore

    private var agents: [String] {
        let installed = AgentAppCatalog.installedIDs()
        return HandoffService.supportedAgents.filter {
            installed.contains($0) && settings.settings.agentShown($0)
        }
    }

    var body: some View {
        VStack(spacing: 28) {
            if !agents.isEmpty {
            ZStack {
                Capsule()
                    .fill(Weave.thread.opacity(0.55))
                    .frame(width: 280, height: 1.5)
                HStack(spacing: 32) {
                    ForEach(agents, id: \.self) { agent in
                        AgentMark(agent: agent, size: 44)
                            .padding(5)
                            .background(Circle().fill(Weave.canvas))
                            .overlay(Circle().strokeBorder(Weave.line, lineWidth: 1))
                    }
                }
            }
            }
            Text(AppLanguage.text("welcome.tagline"))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Weave.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -12)
    }
}

private struct ProjectSectionHeader: View {
    let label: String
    let count: Int
    let expanded: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Weave.muted)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 14)
                Text(label)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Weave.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Weave.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Weave.canvas.opacity(0.72)))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering ? Weave.card.opacity(0.75) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(count)"))
        .accessibilityAddTraits(expanded ? .isSelected : AccessibilityTraits())
    }
}

private struct SessionOverflowButton: View {
    let expanded: Bool
    let hiddenCount: Int
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                Text(expanded
                    ? AppLanguage.text("handoff.sessions.less")
                    : AppLanguage.text("handoff.sessions.more"))
                    .lineLimit(1)
                if !expanded {
                    Text("\(hiddenCount)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(Weave.thread)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Weave.thread.opacity(hovering ? 0.22 : 0.14)))
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hovering ? Weave.thread : Weave.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(hovering ? Weave.thread.opacity(0.12) : Weave.canvas.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(hovering ? Weave.thread.opacity(0.5) : Weave.line, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct RunBadge: View {
    let state: SessionRunState

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private var title: String {
        switch state {
        case .running: AppLanguage.text("handoff.run.running")
        case .awaitingApproval: AppLanguage.text("handoff.run.approval")
        case .finished, .aborted: AppLanguage.text("handoff.run.ended")
        }
    }

    private var color: Color {
        switch state {
        case .running: Weave.thread
        case .awaitingApproval: Weave.harness
        case .finished, .aborted: Weave.muted
        }
    }
}

private struct SessionIdentityText: View {
    let id: String

    var body: some View {
        Text(id)
            .font(.caption2.monospaced())
            .foregroundStyle(Weave.muted)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(id)
            .accessibilityLabel(Text(AppLanguage.text("handoff.session.id")))
            .accessibilityValue(Text(id))
    }
}

private struct SessionCard: View {
    let item: SessionSummary
    let active: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 14, weight: .medium))
                        .lineSpacing(2)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SessionIdentityText(id: item.source.id.externalID)
                }
                if item.lastActivity > 0 {
                    Text(Self.relative(item.lastActivity))
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            HStack(spacing: 8) {
                AgentPill(agent: item.source.id.agent)
                Spacer(minLength: 8)
                Text("\(item.messageCount)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Weave.agent(item.source.id.agent))
                    .fixedSize()
                if let state = item.runState {
                    RunBadge(state: state)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(active ? Weave.card : Weave.canvas.opacity(0.55))
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Weave.agent(item.source.id.agent).opacity(active ? 1 : 0.45))
                .frame(width: 3)
                .padding(.vertical, 12)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(active ? Weave.agent(item.source.id.agent).opacity(0.75) : Weave.line, lineWidth: active ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private static func relative(_ milliseconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000).formatted(.relative(presentation: .named))
    }
}

struct AgentPill: View {
    let agent: String
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            AgentMark(agent: agent, size: compact ? 14 : 16)
            Text(HandoffModel.agentName(agent))
                .lineLimit(1)
        }
        .font((compact ? Font.caption2 : Font.caption).weight(.semibold))
        .foregroundStyle(Weave.agent(agent))
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 3)
        .background(Capsule().fill(Weave.agent(agent).opacity(0.14)))
    }
}

private struct AppMark: View {
    var size: CGFloat = 26

    var body: some View {
        icon
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var icon: Image {
        if let url = Bundle.appResources.url(forResource: "AppIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
        } else {
            Image(nsImage: NSApplication.shared.applicationIconImage ?? NSImage())
        }
    }
}


private struct AppRail: View {
    @Binding var selectedTab: MainTab
    @Binding var sideTool: SideTool?
    let settingsPresented: Bool
    let onOpenSettings: () -> Void
    @State private var isHoveringSettings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Weave.card)
                    AppMark(size: 24)
                }
                .frame(width: 36, height: 36)
                .overlay(Circle().strokeBorder(Weave.line))
                Text("ContextWeave")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            Rectangle()
                .fill(Weave.line)
                .frame(height: 1)
                .padding(.horizontal, 12)
                .padding(.top, 12)
            VStack(spacing: 4) {
                ForEach(MainTab.allCases) { tab in
                    AppTabButton(tab: tab, selected: sideTool == nil && selectedTab == tab) {
                        sideTool = nil
                        selectedTab = tab
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            Spacer(minLength: 0)
            VStack(spacing: 4) {
                ForEach([SideTool.models, .agents, .skills, .mcp]) { tool in
                    RailIconButton(symbol: tool.icon, title: tool.title, selected: sideTool == tool) {
                        sideTool = sideTool == tool ? nil : tool
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            Button(action: onOpenSettings) { settingsLabel }
            .buttonStyle(.plain)
            .onHover { isHoveringSettings = $0 }
            .help(Text(AppLanguage.text("settings.open")))
            .accessibilityLabel(Text(AppLanguage.text("settings.open")))
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .frame(width: 160)
        .frame(maxHeight: .infinity)
        .background(Weave.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(Weave.line).frame(width: 1) }
    }

    private var settingsLabel: some View {
        RailItemLabel(
            symbol: "gearshape",
            title: AppLanguage.text("rail.settings"),
            selected: settingsPresented,
            hovering: isHoveringSettings
        )
    }
}

private struct ProjectAgentRail: View {
    @Binding var agentFilter: String?
    @EnvironmentObject private var model: HandoffModel
    @EnvironmentObject private var settings: SettingsStore
    @AppStorage("contextweave.agentRailShowsNames") private var showsNames = true
    @State private var isHoveringRefresh = false
    @State private var isHoveringCollapse = false
    @State private var quotas: [String: String] = [:]

    private var visibleAgents: [String] {
        let installed = AgentAppCatalog.installedIDs()
        return HandoffService.supportedAgents.filter {
            installed.contains($0) && settings.settings.agentShown($0)
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            AgentRailButton(
                symbol: "circle.grid.2x2",
                name: AppLanguage.text("handoff.agent.rail.all"),
                compact: !showsNames,
                tint: Weave.thread,
                selected: agentFilter == nil,
                help: AppLanguage.text("handoff.agent.all")
            ) { agentFilter = nil }
            ForEach(visibleAgents, id: \.self) { agent in
                agentButton(agent, HandoffModel.agentName(agent), Weave.agent(agent))
            }
            Spacer(minLength: 0)
            Rectangle()
                .fill(Weave.line)
                .frame(height: 1)
                .padding(.horizontal, showsNames ? 2 : 6)
                .padding(.bottom, 6)
            refreshAction
            collapseAction
        }
        .padding(.horizontal, showsNames ? 8 : 6)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(width: showsNames ? 176 : 48)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .trailing) { Rectangle().fill(Weave.line).frame(width: 1) }
        .task { await loadQuotas() }
    }

    private func agentButton(_ agent: String, _ name: String, _ tint: Color) -> some View {
        AgentRailButton(
            agent: agent,
            name: name,
            quota: showsNames ? quotas[agent] : nil,
            compact: !showsNames,
            tint: tint,
            selected: agentFilter == agent,
            help: quotas[agent].map { "\(name) · \($0)" } ?? name
        ) { agentFilter = agent }
    }

    private func loadQuotas() async {
        let installed = AgentAppCatalog.installedIDs()
        if installed.contains("claude"), settings.settings.agentShown("claude"), claudeLoginCanQuery() {
            await loadQuota("claude") { try await AccountQuotaService.claude() }
        }
        if installed.contains("codex"), settings.settings.agentShown("codex") {
            await loadQuota("codex") { try await AccountQuotaService.codex(home: AppPaths.codexHome) }
        }
        if installed.contains("antigravity"), settings.settings.agentShown("antigravity"),
           let path = AgentAppCatalog.snapshot().first(where: { $0.agent == "antigravity" })?.path,
           !path.hasSuffix(".app") {
            let config = try? Data(contentsOf: AppPaths.antigravityConfigHome.appendingPathComponent("config.json"))
            await loadQuota("antigravity") { try await OfficialQuota.antigravity(executable: path, config: config) }
        }
    }

    private func claudeLoginCanQuery() -> Bool {
        let paths = ClaudePaths()
        let config = try? Data(contentsOf: paths.configuration)
        let settings = try? Data(contentsOf: paths.directory.appendingPathComponent("settings.json"))
        return LocalAccountCatalog.claude(config: config, settings: settings, environment: ProcessInfo.processInfo.environment).canQuery
    }

    private func loadQuota(_ agent: String, _ query: () async throws -> AccountQuota) async {
        guard let quota = try? await query() else { return }
        quotas[agent] = QuotaCaption.text(quota)
    }

    private var refreshAction: some View {
        Button {
            Task { await model.refresh(manual: true) }
        } label: {
            HStack(spacing: 6) {
                if model.isManualScanning {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 16, height: 16)
                }
                if showsNames {
                    Text(AppLanguage.text("handoff.refresh"))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(model.isManualScanning ? Weave.muted : (isHoveringRefresh ? Weave.thread : Weave.ink))
            .padding(.horizontal, showsNames ? 7 : 0)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: showsNames ? .leading : .center)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHoveringRefresh && !model.isManualScanning ? Weave.card : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHoveringRefresh = $0 }
        .disabled(model.isManualScanning)
        .help(Text(AppLanguage.text("handoff.refresh")))
        .accessibilityLabel(Text(AppLanguage.text("handoff.refresh")))
    }

    private var collapseAction: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { showsNames.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: showsNames ? "chevron.left" : "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 16, height: 16)
                if showsNames {
                    Text(AppLanguage.text("handoff.agent.rail.collapse"))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(isHoveringCollapse ? Weave.thread : Weave.muted)
            .padding(.horizontal, showsNames ? 7 : 0)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: showsNames ? .leading : .center)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHoveringCollapse ? Weave.card : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHoveringCollapse = $0 }
        .help(Text(AppLanguage.text(showsNames ? "handoff.agent.rail.collapse" : "handoff.agent.rail.expand")))
        .accessibilityLabel(Text(AppLanguage.text(showsNames ? "handoff.agent.rail.collapse" : "handoff.agent.rail.expand")))
    }
}

private struct AgentRailButton: View {
    var symbol: String? = nil
    var agent: String? = nil
    let name: String
    var quota: String? = nil
    var compact = false
    let tint: Color
    let selected: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                mark
                if !compact {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        if let quota {
                            Text(quota)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(selected ? tint : Weave.ink)
            .padding(.horizontal, compact ? 0 : 7)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(background))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Text(help))
        .accessibilityLabel(Text(help))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var mark: some View {
        if let agent {
            AgentMark(agent: agent, size: 18)
        } else if let symbol {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 16, height: 16)
        }
    }

    private var background: Color {
        if selected { return tint.opacity(0.16) }
        return hovering ? Weave.card.opacity(0.95) : Weave.card
    }

    private var border: Color {
        if selected { return tint.opacity(0.55) }
        return hovering ? Weave.muted.opacity(0.35) : Weave.line
    }
}

private struct RailIconButton: View {
    let symbol: String
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            RailItemLabel(symbol: symbol, title: title, selected: selected, hovering: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Text(title))
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct RailItemLabel: View {
    let symbol: String
    let title: String
    let selected: Bool
    let hovering: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 20)
            Text(title)
                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(selected ? Weave.thread : (hovering ? Weave.ink : Weave.muted))
        .padding(.horizontal, 10)
        .frame(height: 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Weave.thread.opacity(0.16) : (hovering ? Weave.card : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? Weave.thread.opacity(0.55) : (hovering ? Weave.line : Color.clear), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct AppTabButton: View {
    let tab: MainTab
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            RailItemLabel(symbol: tab.icon, title: tab.title, selected: selected, hovering: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Text(tab.title))
        .accessibilityLabel(Text(tab.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
