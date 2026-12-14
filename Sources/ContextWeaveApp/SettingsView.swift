import SwiftUI
import AppKit
import ContextWeaveCore

struct SettingsView: View {
    @EnvironmentObject private var store: SettingsStore
    @EnvironmentObject private var model: HandoffModel
    @EnvironmentObject private var updates: UpdateController
    @State private var selection: Panel? = .general

    var body: some View {
        VStack(spacing: 0) {
            if let error = store.error {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.caption).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                Divider()
            }
            HStack(spacing: 0) {
                List(Panel.allCases, selection: $selection) { panel in
                    Label(panel.title, systemImage: panel.icon)
                        .tag(panel)
                }
                .listStyle(.sidebar)
                .frame(width: 188)
                Divider()
                Group {
                    switch selection ?? .general {
                    case .general: GeneralSettingsView()
                    case .notifications: NotificationsSettingsView()
                    case .capture: CaptureSettingsView()
                    case .memoryModel: MemoryModelSettingsView()
                    case .about: AboutSettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 820, height: 580)
        .background(Weave.canvas)
        .tint(Weave.thread)
        .foregroundStyle(Weave.ink)
    }

    private enum Panel: String, CaseIterable, Identifiable {
        case general, notifications, capture, memoryModel, about

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: AppLanguage.text("settings.section.general")
            case .notifications: AppLanguage.text("settings.section.notifications")
            case .capture: AppLanguage.text("settings.section.capture")
            case .memoryModel: AppLanguage.text("settings.section.memoryModel")
            case .about: AppLanguage.text("settings.section.about")
            }
        }

        var icon: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .notifications: "bell"
            case .capture: "arrow.triangle.2.circlepath"
            case .memoryModel: "brain.head.profile"
            case .about: "info.circle"
            }
        }
    }
}

// MARK: - Memory model

private struct MemoryModelSettingsView: View {
    @EnvironmentObject private var store: SettingsStore
    @State private var endpoint = ""
    @State private var modelName = ""
    @State private var apiKey = ""
    @State private var hasKey = false
    @State private var feedback: String?
    @State private var testing = false

    private var configuration: MemoryModelConfiguration { MemoryModelConfiguration(endpoint: endpoint, model: modelName) }

    var body: some View {
        SettingsPage(title: AppLanguage.text("settings.section.memoryModel"), subtitle: AppLanguage.text("settings.model.intro")) {
            GroupBox {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(AppLanguage.text("settings.model.presets"))
                        Spacer()
                        Button("DeepSeek") { endpoint = "https://api.deepseek.com/chat/completions"; checkKey() }
                        Button("OpenAI") { endpoint = "https://api.openai.com/v1/chat/completions"; checkKey() }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(AppLanguage.text("settings.model.endpoint")).font(.caption.weight(.semibold))
                        TextField("https://…/chat/completions", text: $endpoint).textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(AppLanguage.text("settings.model.name")).font(.caption.weight(.semibold))
                        TextField(AppLanguage.text("settings.model.nameHint"), text: $modelName).textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("API Key").font(.caption.weight(.semibold))
                            Spacer()
                            Text(AppLanguage.text(hasKey ? "settings.model.keySaved" : "settings.model.keyMissing")).font(.caption).foregroundStyle(.secondary)
                        }
                        SecureField(AppLanguage.text("settings.model.keyHint"), text: $apiKey).textFieldStyle(.roundedBorder)
                    }
                    Text(AppLanguage.text("settings.model.privacy")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(8)
            }
            HStack {
                Button(AppLanguage.text("settings.model.save")) { save() }.buttonStyle(.borderedProminent)
                Button(AppLanguage.text("settings.model.test")) { test() }.disabled(testing)
                Button(AppLanguage.text("settings.model.removeKey")) { removeKey() }.disabled(!hasKey)
                if testing { ProgressView().controlSize(.small) }
                Spacer()
            }
            Text(AppLanguage.text("settings.model.testHint")).font(.caption).foregroundStyle(.secondary)
            Text(AppLanguage.text("settings.model.notIntegrated")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let feedback { Text(feedback).font(.callout).textSelection(.enabled) }
        }
        .onAppear { endpoint = store.settings.memoryModel.endpoint; modelName = store.settings.memoryModel.model; checkKey() }
        .onChange(of: endpoint) { _ in apiKey = ""; checkKey() }
    }

