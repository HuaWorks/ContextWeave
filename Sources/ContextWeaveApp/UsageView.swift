import SwiftUI
import Charts
import ContextWeaveCore

struct UsagePage: View {
    @EnvironmentObject private var model: HandoffModel
    @EnvironmentObject private var settings: SettingsStore
    @State private var records: [AgentUsageRecord] = []
    @State private var selectedAgent: String?
    @State private var granularity: UsageGranularity = .day
    @State private var metric: UsageMetric = .messages
    @State private var trends: AgentUsageTrends?
    @State private var trendLoading = false
    @State private var trendRefreshTask: Task<Void, Never>?

    private var visibleRecords: [AgentUsageRecord] {
        let installed = AgentAppCatalog.installedIDs()
        let allowed = Set(HandoffService.supportedAgents.filter {
            installed.contains($0) && settings.settings.agentShown($0)
        })
        let byAgent = Dictionary(uniqueKeysWithValues: records.map { ($0.agent, $0) })
        return HandoffService.supportedAgents.compactMap { agent in
            guard allowed.contains(agent) else { return nil }
            return byAgent[agent]
        }
    }

    private var selectedRecord: AgentUsageRecord? {
        visibleRecords.first { $0.agent == selectedAgent }
    }

    private var trend: [AgentUsagePoint] {
        trends?.points(for: granularity) ?? []
    }

    private var trendTaskID: String {
        selectedAgent ?? "none"
    }

    private var trendHasData: Bool {
        trend.contains { $0.value(for: metric) > 0 }
    }

    var body: some View {
        HStack(spacing: 0) {
            agentList
            Divider()
            detail
        }
        .background(Weave.canvas)
        .task { await reload() }
        .task(id: trendTaskID) { await loadTrends() }
        .onChange(of: model.revision) { _ in
            Task { await reload() }
            scheduleTrendRefresh()
        }
        .onChange(of: settings.settings) { _ in
            reconcileSelection()
        }
        .onDisappear {
            trendRefreshTask?.cancel()
        }
    }

    private var agentList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(AppLanguage.text("usage.agents"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Weave.muted)
                    Spacer(minLength: 8)
                    Text("\(visibleRecords.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Weave.muted)
                }
                .padding(.horizontal, 4)
                if !visibleRecords.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(visibleRecords) { record in
                            agentRow(record)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
        }
        .frame(minWidth: 240, idealWidth: 264, maxWidth: 300, maxHeight: .infinity)
        .background(Weave.sidebar)
    }

