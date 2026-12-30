import SwiftUI
import ContextWeaveCore

struct AgentProviderEditor: View {
    let agent: String
    @EnvironmentObject private var store: SettingsStore

    private var providers: [ModelProvider] {
        store.settings.modelProviders.filter { $0.kind == .custom }
    }
    private var compatibleProviders: [ModelProvider] {
        providers.filter { $0.isCompatible(with: agent) }
    }
    private var incompatibleProviders: [ModelProvider] {
        providers.filter { !$0.isCompatible(with: agent) }
    }
    private var enabledIDs: Set<String> {
        store.settings.enabledProviderIDs(for: agent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if AnswerAgent.supportsLocalLogin(agent) {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .foregroundStyle(Weave.muted)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AppLanguage.text("settings.provider.builtin"))
                            .font(.body.weight(.medium))
                        Text(AppLanguage.text("settings.provider.builtinAlways"))
                            .font(.caption)
                            .foregroundStyle(Weave.muted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Weave.card)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
            }

            if compatibleProviders.isEmpty {
                Text(AppLanguage.text(providers.isEmpty ? "settings.provider.empty" : "settings.provider.noneCompatible"))
                    .font(.caption)
                    .foregroundStyle(Weave.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(AppLanguage.text("settings.provider.enableHint"))
                    .font(.caption)
                    .foregroundStyle(Weave.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !AnswerAgent.supportsLocalLogin(agent) {
                    Text(AppLanguage.text("settings.provider.dshIsolated"))
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(compatibleProviders) { provider in
                    providerRow(provider)
                }
            }
            if !incompatibleProviders.isEmpty {
                Text(String(format: AppLanguage.text("settings.provider.hiddenIncompatible"), incompatibleProviders.count))
                    .font(.caption)
                    .foregroundStyle(Weave.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func providerRow(_ provider: ModelProvider) -> some View {
        let enabled = enabledIDs.contains(provider.id)
        let formats = provider.compatibleFormats(for: agent)
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(provider.name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    ForEach(formats, id: \.self) { format in
                        Text(formatTitle(format))
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Weave.line))
                            .foregroundStyle(Weave.muted)
                    }
                }
                ForEach(provider.endpoints) { endpoint in
                    HStack(spacing: 6) {
                        Text(formatTitle(endpoint.format))
                            .foregroundStyle(Weave.muted)
                            .frame(width: 96, alignment: .leading)
                        Text(endpoint.baseURL)
                            .foregroundStyle(Weave.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.caption)
                }
                if !provider.modelTargets.isEmpty {
                    Text(provider.modelTargets.joined(separator: "  ·  "))
                        .font(.caption2)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { enabled },
                set: { value in
                    store.update { $0.setProviderEnabled(provider.id, value, for: agent) }
                }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .help(Text(AppLanguage.text(enabled ? "settings.provider.disable" : "settings.provider.enable")))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(enabled ? Color.accentColor.opacity(0.45) : Weave.line))
    }

    private func formatTitle(_ format: ModelProviderFormat) -> String {
        switch format {
        case .anthropic: AppLanguage.text("settings.models.format.anthropic")
        case .openAIChat: AppLanguage.text("settings.models.format.openaiChat")
        case .openAIResponses: AppLanguage.text("settings.models.format.openaiResponses")
        case .geminiNative: AppLanguage.text("settings.models.format.geminiNative")
        }
    }
}
