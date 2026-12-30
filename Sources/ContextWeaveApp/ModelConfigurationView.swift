import SwiftUI
import ContextWeaveCore

struct ModelConfigurationPage: View {
    @EnvironmentObject private var store: SettingsStore
    @State private var editingID: String?
    @State private var name = ""
    @State private var endpoints: [EndpointDraft] = [EndpointDraft(format: .anthropic, baseURL: "")]
    @State private var fetchGeneration = UUID()
    @State private var mappings: [ModelMapping] = []
    @State private var feedback: ModelConfigurationFeedback?
    @State private var fetchedModels: [String] = []
    @State private var fetching = false
    @State private var fetchNote: String?
    @State private var fetchFailed = false
    @State private var quotas: [String: ProviderQuotaState] = [:]
    @State private var quotaRequestGeneration: [String: Int] = [:]
    @State private var draftKind: ModelProviderKind = .custom
    @State private var draftOfficialAgent = "claude"
    @State private var pendingDeletion: ModelProvider?
    @State private var selectedPresetID = ""

    private var providers: [ModelProvider] { store.settings.modelProviders }
    private var editingIsNew: Bool {
        guard let editingID else { return false }
        return !providers.contains { $0.id == editingID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(AppLanguage.text("settings.models.title")).font(.title2.bold())
                HStack(spacing: 8) {
                    Button {
                        startNew()
                    } label: {
                        Label(AppLanguage.text("settings.models.add"), systemImage: "plus")
                    }
                    Button {
                        refreshQuotas(force: true)
                    } label: {
                        Label(AppLanguage.text("settings.models.refreshBalances"), systemImage: "arrow.clockwise")
                    }
                }
                if editingID != nil {
                    editor
                }
                if providers.isEmpty && editingID == nil {
                    notice(AppLanguage.text("settings.models.empty"))
                }
                LazyVGrid(columns: cardColumns, alignment: .leading, spacing: 14) {
                    ForEach(providers) { provider in
                        providerCard(provider)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: cardHeight)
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
        .task { refreshQuotas() }
        .alert(
            pendingDeletion?.kind == .official
                ? AppLanguage.text("settings.models.removeOfficialTitle")
                : AppLanguage.text("settings.models.deleteConfirmTitle"),
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { presented in if !presented { pendingDeletion = nil } }
            ),
            presenting: pendingDeletion
        ) { provider in
            Button(role: .destructive) {
                delete(provider)
                pendingDeletion = nil
            } label: {
                Text(AppLanguage.text(provider.kind == .official ? "settings.models.remove" : "settings.models.delete"))
            }
            Button(role: .cancel) {
                pendingDeletion = nil
            } label: {
                Text(AppLanguage.text("settings.models.cancel"))
            }
        } message: { provider in
            Text(String(
                format: AppLanguage.text(provider.kind == .official
                    ? "settings.models.removeOfficialConfirmMessage"
                    : "settings.models.deleteConfirmMessage"),
                provider.name
            ))
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AppLanguage.text(editingIsNew ? "settings.models.add" : "settings.models.edit"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Weave.muted)
            if editingIsNew {
                field(AppLanguage.text("settings.models.kind")) {
                    Picker("", selection: $draftKind) {
                        Text(AppLanguage.text("settings.models.kind.custom")).tag(ModelProviderKind.custom)
                        Text(AppLanguage.text("settings.models.kind.official")).tag(ModelProviderKind.official)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
            }
            if draftKind == .official && editingIsNew {
                field(AppLanguage.text("settings.models.officialAgent")) {
                    if availableOfficialAgents.isEmpty {
                        Text(AppLanguage.text("settings.models.officialNone"))
                            .font(.caption)
                            .foregroundStyle(Weave.muted)
                    } else {
                        Picker("", selection: $draftOfficialAgent) {
                            ForEach(availableOfficialAgents, id: \.self) { agent in
                                Text(HandoffModel.agentName(agent)).tag(agent)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
            } else {
                customFields
            }
            HStack(spacing: 8) {
                Button(AppLanguage.text("settings.models.save")) { save() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button(AppLanguage.text("settings.models.cancel")) { closeEditor() }
                    .controlSize(.small)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
    }

    @ViewBuilder
    private var customFields: some View {
        Group {
            if editingIsNew {
                field(AppLanguage.text("settings.models.preset")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("", selection: $selectedPresetID) {
                            Text(AppLanguage.text("settings.models.preset.custom")).tag("")
                            ForEach(ModelProviderPresets.all) { preset in
                                Text(preset.name).tag(preset.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .onChange(of: selectedPresetID) { id in
                            applyPreset(id)
                        }
                        Text(AppLanguage.text("settings.models.preset.hint"))
                            .font(.caption2)
                            .foregroundStyle(Weave.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            field(AppLanguage.text("settings.models.name")) {
                TextField(AppLanguage.text("settings.models.namePlaceholder"), text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            field(AppLanguage.text("settings.models.endpoints")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(AppLanguage.text("settings.models.endpoints.hint"))
                        .font(.caption2)
                        .foregroundStyle(Weave.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(endpoints.enumerated()), id: \.element.id) { index, draft in
                        HStack(spacing: 6) {
                            Picker("", selection: endpointFormatBinding(index)) {
                                ForEach(ModelProviderFormat.allCases, id: \.self) { format in
                                    Text(formatTitle(format)).tag(format)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 190)
                            TextField("https://api.example.com", text: endpointURLBinding(index))
                                .textFieldStyle(.roundedBorder)
                            Button {
                                removeEndpoint(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .disabled(endpoints.count <= 1)
                            .help(Text(AppLanguage.text("settings.models.endpoint.remove")))
                        }
                        SecureField(AppLanguage.text(draft.saved ? "settings.models.keySaved" : "settings.models.keyMissing"),
                                    text: keyBinding(for: draft.id))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(Text(AppLanguage.text("settings.models.apiKey")))
                    }
                    Button {
                        addEndpoint()
                    } label: {
                        Label(AppLanguage.text("settings.models.endpoint.add"), systemImage: "plus")
                    }
                    .controlSize(.small)
                    .disabled(availableEndpointFormats.isEmpty)
                }
            }
            field(AppLanguage.text("settings.models.mappings")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(AppLanguage.text("settings.models.mappings.hint"))
                        .font(.caption2)
                        .foregroundStyle(Weave.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(mappings.enumerated()), id: \.offset) { index, _ in
                        HStack(spacing: 6) {
                            TextField(AppLanguage.text("settings.models.mappings.from"), text: binding(index, \.from))
                                .textFieldStyle(.roundedBorder)
                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(Weave.muted)
                            TextField(AppLanguage.text("settings.models.mappings.to"), text: binding(index, \.to))
                                .textFieldStyle(.roundedBorder)
                            Button {
                                mappings.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help(Text(AppLanguage.text("settings.models.delete")))
                        }
                    }
                    Button {
                        mappings.append(ModelMapping())
                    } label: {
                        Label(AppLanguage.text("settings.models.mappings.add"), systemImage: "plus")
                    }
                    .controlSize(.small)
                }
            }
            field(AppLanguage.text("settings.models.availableModels")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            fetchModels()
                        } label: {
                            Label(AppLanguage.text(fetching ? "settings.models.fetching" : "settings.models.fetch"), systemImage: "arrow.down.circle")
                        }
                        .controlSize(.small)
                        .disabled(fetching)
                        if let fetchNote {
                            Text(fetchNote)
                                .font(.caption2)
                                .foregroundStyle(fetchFailed ? Color.red : Weave.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !fetchedModels.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], alignment: .leading, spacing: 6) {
                            ForEach(fetchedModels, id: \.self) { model in
                                modelChip(model)
                            }
                        }
                    }
                }
            }
        }
    }

    private var cardColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 330, maximum: 470), spacing: 14, alignment: .top)]
    }

    /// Every card gets the same fixed height, sized for the tallest quota panel
    /// (one tile row is 88 pt plus 8 pt spacing), so the grid never shows
    /// ragged, unevenly sized cards.
    private var cardHeight: CGFloat {
        let rows = max(1, providers.map { ProviderQuotaPanel.visibleLines(quotas[$0.id]?.quota).count }.max() ?? 1)
        return 200 + CGFloat(rows - 1) * 96
    }

    @ViewBuilder
    private func providerIcon(_ provider: ModelProvider) -> some View {
        if provider.kind == .official, let agent = provider.officialAgent {
            AgentMark(agent: agent, size: 30)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Weave.thread.opacity(0.14))
                Image(systemName: "server.rack")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Weave.thread)
            }
            .frame(width: 30, height: 30)
        }
    }

    private func kindBadge(_ kind: ModelProviderKind) -> some View {
        let isOfficial = kind == .official
        let accent = isOfficial ? Color.accentColor : Weave.muted
        return Text(AppLanguage.text(isOfficial ? "settings.provider.officialBadge" : "settings.provider.custom"))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(accent.opacity(0.10))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(accent.opacity(0.35)))
    }

    private func providerCard(_ provider: ModelProvider) -> some View {
        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                providerIcon(provider)
                HStack(spacing: 6) {
                    Text(provider.name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .help(provider.name)
                    kindBadge(provider.kind)
                }
                Spacer(minLength: 6)
                if provider.kind == .custom {
                    Button(AppLanguage.text("settings.models.edit")) { startEdit(provider) }
                        .controlSize(.small)
                }
                Button(AppLanguage.text("settings.models.delete"), role: .destructive) { pendingDeletion = provider }
                    .controlSize(.small)
            }
            ProviderQuotaPanel(state: quotas[provider.id]) {
                refreshQuota(provider.id, force: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: cardHeight, maxHeight: cardHeight, alignment: .topLeading)
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Weave.muted)
            content()
        }
    }

    private var officialAgentIDs: [String] {
        ["claude", "codex", "gemini", "grokbuild", "antigravity"]
    }

    /// Official accounts the user has not added yet; they are offered in the
    /// add-provider flow instead of being listed by default.
    private var availableOfficialAgents: [String] {
        officialAgentIDs.filter { agent in
            !providers.contains { $0.kind == .official && $0.officialAgent == agent }
        }
    }

    private var availableEndpointFormats: [ModelProviderFormat] {
        ModelProviderFormat.allCases.filter { format in
            !endpoints.contains { $0.format == format }
        }
    }

    private func invalidateFetch() {
        fetchGeneration = UUID()
        fetching = false
        fetchedModels = []
        fetchNote = nil
        fetchFailed = false
    }

    private func keyBinding(for id: UUID) -> Binding<String> {
        Binding(get: { endpoints.first { $0.id == id }?.key ?? "" }, set: { key in
            guard let index = endpoints.firstIndex(where: { $0.id == id }) else { return }
            invalidateFetch()
            endpoints[index].key = key
        })
    }

    private func endpointFormatBinding(_ index: Int) -> Binding<ModelProviderFormat> {
        Binding(
            get: { endpoints.indices.contains(index) ? endpoints[index].format : .anthropic },
            set: { value in
                guard endpoints.indices.contains(index) else { return }
                guard endpoints[index].format != value else { return }
                invalidateFetch()
                endpoints[index].clearCredential()
                endpoints[index].format = value
            }
        )
    }

    private func endpointURLBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { endpoints.indices.contains(index) ? endpoints[index].baseURL : "" },
            set: { value in
                guard endpoints.indices.contains(index) else { return }
                guard endpoints[index].baseURL != value else { return }
                invalidateFetch()
                endpoints[index].clearCredential()
                endpoints[index].baseURL = value
            }
        )
    }

    private func addEndpoint() {
        guard let format = availableEndpointFormats.first else { return }
        invalidateFetch()
        endpoints.append(EndpointDraft(format: format, baseURL: ""))
    }

    private func applyPreset(_ id: String) {
        guard let preset = ModelProviderPresets.preset(id: id) else { return }
        name = preset.name
        endpoints = preset.endpoints.isEmpty
            ? [EndpointDraft(format: .anthropic, baseURL: "")]
            : preset.endpoints.map { EndpointDraft(format: $0.format, baseURL: $0.baseURL) }
        mappings = preset.modelMappings
        invalidateFetch()
        if let suggestedKey = preset.suggestedKey {
            for index in endpoints.indices { endpoints[index].key = suggestedKey }
        }
    }

    private func removeEndpoint(at index: Int) {
        guard endpoints.count > 1, endpoints.indices.contains(index) else { return }
        invalidateFetch()
        endpoints.remove(at: index)
    }

    private func refreshQuotas(force: Bool = false) {
        for provider in providers {
            refreshQuota(provider.id, force: force)
        }
    }

    private func refreshQuota(_ id: String, force: Bool = false) {
        guard let provider = providers.first(where: { $0.id == id }) else { return }
        let generation = (quotaRequestGeneration[id] ?? 0) + 1
        quotaRequestGeneration[id] = generation
        if !force, let cached = ProviderQuotaLoader.cached(providerID: id) {
            // Fresh cached readout: paint it immediately, no spinner, no API call.
            quotas[id] = cached
            return
        }
        // Keep the previous readout on screen while the refresh is in flight.
        let previous = quotas[id]
        quotas[id] = ProviderQuotaState(
            loading: true,
            quota: previous?.quota,
            checkedAt: previous?.checkedAt,
            subtitle: previous?.subtitle
        )
        Task {
            let state = await ProviderQuotaLoader.load(provider: provider, force: force)
            guard quotaRequestGeneration[id] == generation else { return }
            quotas[id] = state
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

    private func formatTitle(_ format: ModelProviderFormat) -> String {
        switch format {
        case .anthropic: AppLanguage.text("settings.models.format.anthropic")
        case .openAIChat: AppLanguage.text("settings.models.format.openaiChat")
        case .openAIResponses: AppLanguage.text("settings.models.format.openaiResponses")
        case .geminiNative: AppLanguage.text("settings.models.format.geminiNative")
        }
    }

    private func binding(_ index: Int, _ keyPath: WritableKeyPath<ModelMapping, String>) -> Binding<String> {
        Binding(
            get: { mappings.indices.contains(index) ? mappings[index][keyPath: keyPath] : "" },
            set: { value in
                guard mappings.indices.contains(index) else { return }
                mappings[index][keyPath: keyPath] = value
            }
        )
    }

    private func modelChip(_ model: String) -> some View {
        let selected = mappings.contains { $0.trimmedTo == model }
        return Button {
            toggleModel(model)
        } label: {
            Text(model)
                .font(.caption)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.accentColor.opacity(0.5) : Weave.line))
        }
        .buttonStyle(.plain)
    }

    private func toggleModel(_ model: String) {
        if let index = mappings.firstIndex(where: { $0.trimmedTo == model }) {
            mappings.remove(at: index)
        } else if let emptyIndex = mappings.firstIndex(where: { $0.trimmedFrom.isEmpty && $0.trimmedTo.isEmpty }) {
            // Reuse an empty row the user just added instead of leaving it above
            // the selected model and making "first row wins" misleading.
            mappings[emptyIndex].to = model
        } else {
            mappings.append(ModelMapping(from: "", to: model))
        }
    }

    private func credentials(for id: String, validated: [ModelProviderEndpoint], changesOnly: Bool = false) throws -> [(ModelProviderEndpoint, String)] {
        let original = providers.first { $0.id == id && $0.kind == .custom }
        return try zip(validated, endpoints).compactMap { endpoint, draft in
            var key = draft.key.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty, draft.saved, let original, original.endpoints.contains(endpoint) {
                if changesOnly { return nil }
                key = try ModelProviderKeychain.load(provider: original, endpoint: endpoint) ?? ""
            }
            guard !key.isEmpty, !key.contains(where: { $0.isNewline }) else {
                throw CaptureError.invalid(AppLanguage.text("settings.models.endpointKeyRequired"))
            }
            return (endpoint, key)
        }
    }

    private func fetchModels() {
        guard let id = editingID else { return }
        let drafts: [(ModelProviderEndpoint, String)]
        do {
            drafts = try credentials(for: id, validated: validatedEndpoints())
        } catch {
            fetchNote = error.localizedDescription
            fetchFailed = true
            return
        }
        let generation = UUID()
        fetchGeneration = generation
        fetching = true
        fetchNote = nil
        fetchFailed = false
        Task {
            var merged: [String] = []
            var firstFailure: Error?
            for (draft, key) in drafts {
                guard generation == fetchGeneration else { return }
                do {
                    let list = try await ModelProviderModelList.fetch(
                        baseURL: draft.baseURL,
                        apiKey: key,
                        format: draft.format
                    )
                    for model in list where !merged.contains(model) {
                        merged.append(model)
                    }
                } catch {
                    if firstFailure == nil { firstFailure = error }
                }
            }
            guard generation == fetchGeneration else { return }
            fetching = false
            if !merged.isEmpty {
                fetchedModels = merged
                fetchFailed = false
                fetchNote = String(format: AppLanguage.text("settings.models.fetched"), merged.count)
            } else {
                fetchedModels = []
                fetchFailed = true
                let message = firstFailure?.localizedDescription ?? AppLanguage.text("settings.models.fetchFailedGeneric")
                fetchNote = String(format: AppLanguage.text("settings.models.fetchFailed"), message)
            }
        }
    }

    private func startNew() {
        editingID = UUID().uuidString
        draftKind = .custom
        draftOfficialAgent = availableOfficialAgents.first ?? "claude"
        name = ""
        selectedPresetID = ""
        endpoints = [EndpointDraft(format: .anthropic, baseURL: "")]
        invalidateFetch()
        mappings = []
        feedback = nil
        fetchedModels = []
        fetchNote = nil
        fetchFailed = false
    }

    private func startEdit(_ provider: ModelProvider) {
        editingID = provider.id
        draftKind = .custom
        selectedPresetID = ""
        name = provider.name
        endpoints = provider.endpoints.isEmpty
            ? [EndpointDraft(format: provider.format, baseURL: provider.baseURL)]
            : provider.endpoints.map { EndpointDraft(format: $0.format, baseURL: $0.baseURL) }
        invalidateFetch()
        mappings = provider.modelMappings
        do {
            for (index, endpoint) in provider.endpoints.enumerated() {
                endpoints[index].saved = try ModelProviderKeychain.contains(provider: provider, endpoint: endpoint)
            }
            feedback = nil
        } catch {
            feedback = ModelConfigurationFeedback(text: AppLanguage.text("settings.models.keyLocked"), isError: true)
        }
        fetchedModels = []
        fetchNote = nil
        fetchFailed = false
    }

    private func closeEditor() {
        editingID = nil
        draftKind = .custom
        selectedPresetID = ""
        invalidateFetch()
        endpoints = [EndpointDraft(format: .anthropic, baseURL: "")]
        fetchedModels = []
        fetchNote = nil
        fetchFailed = false
    }

    private func validatedEndpoints() throws -> [ModelProviderEndpoint] {
        var seen = Set<ModelProviderFormat>()
        var result: [ModelProviderEndpoint] = []
        for draft in endpoints {
            let url = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ModelProviderEndpoint.isSafe(url) else {
                throw CaptureError.invalid(AppLanguage.text("settings.models.urlInvalid"))
            }
            guard seen.insert(draft.format).inserted else {
                throw CaptureError.invalid(String(
                    format: AppLanguage.text("settings.models.endpointDuplicate"),
                    formatTitle(draft.format)
                ))
            }
            result.append(ModelProviderEndpoint(format: draft.format, baseURL: url))
        }
        guard !result.isEmpty else {
            throw CaptureError.invalid(AppLanguage.text("settings.models.endpointRequired"))
        }
        return result
    }

    private func save() {
        do {
            guard let id = editingID, !id.isEmpty else { return }
            if draftKind == .official && editingIsNew {
                try saveOfficial(id: id)
                refreshQuotas()
                return
            }
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw CaptureError.invalid(AppLanguage.text("settings.models.nameRequired"))
            }
            let normalizedEndpoints = try validatedEndpoints()
            var normalized: [ModelMapping] = []
            for row in mappings {
                let from = row.trimmedFrom
                let to = row.trimmedTo
                if from.isEmpty && to.isEmpty { continue }
                guard !to.isEmpty else {
                    throw CaptureError.invalid(AppLanguage.text("settings.models.mappingIncomplete"))
                }
                normalized.append(ModelMapping(from: from, to: to))
            }
            let keys = try credentials(for: id, validated: normalizedEndpoints, changesOnly: true)
            let provider = ModelProvider(
                id: id,
                name: trimmedName,
                endpoints: normalizedEndpoints,
                modelMappings: normalized,
                kind: .custom
            )
            try ModelProviderKeychain.commit(previous: providers.first { $0.id == id }, next: provider, keys: keys) {
                try store.commitProvider { settings in
                    if let index = settings.modelProviders.firstIndex(where: { $0.id == id }) {
                        settings.modelProviders[index] = provider
                    } else {
                        settings.modelProviders.append(provider)
                    }
                }
            }
            feedback = ModelConfigurationFeedback(
                text: String(format: AppLanguage.text("settings.models.saved"), trimmedName),
                isError: false
            )
            closeEditor()
            ProviderQuotaLoader.invalidate(providerID: id)
            refreshQuota(id)
        } catch is ModelProviderKeychain.ChangeError {
            feedback = ModelConfigurationFeedback(text: AppLanguage.text("settings.models.rollbackFailed"), isError: true)
        } catch {
            feedback = ModelConfigurationFeedback(text: error.localizedDescription, isError: true)
        }
    }

    private func saveOfficial(id: String) throws {
        let agent = draftOfficialAgent
        guard !agent.isEmpty, !availableOfficialAgents.isEmpty else {
            throw CaptureError.invalid(AppLanguage.text("settings.models.officialNone"))
        }
        guard !providers.contains(where: { $0.kind == .official && $0.officialAgent == agent }) else {
            throw CaptureError.invalid(AppLanguage.text("settings.models.officialDuplicate"))
        }
        let provider = ModelProvider(
            id: id,
            name: HandoffModel.agentName(agent),
            format: .anthropic,
            kind: .official,
            officialAgent: agent
        )
        try store.commitProvider { $0.modelProviders.append(provider) }
        feedback = ModelConfigurationFeedback(
            text: String(format: AppLanguage.text("settings.models.saved"), provider.name),
            isError: false
        )
        closeEditor()
    }

    private func delete(_ provider: ModelProvider) {
        do {
            try ModelProviderKeychain.commit(previous: provider, next: nil, keys: []) {
                try store.commitProvider { settings in
                    for agent in settings.agentSelections(usingProviderID: provider.id).keys {
                        settings.setAgentSelection(nil, for: agent)
                    }
                    for agent in Array(settings.agentEnabledProviders.keys) {
                        settings.agentEnabledProviders[agent]?.removeAll { $0 == provider.id }
                    }
                    settings.modelProviders.removeAll { $0.id == provider.id }
                }
            }
        } catch {
            let key = error is ModelProviderKeychain.ChangeError ? "settings.models.rollbackFailed" : "settings.models.deleteFailed"
            feedback = ModelConfigurationFeedback(text: AppLanguage.text(key), isError: true)
            return
        }
        quotas.removeValue(forKey: provider.id)
        quotaRequestGeneration[provider.id, default: 0] += 1
        ProviderQuotaLoader.invalidate(providerID: provider.id)
        if editingID == provider.id { closeEditor() }
        feedback = ModelConfigurationFeedback(
            text: String(format: AppLanguage.text("settings.models.deleted"), provider.name),
            isError: false
        )
    }
}

private struct ModelConfigurationFeedback {
    let text: String
    let isError: Bool
}

private struct EndpointDraft: Identifiable, Equatable {
    let id = UUID()
    var format: ModelProviderFormat
    var baseURL: String
    var key = ""
    var saved = false

    mutating func clearCredential() {
        key = ""
        saved = false
    }
}