    private func checkKey() {
        do { hasKey = try configuration.validatedEndpoint().withKeychainValue != nil }
        catch { hasKey = false }
    }
    private func save() {
        do {
            let url = try configuration.validatedEndpoint()
            guard !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModelConfigurationError.missingModel }
            if !apiKey.isEmpty { try MemoryModelKeychain.save(apiKey, endpoint: url); apiKey = "" }
            let value = configuration
            store.update { $0.memoryModel = value }
            checkKey()
            feedback = AppLanguage.text("settings.model.saved")
        } catch { feedback = error.localizedDescription }
    }
    private func removeKey() {
        do { try MemoryModelKeychain.remove(endpoint: configuration.validatedEndpoint()); apiKey = ""; hasKey = false; feedback = AppLanguage.text("settings.model.removed") }
        catch { feedback = error.localizedDescription }
    }
    private func test() {
        let current = configuration, typedKey = apiKey
        testing = true
        Task {
            defer { testing = false }
            do {
                let url = try current.validatedEndpoint()
                let key = typedKey.isEmpty ? try MemoryModelKeychain.load(endpoint: url) : typedKey
                try await MemoryModelConnection.test(configuration: current, apiKey: key)
                feedback = AppLanguage.text("settings.model.success")
            } catch { feedback = error.localizedDescription }
        }
    }
}

private extension URL {
    var withKeychainValue: String? { get throws { try MemoryModelKeychain.load(endpoint: self) } }
}


// MARK: - Notifications

private struct NotificationsSettingsView: View {
    @EnvironmentObject private var store: SettingsStore

    var body: some View {
        SettingsPage(
            title: AppLanguage.text("settings.section.notifications"),
            subtitle: AppLanguage.text("settings.notifications.intro")
        ) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { store.settings.notificationsEnabled },
                        set: { value in store.update { $0.notificationsEnabled = value } }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(AppLanguage.text("settings.notifications.enable"))
                            Text(AppLanguage.text("settings.notifications.enableHint"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Divider()
                    Text(AppLanguage.text("settings.notifications.systemHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
            }
        }
    }
}

// MARK: - Capture

private struct CaptureSettingsView: View {
    @EnvironmentObject private var store: SettingsStore
    @EnvironmentObject private var model: HandoffModel

    var body: some View {
        SettingsPage(
            title: AppLanguage.text("settings.section.capture"),
            subtitle: AppLanguage.text("settings.capture.intro")
        ) {
            GroupBox {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle(isOn: Binding(
                        get: { store.settings.watchAutomatically },
                        set: { value in store.update { $0.watchAutomatically = value } }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(AppLanguage.text("settings.capture.watch"))
                            Text(AppLanguage.text("settings.capture.watchHint"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Divider()
                    HStack {
                        Text(AppLanguage.text("settings.capture.interval"))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.settings.scanIntervalSeconds },
                            set: { value in store.update { $0.scanIntervalSeconds = value } }
                        )) {
                            ForEach(AppSettings.scanIntervalChoices, id: \.self) { seconds in
                                Text(intervalLabel(seconds)).tag(seconds)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 160)
                    }
                    .disabled(!store.settings.watchAutomatically)
                    Text(AppLanguage.text("settings.capture.intervalHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(AppLanguage.text("settings.capture.status")).font(.headline)
                        if model.isManualScanning { ProgressView().controlSize(.small) }
                        Spacer()
                        Button(AppLanguage.text("settings.scanNow")) {
                            Task { await model.refresh(manual: true) }
                        }
                        .disabled(model.isManualScanning)
                    }
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                    if let error = model.error {
                        Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                    if !model.report.errors.isEmpty {
                        DisclosureGroup(String(format: AppLanguage.text("settings.capture.errors"), model.report.errors.count)) {
                            diagnostics(model.report.errors)
                        }
                        .font(.caption)
                    }
                    if !model.report.unavailable.isEmpty {
                        DisclosureGroup(String(format: AppLanguage.text("settings.capture.unavailable"), model.report.unavailable.count)) {
                            diagnostics(model.report.unavailable)
                        }
                        .font(.caption)
                    }
                }
                .padding(8)
            }
        }
    }

    private var statusText: String {
        if model.stats == nil && model.report.discovered == 0 && model.report.imported == 0
            && model.report.unchanged == 0 && model.report.errors.isEmpty {
            return AppLanguage.text("settings.capture.never")
        }
        return String(
            format: AppLanguage.text("settings.capture.lastScan"),
            model.report.discovered,
            model.report.imported,
            model.report.unchanged
        )
    }

    private func intervalLabel(_ seconds: Int) -> String {
        switch seconds {
        case 15: AppLanguage.text("settings.capture.interval.15")
        case 30: AppLanguage.text("settings.capture.interval.30")
        case 60: AppLanguage.text("settings.capture.interval.60")
        case 300: AppLanguage.text("settings.capture.interval.300")
        case 900: AppLanguage.text("settings.capture.interval.900")
        case 1800: AppLanguage.text("settings.capture.interval.1800")
        default: "\(seconds)s"
        }
    }

    private func diagnostics(_ lines: [String]) -> some View {
        ScrollView {
            Text(lines.joined(separator: "\n"))
                .font(.system(size: 10, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 120)
    }
}


// MARK: - General

private struct GeneralSettingsView: View {
    @EnvironmentObject private var store: SettingsStore

    var body: some View {
        SettingsPage(
            title: AppLanguage.text("settings.section.general"),
            subtitle: AppLanguage.text("settings.general.intro")
        ) {
            GroupBox(label: Text(AppLanguage.text("settings.language.title")).font(.headline)) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(AppLanguage.text("settings.language.title"), selection: Binding(
                        get: { store.settings.language },
                        set: { value in store.update { $0.language = value } }
                    )) {
                        Text(AppLanguage.text("settings.language.system")).tag(LanguagePreference.system)
                        Text("简体中文").tag(LanguagePreference.chinese)
                        Text("English").tag(LanguagePreference.english)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    Text(AppLanguage.text("settings.language.hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
            }
            GroupBox(label: Text(AppLanguage.text("settings.appearance.mode")).font(.headline)) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        ForEach(AppearancePreference.allCases, id: \.self) { preference in
                            optionCard(preference)
                        }
                    }
                    Text(AppLanguage.text("settings.appearance.hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
            }
        }
    }

    private func optionCard(_ preference: AppearancePreference) -> some View {
        let selected = store.settings.appearance == preference
        return Button {
            store.update { $0.appearance = preference }
        } label: {
            VStack(spacing: 8) {
                preview(preference)
                    .frame(height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Weave.line)
                    )
                Text(label(preference))
                    .font(.callout.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Weave.thread : Weave.ink)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Weave.thread.opacity(0.10) : Weave.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Weave.thread : Weave.line, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label(preference)))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func preview(_ preference: AppearancePreference) -> some View {
        switch preference {
        case .system:
            HStack(spacing: 0) {
                miniWindow(light: true)
                miniWindow(light: false)
            }
        case .light:
            miniWindow(light: true)
        case .dark:
            miniWindow(light: false)
        }
    }

    private func miniWindow(light: Bool) -> some View {
        let background = light ? Color(white: 0.97) : Color(white: 0.14)
        let ink = light ? Color(white: 0.16) : Color(white: 0.92)
        let accent = light
            ? Color(red: 0.06, green: 0.43, blue: 0.40)
            : Color(red: 0.40, green: 0.88, blue: 0.78)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Circle().fill(accent).frame(width: 6, height: 6)
                RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.60)).frame(width: 34, height: 4)
                Spacer(minLength: 0)
            }
            RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.22)).frame(height: 4)
            RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.22)).frame(width: 42, height: 4)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background)
    }

    private func label(_ preference: AppearancePreference) -> String {
        switch preference {
        case .system: AppLanguage.text("settings.appearance.system")
        case .light: AppLanguage.text("settings.appearance.light")
        case .dark: AppLanguage.text("settings.appearance.dark")
        }
    }
}

// MARK: - Updates and about

private struct AboutSettingsView: View {
    @EnvironmentObject private var updates: UpdateController

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return String(format: AppLanguage.text("settings.about.version"), short, build)
    }

