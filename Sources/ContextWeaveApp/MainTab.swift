import Foundation

/// Top-level destinations in the narrow rail. Add a case here (plus its content view)
/// and the rail will add the corresponding tab automatically.
enum MainTab: String, CaseIterable, Identifiable {
    case sessions
    case usage
    case archived

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: AppLanguage.text("tab.sessions")
        case .usage: AppLanguage.text("tab.usage")
        case .archived: AppLanguage.text("tab.archived")
        }
    }

    var icon: String {
        switch self {
        case .sessions: "bubble.left.and.bubble.right"
        case .usage: "chart.bar"
        case .archived: "archivebox"
        }
    }
}
