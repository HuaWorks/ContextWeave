import ContextWeaveCore
import SwiftUI
import AppKit

@main
struct ContextWeaveApp: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) private var applicationDelegate
    @StateObject private var updates: UpdateController
    @StateObject private var settings: SettingsStore
    @StateObject private var model: HandoffModel

    init() {
        let settings = SettingsStore()
        NSApplication.shared.appearance = settings.settings.appearance.nsAppearance
        _updates = StateObject(wrappedValue: UpdateController())
        _settings = StateObject(wrappedValue: settings)
        _model = StateObject(wrappedValue: HandoffModel(settings: settings))
    }

    var body: some Scene {
        WindowGroup("ContextWeave") {
            ContentView()
                .environmentObject(settings)
                .environmentObject(model)
                .environmentObject(updates)
                .environment(\.locale, AppLanguage.locale(for: settings.settings.language))
                .contextWeaveAppearance(settings.settings.appearance)
                .frame(minWidth: 1200, idealWidth: 1280, minHeight: 680, idealHeight: 800)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(AppLanguage.text("updates.check")) {
                    updates.checkForUpdates()
                }
                .disabled(!updates.canCheckForUpdates)
            }
            CommandGroup(replacing: .appSettings) {
                Button(AppLanguage.text("settings.open")) {
                    NotificationCenter.default.post(name: .contextWeaveOpenSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

extension Notification.Name {
    static let contextWeaveOpenSettings = Notification.Name("contextweave.openSettings")
}

enum WindowSizing {
    private static let migratedKey = "contextweave.didApplyDefaultWindowSize"
    private static let contentSize = NSSize(width: 1280, height: 800)

    static func applyDefaultIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: migratedKey) else { return }
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: { $0.title == "ContextWeave" && $0.canBecomeMain }) else { return }
            window.setContentSize(contentSize)
            window.center()
            UserDefaults.standard.set(true, forKey: migratedKey)
        }
    }
}

/// SwiftPM launches and in-place development builds may have a cached generic Dock icon.
/// Set the running application's icon from its own resources after AppKit finishes launching.
@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(clearCredentials(_:)), name: name, object: nil
            )
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(clearCredentials(_:)), name: Notification.Name("com.apple.screenIsLocked"), object: nil
        )
        RunNotifier.shared.start()
        if let url = Bundle.appResources.url(forResource: "AppIcon", withExtension: "png"),
           let icon = NSImage(contentsOf: url) {
            NSApplication.shared.applicationIconImage = icon
        }
    }

    @objc private func clearCredentials(_ notification: Notification) {
        ModelProviderKeychain.clearCache()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ModelProviderKeychain.clearCache()
    }
}
