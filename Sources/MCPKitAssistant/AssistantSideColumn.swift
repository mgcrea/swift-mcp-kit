import MCPKitSymbols
import SwiftUI

/// What a window's right column shows: the app's inspector, or the assistant's conversation.
public enum AssistantSideColumnPane: Hashable, Sendable {
  case inspector, assistant

  /// Whether this pane is the one on screen, for its toggle in the toolbar.
  ///
  /// Two toggles share one column, so at most one of them is on: turning one on brings the
  /// column out on its pane, whatever it showed, and turning it off puts the column away and
  /// leaves the pane as it is, which is where the column comes back.
  @MainActor public func isShown(
    column: Binding<Bool>, pane: Binding<AssistantSideColumnPane>
  ) -> Binding<Bool> {
    Binding(
      get: { column.wrappedValue && pane.wrappedValue == self },
      set: { shows in
        if shows {
          pane.wrappedValue = self
          column.wrappedValue = true
        } else if pane.wrappedValue == self {
          column.wrappedValue = false
        }
      })
  }
}

#if os(macOS)
  /// A document window's right column, for the content of `.inspector(isPresented:)`: the app's
  /// inspector, or the assistant's conversation beside the document it changes. Which of the
  /// two is chosen in the toolbar (`AssistantToolbarToggle`, `InspectorToolbarToggle`), so the
  /// column has no switch of its own.
  ///
  /// The inspector stays in place under the conversation, so that coming back finds its tab, its
  /// scroll and what was typed in it. The conversation is made as it is shown, which puts the
  /// insertion point in its composer; what it holds is the session's, the draft included, so
  /// every window's column and the Assistant window show the same one.
  ///
  /// In a window that deletes its selection on ⌫, give the column the command too, so that it
  /// never does from beside the conversation:
  /// `.onDeleteCommand(perform: showsAssistant ? nil : delete)`. Nil shuts the key rather than
  /// passing it on to the window, so for the inspector it has to be the window's own action.
  public struct AssistantSideColumn<Inspector: View, Conversation: View>: View {
    private let showsAssistant: Bool
    private let inspector: Inspector
    private let conversation: () -> Conversation

    /// - Parameter showsAssistant: False too where the app does not offer the assistant at all:
    ///   the column is then the inspector alone.
    public init(
      showsAssistant: Bool, @ViewBuilder inspector: () -> Inspector,
      @ViewBuilder conversation: @escaping () -> Conversation
    ) {
      self.showsAssistant = showsAssistant
      self.inspector = inspector()
      self.conversation = conversation
    }

    public var body: some View {
      ZStack {
        inspector
          .opacity(showsAssistant ? 0 : 1)
          // Takes the focus out of a field too, which commits what was typed in it.
          .disabled(showsAssistant)
          .allowsHitTesting(!showsAssistant)
          .accessibilityHidden(showsAssistant)
        if showsAssistant { conversation() }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// The toolbar's Assistant button: lit while the conversation is in the window's right column,
  /// and a click shows it or puts it away. Beside `InspectorToolbarToggle`, last in the toolbar,
  /// above the column the two share.
  ///
  /// The MCP server has no button beside it: its own is in the conversation's header
  /// (`AssistantPanel.mcpServer(_:)`), and `light` says here what cannot wait for the column to
  /// be open. An app where the person can hide this button shows the server's in its place.
  public struct AssistantToolbarToggle: View {
    @Binding private var isOn: Bool
    private let toolbarShowsTitles: Bool
    private let light: ((Date) -> AgentsLight?)?

    /// - Parameters:
    ///   - isOn: `AssistantSideColumnPane.assistant.isShown(column:pane:)`.
    ///   - toolbarShowsTitles: For a window whose toolbar writes each item's title under its
    ///     glyph (`windowToolbarLabelStyle(fixed: .titleAndIcon)`), which leaves the button
    ///     without the word of its own.
    ///   - light: The MCP server's light at a time given, `MCPStatus.assistantLight(_:)`
    ///     (`MCPKitUI`), on the glyph's corner while the column is away. Nil for an app with no
    ///     server.
    public init(
      isOn: Binding<Bool>, toolbarShowsTitles: Bool = false,
      light: ((Date) -> AgentsLight?)? = nil
    ) {
      _isOn = isOn
      self.toolbarShowsTitles = toolbarShowsTitles
      self.light = light
    }

    public var body: some View {
      if let light {
        // Redrawn every few seconds, for the light to go out once an agent has finished.
        TimelineView(.periodic(from: .now, by: 10)) { context in
          // Not while the column is open: the server's button in its header has the light, and a
          // dot can be lost on the colour of a button that is on.
          toggle(isOn ? nil : light(context.date))
        }
      } else {
        toggle(nil)
      }
    }

    private func toggle(_ light: AgentsLight?) -> some View {
      Toggle(isOn: $isOn) {
        if toolbarShowsTitles {
          Label {
            Text(localized("Assistant"))
          } icon: {
            glyph(light)
          }
        } else {
          // In words, since a glyph alone told nobody an assistant was there. A row rather than a
          // `Label`: a Mac toolbar draws one half of a label, whatever style it is given
          // (Calque, macOS 27, 2026-12-19).
          HStack(spacing: 5) {
            glyph(light)
            Text(localized("Assistant"))
          }
        }
      }
      .toggleStyle(.button)
      .help(help(light))
      // In the name rather than the value, which says whether the button is on.
      .accessibilityLabel(
        [localized("Assistant"), light?.summary].compactMap(\.self).joined(separator: ", ")
      )
      .accessibilityIdentifier("toolbar.assistant")
    }

    private func help(_ light: AgentsLight?) -> String {
      let action = isOn ? localized("Hide the assistant") : localized("Show the assistant")
      return [action, light?.summary].compactMap(\.self).joined(separator: " · ")
    }

    private func glyph(_ light: AgentsLight?) -> some View {
      image
        .overlay(alignment: .bottomTrailing) { if let light { AgentsLightDot(light) } }
        .padding(.trailing, 3)
    }

    @ViewBuilder private var image: some View {
      // AppKit toolbar items need the package symbol as an NSImage.
      if let image = AgentsGlyph.nsImage(pointSize: 16, weight: .medium) {
        Image(nsImage: image)
      } else {
        AgentsGlyph()
      }
    }
  }

  /// The toolbar's Inspector button, the pair of `AssistantToolbarToggle`: lit while the
  /// inspector is in the window's right column.
  public struct InspectorToolbarToggle: View {
    @Binding private var isOn: Bool

    /// - Parameter isOn: `AssistantSideColumnPane.inspector.isShown(column:pane:)`.
    public init(isOn: Binding<Bool>) { _isOn = isOn }

    public var body: some View {
      Toggle(isOn: $isOn) {
        Label(localized("Inspector"), systemImage: "sidebar.trailing")
      }
      .toggleStyle(.button)
      .help(isOn ? localized("Hide the inspector") : localized("Show the inspector"))
      .accessibilityIdentifier("toolbar.inspector")
    }
  }
#endif
