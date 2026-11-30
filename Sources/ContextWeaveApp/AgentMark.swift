import SwiftUI
import AppKit

/// Bundled product marks. They identify each agent and are not loaded from installed apps.
@MainActor
struct AgentMark: View {
    let agent: String
    var size: CGFloat = 18

    var body: some View {
        Group {
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    Circle().fill(Weave.agent(agent))
                    Text(String(AgentAppCatalog.name(agent).prefix(1)))
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var artwork: NSImage? {
        AgentArtwork.image(for: agent)
    }
}

@MainActor
private enum AgentArtwork {
    private static var cache: [String: NSImage] = [:]
    private static let resources = [
        "claude": "agent-claude",
        "claude-desktop": "agent-claude-desktop",
        "codex": "agent-codex",
        "cursor": "agent-cursor",
        "dsh": "agent-dsh",
        "antigravity": "agent-antigravity",
        "gemini": "agent-gemini",
        "grokbuild": "agent-grok",
        "opencode": "agent-opencode",
        "openclaw": "agent-openclaw",
        "hermes": "agent-hermes",
        "kimi": "agent-kimi",
        "mcode": "agent-mcode",
        "copilot": "agent-copilot",
        "zcode": "agent-zcode"
    ]

    static func image(for agent: String) -> NSImage? {
        if let cached = cache[agent] { return cached }
        guard let name = resources[agent],
              let url = Bundle.appResources.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[agent] = image
        return image
    }
}
