#if os(macOS) || targetEnvironment(macCatalyst)
  import MCPKitLoopback
  import SwiftUI

  /// A first task with an agent, on one page: turn the server on, choose what the agent may
  /// see, set a client up and hear it connect, then copy something to ask it.
  ///
  /// In the kit because every app's server is otherwise a switch and a configuration to paste
  /// somewhere, and nothing says what to ask once that is done. Not a mode: nothing about the
  /// app changes while the sheet is open or after, and it turns no switch by itself.
  ///
  /// What differs between apps comes in from outside: `title`, `starters` (the prompts, written
  /// for the app's own data), `setup` (as `MCPToolbarButton`'s), `access` (what the app lets
  /// an agent see: its own settings, drawn under the second step) and `unavailable` (what the
  /// first step says where the app does not offer the server: not bought, say).
  public struct MCPGuideSheet<Setup: View, Access: View, Unavailable: View>: View {
    private let title: Text
    private let isAvailable: Bool
    @Binding private var isEnabled: Bool
    @Binding private var allowsWrites: Bool
    private let state: LoopbackListener.State
    private let activity: MCPActivity
    private let starters: [MCPStarter]
    private let opening: MCPStarter.ID?
    private let setup: (Int) -> Setup
    private let access: () -> Access
    private let unavailable: () -> Unavailable

    @Environment(\.dismiss) private var dismiss
    @State private var copied: MCPStarter.ID?

    /// - Parameters:
    ///   - opening: The starter to draw first and marked, when the sheet was opened from
    ///     something it is about (a record with nothing transcribed, say).
    public init(
      title: Text, isAvailable: Bool = true, isEnabled: Binding<Bool>,
      allowsWrites: Binding<Bool>, state: LoopbackListener.State, activity: MCPActivity,
      starters: [MCPStarter], opening: MCPStarter.ID? = nil,
      @ViewBuilder setup: @escaping (_ port: Int) -> Setup,
      @ViewBuilder access: @escaping () -> Access,
      @ViewBuilder unavailable: @escaping () -> Unavailable
    ) {
      self.title = title
      self.isAvailable = isAvailable
      self._isEnabled = isEnabled
      self._allowsWrites = allowsWrites
      self.state = state
      self.activity = activity
      self.starters = starters
      self.opening = opening
      self.setup = setup
      self.access = access
      self.unavailable = unavailable
    }

    private var connection: MCPConnection { MCPConnection(state: state, activity: activity) }

    private var isRunning: Bool {
      if case .running = state { return true }
      return false
    }

    /// The starters, the one the sheet was opened for first.
    private var ordered: [MCPStarter] {
      guard let opening, let first = starters.first(where: { $0.id == opening }) else {
        return starters
      }
      return [first] + starters.filter { $0.id != opening }
    }

    public var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        title
          .font(.title2.weight(.semibold))
          .padding(20)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            step(1, localized("Turn the server on"), isDone: isAvailable && isRunning) {
              if isAvailable {
                Toggle(localized("Run the MCP server"), isOn: $isEnabled)
                  .toggleStyle(.switch)
                if isEnabled {
                  TimelineView(.periodic(from: .now, by: 10)) { context in
                    MCPStatusLabel(
                      status: MCPStatus(
                        isAvailable: true, isEnabled: true, state: state, activity: activity,
                        now: context.date), activity: activity)
                  }
                }
              } else {
                unavailable()
              }
            }
            Group {
              step(2, localized("Choose what the agent may see"), isDone: false) {
                access()
              }
              step(3, localized("Connect your agent"), isDone: connection.isConnected) {
                if case .running(let port) = state {
                  setup(port)
                  connectionLine
                } else {
                  caption(localized("Turn the server on to connect an agent."))
                }
                caption(
                  localized(
                    "The app brings no model: the agent is your own, on your own subscription."
                  ))
              }
              step(4, localized("Ask for something"), isDone: false) {
                ForEach(ordered) { starter in
                  starterRow(starter)
                }
              }
            }
            .disabled(!isAvailable)
            .opacity(isAvailable ? 1 : 0.5)
          }
          .padding(20)
        }
        Divider()
        HStack {
          Spacer()
          Button(localized("Done")) { dismiss() }
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
      }
      .frame(width: 540)
      .frame(minHeight: 420, idealHeight: 640, maxHeight: 720)
      .accessibilityIdentifier("mcp.guide")
    }

    private func step<Content: View>(
      _ number: Int, _ title: String, isDone: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Image(systemName: isDone ? "checkmark.circle.fill" : "\(number).circle")
          .font(.title3)
          .foregroundStyle(isDone ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
          .accessibilityLabel(isDone ? localized("Done") : String(number))
        VStack(alignment: .leading, spacing: 10) {
          Text(title).font(.headline)
          content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }

    @ViewBuilder private var connectionLine: some View {
      switch connection {
      case .notListening:
        EmptyView()
      case .waiting:
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Text(localized("Waiting for an agent…")).foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("mcp.guide.waiting")
      case .connected(let client):
        Label {
          if let client {
            Text(localized("\(client) connected"))
          } else {
            Text(localized("An agent is connected"))
          }
        } icon: {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
        .accessibilityIdentifier("mcp.guide.connected")
      }
    }

    private func starterRow(_ starter: MCPStarter) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .firstTextBaseline) {
          VStack(alignment: .leading, spacing: 2) {
            Text(starter.title).fontWeight(.medium)
            caption(starter.detail)
          }
          Spacer(minLength: 12)
          Button {
            copy(starter.prompt)
            copied = starter.id
          } label: {
            Label(
              copied == starter.id ? localized("Copied") : localized("Copy Prompt"),
              systemImage: copied == starter.id ? "checkmark" : "doc.on.doc")
          }
          .task(id: copied) {
            guard copied == starter.id else { return }
            try? await Task.sleep(for: .seconds(2))
            if copied == starter.id { copied = nil }
          }
        }
        if starter.needsWrites, !allowsWrites {
          Toggle(isOn: $allowsWrites) {
            Text(localized("Allow writes"))
            Text(localized("This one changes your data. Each change is a step of Undo."))
          }
          .toggleStyle(.switch)
          .controlSize(.small)
        }
      }
      .padding(10)
      .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
      .overlay {
        if starter.id == opening {
          RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 1)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("mcp.guide.starter.\(starter.id)")
    }

    private func caption(_ text: String) -> some View {
      Text(text)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func copy(_ text: String) {
      #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      #else
        UIPasteboard.general.string = text
      #endif
    }
  }

  extension MCPGuideSheet where Unavailable == EmptyView {
    /// For an app that offers the server to everybody.
    public init(
      title: Text, isEnabled: Binding<Bool>, allowsWrites: Binding<Bool>,
      state: LoopbackListener.State, activity: MCPActivity, starters: [MCPStarter],
      opening: MCPStarter.ID? = nil,
      @ViewBuilder setup: @escaping (_ port: Int) -> Setup,
      @ViewBuilder access: @escaping () -> Access
    ) {
      self.init(
        title: title, isAvailable: true, isEnabled: isEnabled, allowsWrites: allowsWrites,
        state: state, activity: activity, starters: starters, opening: opening, setup: setup,
        access: access, unavailable: { EmptyView() })
    }
  }
#endif
