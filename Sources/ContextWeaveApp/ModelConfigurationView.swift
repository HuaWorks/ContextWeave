import SwiftUI
import ContextWeaveCore

struct ModelConfigurationPage: View {
    @EnvironmentObject private var store: SettingsStore
    @State private var editingID: String?
    @State private var name = ""
    @State private var format: ModelProviderFormat = .anthropic
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var mappings: [ModelMapping] = []
    @State private var existingKey = false
    @State private var feedback: ModelConfigurationFeedback?
    @State private var fetchedModels: [String] = []
    @State private var fetching = false
    @State private var fetchNote: String?
    @State private var fetchFailed = false
    @State private var balances: [String: ProviderBalance] = [:]
    @State private var draftKind: ModelProviderKind = .custom
    @State private var draftOfficialAgent = "claude"

    private var providers: [ModelProvider] { store.settings.modelProviders }
    private var editingIsNew: Bool {
        guard let editingID else { return false }
        return !providers.contains { $0.id == editingID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(AppLanguage.text("settings.models.title")).font(.title2.bold())
                Text(AppLanguage.text("settings.models.hint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        startNew()
                    } label: {
                        Label(AppLanguage.text("settings.models.add"), systemImage: "plus")
                    }
                    Button {
                        refreshBalances()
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
                ForEach(providers) { provider in
                    providerCard(provider)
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
        .task { refreshBalances() }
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
            field(AppLanguage.text("settings.models.name")) {
                TextField(AppLanguage.text("settings.models.namePlaceholder"), text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            field(AppLanguage.text("settings.models.format")) {
                Picker("", selection: $format) {
                    Text(AppLanguage.text("settings.models.format.anthropic")).tag(ModelProviderFormat.anthropic)
                    Text(AppLanguage.text("settings.models.format.openaiChat")).tag(ModelProviderFormat.openAIChat)
                    Text(AppLanguage.text("settings.models.format.openaiResponses")).tag(ModelProviderFormat.openAIResponses)
                    Text(AppLanguage.text("settings.models.format.geminiNative")).tag(ModelProviderFormat.geminiNative)
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            field(AppLanguage.text("settings.models.baseURL")) {
                TextField("https://api.example.com", text: $baseURL)
                    .textFieldStyle(.roundedBorder)
            }
            field(AppLanguage.text("settings.models.apiKey")) {
                SecureField(AppLanguage.text(existingKey ? "settings.models.keySaved" : "settings.models.keyMissing"), text: $apiKey)
                    .textFieldStyle(.roundedBorder)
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

    @ViewBuilder
    private func providerCard(_ provider: ModelProvider) -> some View {
        if provider.kind == .official {
            officialProviderCard(provider)
        } else {
            customProviderCard(provider)
        }
    }

    private func officialProviderCard(_ provider: ModelProvider) -> some View {
        let agent = provider.officialAgent ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if !agent.isEmpty { AgentMark(agent: agent, size: 22) }
                Text(provider.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(AppLanguage.text("settings.provider.officialBadge"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.10))
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.35)))
                Spacer(minLength: 8)
                Button(AppLanguage.text("settings.models.delete"), role: .destructive) { delete(provider) }
                    .controlSize(.small)
            }
            if !agent.isEmpty {
                AgentQuotaBlock(agent: agent, showsUsage: false).id(agent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
    }

    private func customProviderCard(_ provider: ModelProvider) -> some View {
        let usedBy = store.settings.agentProviderSelections
            .filter { $0.value == provider.id }
            .map(\.key)
            .sorted { HandoffModel.agentName($0) < HandoffModel.agentName($1) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(provider.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(formatTitle(provider.format))
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Weave.line))
                            .foregroundStyle(Weave.muted)
                    }
                    Text(provider.baseURL)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !provider.modelMappings.isEmpty {
                        Text(provider.modelMappings.map { "\($0.trimmedFrom) → \($0.trimmedTo)" }.joined(separator: "  ·  "))
                            .font(.caption2)
                            .foregroundStyle(Weave.muted)
                            .lineLimit(2)
                    }
                    if let balance = balances[provider.id] {
                        if balance.loading {
                            ProgressView().controlSize(.small)
                        } else if let text = balance.text {
                            Text(String(format: AppLanguage.text("settings.provider.balance"), text))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.green)
                        } else if let error = balance.error {
                            Text(error)
                                .font(.caption2)
                                .foregroundStyle(Weave.muted)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 8)
                if !usedBy.isEmpty {
                    Text(String(format: AppLanguage.text("settings.models.inUse"), usedBy.map { HandoffModel.agentName($0) }.joined(separator: "、")))
                        .font(.caption2)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                }
                Button(AppLanguage.text("settings.models.edit")) { startEdit(provider) }
                    .controlSize(.small)
                Button(AppLanguage.text("settings.models.delete"), role: .destructive) { delete(provider) }
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func refreshBalances() {
        for provider in providers {
            guard provider.kind == .custom,
                  BalanceService.detect(baseURL: provider.baseURL) != nil,
                  let key = try? ModelProviderKeychain.load(id: provider.id), !key.isEmpty else {
                balances.removeValue(forKey: provider.id)
                continue
            }
            let id = provider.id
            let url = provider.baseURL
            balances[id] = ProviderBalance(loading: true, text: nil, error: nil)
            Task {
                do {
                    let quota = try await OfficialQuota.balance(baseURL: url, apiKey: key)
                    if let line = quota.lines.first(where: { $0.amount != nil }) {
                        let text = [line.amount, line.unit].compactMap { $0 }.joined(separator: " ")
                        balances[id] = ProviderBalance(loading: false, text: text, error: nil)
                    } else {
                        balances[id] = ProviderBalance(loading: false, text: nil, error: nil)
                    }
                } catch {
                    balances[id] = ProviderBalance(loading: false, text: nil, error: AccountQuotaCopy.message(error))
                }
            }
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
        } else {
            mappings.append(ModelMapping(from: "", to: model))
        }
    }

    private func fetchModels() {
        let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedKey = editingID.flatMap { try? ModelProviderKeychain.load(id: $0) } ?? ""
        let key = typedKey.isEmpty ? savedKey : typedKey
        guard !url.isEmpty, !key.isEmpty else {
            fetchNote = AppLanguage.text("settings.models.fetchNeedsURL")
            fetchFailed = true
            return
        }
        fetching = true
        fetchNote = nil
        fetchFailed = false
        let format = self.format
        Task {
            do {
                let list = try await ModelProviderModelList.fetch(baseURL: url, apiKey: key, format: format)
                fetchedModels = list
                fetching = false
                fetchFailed = false
                fetchNote = String(format: AppLanguage.text("settings.models.fetched"), list.count)
            } catch {
                fetching = false
                fetchFailed = true
                fetchNote = String(format: AppLanguage.text("settings.models.fetchFailed"), error.localizedDescription)
            }
        }
    }

    private func startNew() {
        editingID = UUID().uuidString
        draftKind = .custom
        draftOfficialAgent = availableOfficialAgents.first ?? "claude"
        name = ""
        format = .anthropic
        baseURL = ""
        apiKey = ""
        mappings = []
        existingKey = false
        feedback = nil
        fetchedModels = []
        fetchNote = nil
        fetchFailed = false
    }

    private func startEdit(_ provider: ModelProvider) {
        editingID = provider.id
        draftKind = .custom
        name = provider.name
        format = provider.format
        baseURL = provider.baseURL
        apiKey = ""
        mappings = provider.modelMappings
        existingKey = (try? ModelProviderKeychain.load(id: provider.id)).flatMap { $0.isEmpty ? nil : $0 } != nil
        feedback = nil
        fetchedModels = []
        fetchNote = nil
        fetchFailed = false
    }

    private func closeEditor() {
        editingID = nil
        draftKind = .custom
        apiKey = ""
        existingKey = false
        fetchedModels = []
        fetchNote = nil
        fetchFailed = false
    }

    private func save() {
        do {
            guard let id = editingID, !id.isEmpty else { return }
            if draftKind == .official && editingIsNew {
                try saveOfficial(id: id)
                return
            }
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw CaptureError.invalid(AppLanguage.text("settings.models.nameRequired"))
            }
            let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty,
                  ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                  !url.contains(where: { $0.isNewline }),
                  !apiKey.contains(where: { $0.isNewline })
            else {
                throw CaptureError.invalid(AppLanguage.text("settings.models.urlInvalid"))
            }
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
            let typedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            var effectiveKey = typedKey
            if effectiveKey.isEmpty {
                effectiveKey = try ModelProviderKeychain.load(id: id) ?? ""
                guard !effectiveKey.isEmpty else { throw AccountQuotaError.missingAPIKey }
            }
            let provider = ModelProvider(id: id, name: trimmedName, baseURL: url, format: format, modelMappings: normalized)
            let previousModel = providers.first(where: { $0.id == id })?.defaultModel
            try ModelProviderKeychain.save(effectiveKey, id: id)
            store.update { settings in
                if let index = settings.modelProviders.firstIndex(where: { $0.id == id }) {
                    settings.modelProviders[index] = provider
                } else {
                    settings.modelProviders.append(provider)
                }
            }
            reapplyAgents(using: provider, previousModel: previousModel)
            feedback = ModelConfigurationFeedback(
                text: String(format: AppLanguage.text("settings.models.saved"), trimmedName),
                isError: false
            )
            closeEditor()
            refreshBalances()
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
        store.update { $0.modelProviders.append(provider) }
        feedback = ModelConfigurationFeedback(
            text: String(format: AppLanguage.text("settings.models.saved"), provider.name),
            isError: false
        )
        closeEditor()
    }

    /// Providers already chosen by agents are re-written so connection and
    /// model changes take effect immediately.
    private func reapplyAgents(using provider: ModelProvider, previousModel: String?) {
        let selected = store.settings.agentProviderSelections
            .filter { $0.value == provider.id }
            .map(\.key)
        guard let key = try? ModelProviderKeychain.load(id: provider.id) else { return }
        for agent in selected where AgentLiveConfig.supports(agent) {
            try? AgentLiveConfigFile.apply(
                agent: agent,
                profile: AgentProviderProfile(kind: .custom, baseURL: provider.baseURL),
                apiKey: key,
                model: provider.defaultModel,
                previousModel: previousModel,
                format: provider.format
            )
        }
    }

    private func delete(_ provider: ModelProvider) {
        let affected = store.settings.agentProviderSelections
            .filter { $0.value == provider.id }
            .map(\.key)
        for agent in affected {
            if AgentLiveConfig.supports(agent) {
                try? AgentLiveConfigFile.apply(
                    agent: agent,
                    profile: AgentProviderProfile(kind: .builtin, baseURL: ""),
                    apiKey: nil,
                    model: nil,
                    previousModel: provider.defaultModel
                )
            }
            store.update { $0.agentProviderSelections.removeValue(forKey: agent) }
        }
        store.update { $0.modelProviders.removeAll { $0.id == provider.id } }
        try? ModelProviderKeychain.remove(id: provider.id)
        balances.removeValue(forKey: provider.id)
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

private struct ProviderBalance {
    var loading = true
    var text: String?
    var error: String?
}