    var body: some View {
        SettingsPage(
            title: AppLanguage.text("settings.section.about"),
            subtitle: AppLanguage.text("settings.about.description")
        ) {
            GroupBox(label: Text(AppLanguage.text("settings.updates.title")).font(.headline)) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { updates.automaticallyChecksForUpdates },
                        set: { updates.setAutomaticallyChecksForUpdates($0) }
                    )) {
                        Text(AppLanguage.text("settings.updates.automatic"))
                    }
                    .disabled(!updates.isAvailable)
                    Text(AppLanguage.text("settings.updates.hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(AppLanguage.text("settings.updates.checkNow")) {
                            updates.checkForUpdates()
                        }
                        .disabled(!updates.canCheckForUpdates)
                        Spacer()
                    }
                    if !updates.isAvailable {
                        Text(AppLanguage.text("settings.updates.unavailable"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
            }

            GroupBox(label: Text(AppLanguage.text("settings.about.title")).font(.headline)) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 14) {
                        Image(nsImage: NSApplication.shared.applicationIconImage ?? NSImage())
                            .resizable()
                            .frame(width: 56, height: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("ContextWeave").font(.title3.bold())
                            Text(version).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    LabeledContent(AppLanguage.text("settings.about.license"), value: "MIT").font(.caption)
                }
                .padding(8)
            }
        }
    }

}

// MARK: - Shared pieces

struct SettingsPage<Content: View>: View {
    let title: String
    let subtitle: String
    let content: Content

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title2.bold())
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

