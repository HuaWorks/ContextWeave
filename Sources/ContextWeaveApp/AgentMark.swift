import SwiftUI
import AppKit

/// Add agent-<id>.png to the bundled resources when introducing another agent.
@MainActor
struct AgentMark: View {
    let agent: String
    var size: CGFloat = 18

    var body: some View {
        Group {
            if let artwork = Self.artwork(for: agent) {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(size * 0.1)
                    .background(Color.white)
            } else {
                Circle().fill(Weave.agent(agent))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private static var cache: [String: NSImage] = [:]

    private static func artwork(for agent: String) -> NSImage? {
        if let image = cache[agent] { return image }
        guard !agent.contains("/"),
              let url = Bundle.appResources.url(forResource: "agent-" + agent, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[agent] = image
        return image
    }
}
