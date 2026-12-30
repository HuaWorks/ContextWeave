import SwiftUI
import Charts
import ContextWeaveCore

struct TokenDashboard: View {
    @EnvironmentObject private var model: HandoffModel
    @EnvironmentObject private var settings: SettingsStore
    @State private var records: [TokenRecord] = []
    @State private var agent = ""
    @State private var project = ""
    @State private var period = 7
    @State private var day = ""
    @State private var failed = false

    private struct Bucket: Identifiable {
        let id: String
        let rows: [TokenRecord]
        var total: Int { rows.reduce(0) { $0 + $1.total } }
    }

    private func buckets(_ rows: [TokenRecord], key: (TokenRecord) -> String) -> [Bucket] {
        Dictionary(grouping: rows, by: key).map { Bucket(id: $0.key, rows: $0.value) }
    }

    var body: some View {
        let sessions = Dictionary((model.sessions + model.archivedSessions).map { ($0.id, $0) }, uniquingKeysWith: { a,_ in a })
        let summary: (TokenRecord) -> SessionSummary? = { row in
            guard let id = try? SessionID(agent: row.agent, externalID: row.session) else { return nil }
            return sessions[id]
        }
        let allRows = records.filter { settings.settings.agentShown($0.agent) }
        let available = allRows.filter { project.isEmpty || summary($0)?.stableProjectID == project }
        let formatter = Self.formatter
        let since = period == 0 ? "" : formatter.string(from: Calendar.current.date(byAdding: .day, value: 1-period, to: Date()) ?? Date())
        let filtered = available.filter { (agent.isEmpty || agent == $0.agent) && $0.day >= since }
        let days = buckets(filtered.filter { !$0.day.isEmpty }, key: { $0.day }).sorted { $0.id < $1.id }
        let shown = filtered.filter { day.isEmpty || day == $0.day }
        let models = buckets(shown) { row in
            HandoffModel.agentName(row.agent) + " · " + (row.model.isEmpty ? AppLanguage.text("tokens.unknown") : row.model)
        }.sorted { $0.total > $1.total }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(AppLanguage.text("tokens.title")).font(.title2.bold())
                    Spacer()
                    Picker("", selection: $project) {
                        Text(AppLanguage.text("tokens.projects")).tag("")
                        ForEach(Set(allRows.compactMap { summary($0)?.stableProjectID }).sorted(), id: \.self) { id in
                            let name = model.workspaces.first { $0.projectID == id }.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? ""
                            Text(name + " · " + id.prefix(6)).tag(id)
                        }
                    }.labelsHidden().frame(width: 185)
                    Picker("", selection: $agent) {
                        Text(AppLanguage.text("tokens.all")).tag("")
                        ForEach(Set(available.map(\.agent)).sorted(), id: \.self) { id in
                            Text(HandoffModel.agentName(id)).tag(id)
                        }
                    }.labelsHidden().frame(width: 160)
                    Picker("", selection: $period) {
                        ForEach([1,7,30,0], id: \.self) { n in Text(AppLanguage.text("tokens.period.\(n)")).tag(n) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 310)
                }
                if failed { Text(AppLanguage.text("tokens.failed")).foregroundStyle(.red) }
                if filtered.isEmpty {
                    Text(AppLanguage.text("tokens.empty")).foregroundStyle(.secondary)
                } else {
                    if !day.isEmpty { Button(day + "  ×") { day = "" } }
                    HStack(spacing: 14) {
                        metric("tokens.total", shown, \.total)
                        metric("tokens.input", shown, \.input)
                        metric("tokens.output", shown, \.output)
                        metric("tokens.cache", shown, \.cached)
                    }
                    if !days.isEmpty {
                        Chart(days) { bucket in
                            BarMark(x: .value("Day", bucket.id), y: .value("Tokens", bucket.total))
                                .foregroundStyle(day.isEmpty || bucket.id == day ? Color.accentColor : .secondary.opacity(0.35))
                        }.frame(height: 180)
                        .chartOverlay { proxy in
                            GeometryReader { geo in
                                Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { point in
                                    let x = point.x - geo[proxy.plotAreaFrame].minX
                                    if let picked: String = proxy.value(atX: x) { day = day == picked ? "" : picked }
                                }
                            }
                        }
                        Picker(AppLanguage.text("tokens.day"), selection: $day) {
                            Text(AppLanguage.text("tokens.period.0")).tag("")
                            ForEach(days.reversed()) { d in Text(d.id).tag(d.id) }
                        }.frame(width: 220)
                    }
                    ForEach(models) { group in
                        DisclosureGroup {
                            ForEach(buckets(group.rows, key: { $0.session }).sorted { $0.total > $1.total }) { entry in
                                HStack {
                                    Text(entry.rows.first.flatMap(summary)?.title ?? String(entry.id.prefix(12))).lineLimit(1)
                                    Spacer()
                                    Text(entry.total.formatted()).monospacedDigit()
                                }.font(.callout).foregroundStyle(.secondary).padding(.vertical, 3)
                            }
                        } label: {
                            HStack {
                                Text(group.id).lineLimit(1)
                                Spacer()
                                Text(group.total.formatted()).monospacedDigit().bold()
                            }
                        }
                        ProgressView(value: Double(group.total), total: Double(models.first?.total ?? 1))
                    }
                    Text(AppLanguage.text("tokens.note")).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: project) { _ in day = ""; agent = "" }
        .onChange(of: agent) { _ in day = "" }
        .onChange(of: period) { _ in day = "" }
        .task(id: model.revision) {
            do {
                try await Task.sleep(for: .milliseconds(180))
                let loaded = try await model.tokenUsage()
                guard !Task.isCancelled else { return }
                records = loaded
                failed = false
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func metric(_ label: String, _ rows: [TokenRecord], _ key: KeyPath<TokenRecord,Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AppLanguage.text(label)).font(.callout).foregroundStyle(.secondary)
            Text(rows.reduce(0) { $0 + $1[keyPath: key] }.formatted()).font(.title2.monospacedDigit().bold())
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Weave.card).clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