    private func agentRow(_ record: AgentUsageRecord) -> some View {
        let selected = selectedAgent == record.agent
        return Button {
            if selectedAgent != record.agent {
                trendRefreshTask?.cancel()
                trends = nil
                trendLoading = true
            }
            selectedAgent = record.agent
        } label: {
            HStack(spacing: 10) {
                AgentMark(agent: record.agent, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(HandoffModel.agentName(record.agent))
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Text(String(format: AppLanguage.text("usage.agentRow"), record.sessions))
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Weave.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Weave.thread.opacity(0.16) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Weave.thread.opacity(0.55) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(AppLanguage.text("tab.usage")).font(.title2.bold())
                Text(AppLanguage.text("usage.intro"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let record = selectedRecord {
                    agentDetail(record)
                } else {
                    placeholder
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Weave.canvas)
    }

    private func agentDetail(_ record: AgentUsageRecord) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                AgentMark(agent: record.agent, size: 38)
                Text(HandoffModel.agentName(record.agent))
                    .font(.title3.weight(.semibold))
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                metricCard(
                    value: record.sessions,
                    label: AppLanguage.text("usage.metric.sessions"),
                    symbol: "bubble.left.and.bubble.right"
                )
                metricCard(
                    value: record.messages,
                    label: AppLanguage.text("usage.metric.messages"),
                    symbol: "text.bubble"
                )
                metricCard(
                    value: record.characters,
                    label: AppLanguage.text("usage.metric.characters"),
                    symbol: "text.alignleft"
                )
            }
            trendCard
        }
    }

    private func metricCard(value: Int, label: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(Weave.muted)
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Weave.muted)
            }
            Text(value.formatted())
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(Weave.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
        .accessibilityElement(children: .combine)
    }

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppLanguage.text("usage.trend.title"))
                        .font(.headline)
                    Text(granularityRangeLabel)
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                }
                Spacer(minLength: 12)
                Picker("", selection: $granularity) {
                    ForEach(UsageGranularity.allCases, id: \.self) { item in
                        Text(granularityTitle(item)).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 160)
            }
            Picker("", selection: $metric) {
                ForEach(UsageMetric.allCases, id: \.self) { item in
                    Text(metricTitle(item)).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360, alignment: .leading)

            Group {
                if trendLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else if trendHasData {
                    usageChart
                } else {
                    Text(AppLanguage.text("usage.trend.empty"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 220)
                }
            }
        }
        .padding(16)
        .background(Weave.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
    }

    private var usageChart: some View {
        Chart(trend) { point in
            AreaMark(
                x: .value("Period", point.bucket),
                y: .value(metricTitle(metric), point.value(for: metric))
            )
            .foregroundStyle(
                LinearGradient(
                    colors: [Weave.thread.opacity(0.28), Weave.thread.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .interpolationMethod(.monotone)

            LineMark(
                x: .value("Period", point.bucket),
                y: .value(metricTitle(metric), point.value(for: metric))
            )
            .foregroundStyle(Weave.thread)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .interpolationMethod(.monotone)
        }
        .chartLegend(.hidden)
        .chartXScale(domain: chartDomain)
        .chartXAxis {
            AxisMarks(values: axisTickDates) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(axisLabel(for: date))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let number = value.as(Int.self) {
                        Text(number.formatted())
                            .font(.caption2)
                    }
                }
            }
        }
        .frame(height: 220)
    }

    /// Leaves room after the newest bucket so its axis label is not hidden at the plot edge.
    private var chartDomain: ClosedRange<Date> {
        guard let first = trend.first?.bucket, let last = trend.last?.bucket else {
            return Date()...Date()
        }
        let calendar = Calendar.current
        let end: Date
        switch granularity {
        case .day:
            end = calendar.date(byAdding: .day, value: 4, to: last) ?? last
        case .month:
            end = calendar.date(byAdding: .month, value: 1, to: last) ?? last
        case .year:
            end = calendar.date(byAdding: .year, value: 1, to: last) ?? last
        }
        return first...end
    }

    private var axisTickDates: [Date] {
        let buckets = trend.map(\.bucket)
        guard !buckets.isEmpty else { return [] }
        switch granularity {
        case .day:
            var indices = Array(stride(from: 0, to: buckets.count - 1, by: 5))
            if indices.last != buckets.count - 1 { indices.append(buckets.count - 1) }
            return indices.map { buckets[$0] }
        case .month:
            return [0, 3, 6, 9, buckets.count - 1]
                .filter { $0 >= 0 && $0 < buckets.count }
                .map { buckets[$0] }
        case .year:
            return buckets
        }
    }

    private var granularityRangeLabel: String {
        switch granularity {
        case .day: return AppLanguage.text("usage.trend.range.day")
        case .month: return AppLanguage.text("usage.trend.range.month")
        case .year: return AppLanguage.text("usage.trend.range.year")
        }
    }

    private func granularityTitle(_ value: UsageGranularity) -> String {
        switch value {
        case .day: return AppLanguage.text("usage.trend.day")
        case .month: return AppLanguage.text("usage.trend.month")
        case .year: return AppLanguage.text("usage.trend.year")
        }
    }

    private func metricTitle(_ value: UsageMetric) -> String {
        switch value {
        case .sessions: return AppLanguage.text("usage.metric.sessions")
        case .messages: return AppLanguage.text("usage.metric.messages")
        case .characters: return AppLanguage.text("usage.metric.characters")
        }
    }

    private func axisLabel(for date: Date) -> String {
        switch granularity {
        case .day:
            return date.formatted(.dateTime.month(.abbreviated).day())
        case .month:
            let month = Calendar.current.component(.month, from: date)
            if month == 1 || date == trend.first?.bucket {
                return date.formatted(.dateTime.year().month(.abbreviated))
            }
            return date.formatted(.dateTime.month(.abbreviated))
        case .year:
            return date.formatted(.dateTime.year())
        }
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Weave.muted)
            Text(AppLanguage.text(visibleRecords.isEmpty ? "usage.empty" : "usage.selectAgent"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
    }

    private func reload() async {
        records = await model.capturedUsage()
        reconcileSelection()
    }

    private func loadTrends() async {
        trendRefreshTask?.cancel()
        guard let selectedAgent else {
            trends = nil
            trendLoading = false
            return
        }
        trendLoading = true
        let loaded = await model.capturedUsageTrends(agent: selectedAgent)
        guard !Task.isCancelled, self.selectedAgent == selectedAgent else { return }
        trends = loaded
        trendLoading = false
    }

    private func scheduleTrendRefresh() {
        trendRefreshTask?.cancel()
        trendRefreshTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await refreshTrendsImmediately()
        }
    }

    private func refreshTrendsImmediately() async {
        guard let selectedAgent else { return }
        let loaded = await model.capturedUsageTrends(agent: selectedAgent)
        guard !Task.isCancelled, self.selectedAgent == selectedAgent, let loaded else { return }
        trends = loaded
    }

    private func reconcileSelection() {
        if let selectedAgent, visibleRecords.contains(where: { $0.agent == selectedAgent }) { return }
        let next = visibleRecords.first?.agent
        if next != selectedAgent {
            trendRefreshTask?.cancel()
            selectedAgent = next
            trends = nil
        }
    }
}

enum QuotaCaption {
    /// Compact rail summary. Shows the 5-hour and weekly windows separately so a single
    /// minimum no longer hides which window the number belongs to.
    static func text(_ quota: AccountQuota) -> String? {
        let fiveHour = quota.lines.first { $0.kind == .fiveHour && $0.remainingPercent != nil }
        let weekly = quota.lines.first { $0.kind == .weekly && $0.remainingPercent != nil }
        if fiveHour != nil || weekly != nil {
            let parts = [
                fiveHour.map { part($0, labelKey: "usage.window.fiveHour.short") },
                weekly.map { part($0, labelKey: "usage.window.weekly.short") }
            ].compactMap { $0 }
            return String(format: AppLanguage.text("usage.quota.compact"), parts.joined(separator: " · "))
        }
        if let scoped = quota.lines
            .filter({ $0.kind == .scopedWeekly && $0.remainingPercent != nil })
            .min(by: { ($0.remainingPercent ?? 101) < ($1.remainingPercent ?? 101) }) {
            let label = scoped.scopeName ?? AppLanguage.text("settings.accounts.window.weekly")
            let detail = "\(label) \(percent(scoped.remainingPercent ?? 0))"
            return String(format: AppLanguage.text("usage.quota.compact"), detail)
        }
        if quota.lines.contains(where: { $0.unlimited }) {
            return AppLanguage.text("settings.accounts.unlimited")
        }
        if let line = quota.lines.first(where: { $0.amount != nil }) {
            return [line.amount, line.unit].compactMap { $0 }.joined(separator: " ")
        }
        return quota.plan
    }

    private static func part(_ line: QuotaLine, labelKey: String) -> String {
        "\(AppLanguage.text(labelKey)) \(percent(line.remainingPercent ?? 0))"
    }

    private static func percent(_ value: Double) -> String {
        let number = value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.1f", value)
        return "\(number)%"
    }
}
