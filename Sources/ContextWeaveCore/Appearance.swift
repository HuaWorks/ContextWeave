import Foundation

/// How ContextWeave chooses its light or dark appearance.
/// `.system` follows the macOS setting; the other cases apply an app-wide override.
public enum AppearancePreference: String, CaseIterable, Codable, Sendable {
    case system
    case light
    case dark
}

/// Interface language. `.system` follows the macOS language list.
public enum LanguagePreference: String, CaseIterable, Codable, Sendable {
    case system
    case chinese = "zh-Hans"
    case english = "en"
}
