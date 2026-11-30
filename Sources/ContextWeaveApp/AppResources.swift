import Foundation
import ContextWeaveCore

extension Bundle {
    static let appResources: Bundle = {
        if let url = Bundle.main.url(forResource: "ContextWeave_ContextWeaveApp", withExtension: "bundle"),
           let resources = Bundle(url: url) {
            return resources
        }
        return Bundle.module
    }()
}

/// Resolves interface strings from the selected language, including the current session.
enum AppLanguage {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var codes: [String]?

    static func apply(_ preference: LanguagePreference) {
        lock.lock()
        switch preference {
        case .system: codes = nil
        case .chinese: codes = ["zh-Hans"]
        case .english: codes = ["en"]
        }
        lock.unlock()
        switch preference {
        case .system:
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        case .chinese:
            UserDefaults.standard.set(["zh-Hans"], forKey: "AppleLanguages")
        case .english:
            UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        }
    }

    static func locale(for preference: LanguagePreference) -> Locale {
        switch preference {
        case .system: .current
        case .chinese: Locale(identifier: "zh-Hans")
        case .english: Locale(identifier: "en")
        }
    }

    static func text(_ key: String) -> String {
        let bundle = Bundle.appResources
        if let codes = forcedIdentifiers {
            for code in codes {
                guard let path = bundle.path(forResource: code, ofType: "lproj"),
                      let localized = Bundle(path: path) else { continue }
                let found = localized.localizedString(forKey: key, value: nil, table: nil)
                if found != key { return found }
            }
        }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    private static var forcedIdentifiers: [String]? {
        lock.lock()
        defer { lock.unlock() }
        return codes
    }
}
