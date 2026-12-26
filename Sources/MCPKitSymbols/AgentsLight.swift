import SwiftUI

/// What the toolbar's Assistant button says of the MCP server: the colour of its light, and the
/// same in words, for the button's help and VoiceOver. Made from the server's status in
/// `MCPKitUI` and shown by `AssistantToolbarToggle` in `MCPKitAssistant`, neither of which
/// depends on the other.
public struct AgentsLight: Equatable, Sendable {
  public let tint: Color
  /// In the person's language.
  public let summary: String
  /// When an agent was last served: the light pulses once as it changes.
  public let lastServed: Date?

  public init(tint: Color, summary: String, lastServed: Date?) {
    self.tint = tint
    self.summary = summary
    self.lastServed = lastServed
  }
}

/// The dot on a toolbar glyph's corner.
public struct AgentsLightDot: View {
  private let light: AgentsLight

  public init(_ light: AgentsLight) { self.light = light }

  public var body: some View {
    Image(systemName: "circle.fill")
      .font(.system(size: 5))
      .foregroundStyle(light.tint)
      // Once for each request served, never for as long as the status reads working: an
      // effect still running inside an `NSToolbar` item has AppKit lay the whole toolbar out
      // again at every frame, about a third of a core for a status dot, and with an agent
      // asking every minute or two it never stopped (Maquette, 2026-11-26).
      .symbolEffect(.pulse, options: .nonRepeating, value: light.lastServed)
      .offset(x: 2, y: 0)
      // The button says it in words.
      .accessibilityHidden(true)
  }
}
