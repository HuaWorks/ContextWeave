import SwiftUI
import ContextWeaveCore

struct UsagePage: View {
    @EnvironmentObject private var model: HandoffModel
    @EnvironmentObject private var settings: SettingsStore
    @State private var records: [AgentUsageRecord] = []

    private var visibleRecords: [AgentUsageRecord] {
        records.filter { settings.settings.agentEnabled($0.agent) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(AppLanguage.text("tab.usage")).font(.title2.bold())
                Text(AppLanguage.text("usage.intro"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if visibleRecords.isEmpty {
                    Text(AppLanguage.text("usage.empty"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleRecords) { record in
                        HStack(alignment: .center, spacing: 12) {
                            AgentMark(agent: record.agent, size: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(HandoffModel.agentName(record.agent)).font(.headline)
                                Text(String(format: AppLanguage.text("usage.row"), record.sessions, record.messages, record.characters))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(Weave.card)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Weave.canvas)
        .task { records = await model.capturedUsage() }
        .onChange(of: model.revision) { _ in
            Task { records = await model.capturedUsage() }
        }
    }
}

enum QuotaCaption {
    static func text(_ quota: AccountQuota) -> String? {
        if let lowest = quota.lines.compactMap(\.remainingPercent).min() {
            let number = lowest.rounded() == lowest ? String(format: "%.0f", lowest) : String(format: "%.1f", lowest)
            return String(format: AppLanguage.text("usage.remaining"), number)
        }
        if let line = quota.lines.first(where: { $0.amount != nil }) {
            return [line.amount, line.unit].compactMap { $0 }.joined(separator: " ")
        }
        return quota.plan
    }
}
