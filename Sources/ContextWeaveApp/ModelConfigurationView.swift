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

    private var providers: [ModelProvider] { store.settings.modelProviders }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(AppLanguage.text("settings.models.title")).font(.title2.bold())
                Text(AppLanguage.text("settings.models.hint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    startNew()
                } label: {
                    Label(AppLanguage.text("settings.models.add"), systemImage: "plus")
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
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AppLanguage.text(existingKey || providers.contains(where: { $0.id == editingID }) ? "settings.models.edit" : "settings.models.add"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Weave.muted)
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

    private func providerCard(_ provider: ModelProvider) -> some View {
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

    private func startNew() {
        editingID = UUID().uuidString
        name = ""
        format = .anthropic
        baseURL = ""
        apiKey = ""
        mappings = []
        existingKey = false
        feedback = nil
    }

    private func startEdit(_ provider: ModelProvider) {
        editingID = provider.id
        name = provider.name
        format = provider.format
        baseURL = provider.baseURL
        apiKey = ""
        mappings = provider.modelMappings
        existingKey = (try? ModelProviderKeychain.load(id: provider.id)).flatMap { $0.isEmpty ? nil : $0 } != nil
        feedback = nil
    }

    private func closeEditor() {
        editingID = nil
        apiKey = ""
        existingKey = false
    }

    private func save() {
        do {
            guard let id = editingID, !id.isEmpty else { return }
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
                guard !from.isEmpty, !to.isEmpty else {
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
        } catch {
            feedback = ModelConfigurationFeedback(text: error.localizedDescription, isError: true)
        }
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
