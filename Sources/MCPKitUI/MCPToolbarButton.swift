#if os(macOS) || targetEnvironment(macCatalyst)
  import MCPKitActivity
  import MCPKitLoopback
  import SwiftUI

  /// A toolbar button for an app's MCP server, with a light, and a popover holding the switch,
  /// the status and a way to set a client up.
  ///
  /// In the kit because the server is otherwise two levels into Settings in every app, where
  /// nobody who does not already know it is there looks, and because the light means the same
  /// in each: none while nothing listens, green while it does, pulsing once at each request,
  /// orange when a request was turned away for its token, red when it failed.
  ///
  /// With an `AgentActivityStore` in the environment, the popover lists the tasks agents report
  /// on (`AgentActivityList`), a row showing its task again in the window.
  ///
  /// What differs between apps comes in from outside: `setup` is the section drawn once the
  /// server listens (`MCPCopySetup` in a sandboxed app, its own client rows in one that may
  /// write their configs), `unavailable` is what the popover says when the app does not offer
  /// the server (not bought, say), `status` is the line under the switch while it is on
  /// (`MCPStatusLabel` unless the app words its own), and `openSettings` turns Settings to the
  /// right pane.
  ///
  /// The status is held as an `AnyView`, not as a third type parameter, so that an app which
  /// spells the type out (`MCPToolbarButton<MCPCopySetup, EmptyView>`) still compiles.
  public struct MCPToolbarButton<Setup: View, Unavailable: View>: View {
    private let isAvailable: Bool
    @Binding private var isEnabled: Bool
    private let state: LoopbackListener.State
    private let activity: MCPActivity
    private let access: Text?
    private let unavailableSettingsTitle: LocalizedStringKey
    private let openSettings: () -> Void
    private let setup: (Int) -> Setup
    private let unavailable: () -> Unavailable
    private let statusView: (MCPStatus) -> AnyView
    private var guide: (title: Text, action: () -> Void)?
    private var assistant: (title: Text, detail: Text?, action: () -> Void)?

    @State private var isPresented = false
    /// The client's setup, shown in place of the rest of the popover, with a way back. In place rather than in a popover of its own: one opened from inside
    /// this one lays itself over it, the assistant hidden under it and no arrow to say where
    /// it came from (Filiation, 2026-12-12).
    @State private var showsSetup = false
    /// The tasks agents report on, listed in the popover when the app puts its store in the
    /// environment (`.environment(store)`): an environment value rather than a parameter, so
    /// no app's call changes.
    @Environment(AgentActivityStore.self) private var agentActivity: AgentActivityStore?

    /// - Parameters:
    ///   - access: A line under the status on what an agent may do, which the app words for
    ///     its own data and its write switch.
    ///   - unavailableSettingsTitle: The footer button's title while the server is not
    ///     available, such as "See Pro…"; `openSettings` runs either way. The app's key, looked
    ///     up in its catalog. The default is the kit's "Settings…", already translated from
    ///     its own catalog and handed over as a key the app's catalog does not hold, so it
    ///     draws as it is.
    ///   - status: The server's state in the app's own words, drawn under the switch while it
    ///     is on, for an app whose server does not behave as `MCPStatusLabel` says (it starts
    ///     before any window, say) or whose words are its own. Drawn only while the switch is
    ///     on, so handed `.starting`, `.listening`, `.working`, `.turnedAway` or `.failed`,
    ///     never `.off` or `.unavailable`; redrawn as the light is.
    public init<Status: View>(
      isAvailable: Bool = true, isEnabled: Binding<Bool>, state: LoopbackListener.State,
      activity: MCPActivity, access: Text? = nil,
      unavailableSettingsTitle: LocalizedStringKey = LocalizedStringKey(localized("Settings…")),
      openSettings: @escaping () -> Void,
      @ViewBuilder status: @escaping (MCPStatus) -> Status,
      @ViewBuilder setup: @escaping (_ port: Int) -> Setup,
      @ViewBuilder unavailable: @escaping () -> Unavailable
    ) {
      self.isAvailable = isAvailable
      self._isEnabled = isEnabled
      self.state = state
      self.activity = activity
      self.access = access
      self.unavailableSettingsTitle = unavailableSettingsTitle
      self.openSettings = openSettings
      self.setup = setup
      self.unavailable = unavailable
      self.statusView = { AnyView(status($0)) }
    }

    public var body: some View {
      // Redrawn every few seconds, to let the light settle back from working to listening.
      TimelineView(.periodic(from: .now, by: 10)) { context in
        let status = MCPStatus(
          isAvailable: isAvailable, isEnabled: isEnabled, state: state, activity: activity,
          now: context.date)
        Button {
          isPresented.toggle()
        } label: {
          Label {
            // With the app's own assistant behind it, the button says so, in words: the
            // server's glyph alone told nobody an assistant was there.
            Text(assistant == nil ? localized("MCP Server") : localized("Assistant"))
          } icon: {
            glyph
              .overlay(alignment: .bottomTrailing) { light(status) }
          }
          .labelStyle(ToolbarLabelStyle(showsTitle: assistant != nil))
        }
        .help(help(status))
        // The server's, whatever the title: each summary names the server or an agent.
        .accessibilityValue(Text(status.summary))
        .accessibilityIdentifier("toolbar.mcp")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
          popover(status)
        }
        // Opened again, the popover starts from its first page.
        .onChange(of: isPresented) { showsSetup = false }
      }
    }

    /// The server's triangle of nodes, its head a sparkle once the app has an assistant
    /// (`agents.sparkle`, drawn in `design/glyphs`), the sparkle in the accent. The stock
    /// symbol where the asset catalogue was not compiled, as under `swift build`, rather
    /// than a button with nothing in it.
    @ViewBuilder private var glyph: some View {
      if assistant != nil, AgentsGlyph.isBundled {
        Image(AgentsGlyph.name, bundle: .module)
          .symbolRenderingMode(.palette)
          .foregroundStyle(.primary, .tint)
      } else {
        Image(systemName: "point.3.connected.trianglepath.dotted")
      }
    }

    /// The tooltip: the server's status, after the assistant's name when the title is the
    /// assistant's, so that the light is not read as the assistant's.
    private func help(_ status: MCPStatus) -> String {
      assistant == nil ? status.summary : "\(localized("Assistant")) · \(status.summary)"
    }

    @ViewBuilder private func light(_ status: MCPStatus) -> some View {
      if let tint = status.tint {
        Image(systemName: "circle.fill")
          .font(.system(size: 7))
          .foregroundStyle(tint)
          // Once for each request served, never for as long as the status reads working: an
          // effect still running inside an `NSToolbar` item has AppKit lay the whole toolbar out
          // again at every frame, about a third of a core for a 7-point dot, and with an agent
          // asking every minute or two it never stopped (Maquette, 2026-11-26).
          .symbolEffect(.pulse, options: .nonRepeating, value: activity.lastServed)
          .offset(x: 3, y: 3)
      }
    }

    /// The server's section keeps to a switch and its status: the guide, the client's setup
    /// and Settings are small buttons beside its title, the setup a page of its own. First so
    /// that an app's assistant above it was not lost under the setup's text (Filiation,
    /// 2026-12-12), then for every app, the setup being a thing done once and the switch every
    /// day (Pochette, 2026-12-13).
    @ViewBuilder private var headerButtons: some View {
      HStack(spacing: 10) {
        if let guide {
          Button {
            isPresented = false
            // One hop later, once the popover has gone.
            Task { @MainActor in guide.action() }
          } label: {
            Image(systemName: "questionmark.circle")
          }
          .help(guide.title)
          .accessibilityLabel(guide.title)
          .accessibilityIdentifier("toolbar.mcp.guide")
        }
        if isAvailable, case .running = state {
          Button {
            showsSetup = true
          } label: {
            Image(systemName: "doc.on.clipboard")
          }
          .help(localized("Set Up a Client"))
          .accessibilityLabel(localized("Set Up a Client"))
          .accessibilityIdentifier("toolbar.mcp.setup")
        }
        if isAvailable {
          Button {
            isPresented = false
            openSettings()
          } label: {
            Image(systemName: "gearshape")
          }
          .help(localized("MCP Server Settings…"))
          .accessibilityLabel(localized("MCP Server Settings…"))
          .accessibilityIdentifier("toolbar.mcp.settings")
        }
      }
      .buttonStyle(.borderless)
      .foregroundStyle(.secondary)
    }

    @ViewBuilder private func popover(_ status: MCPStatus) -> some View {
      if showsSetup, isAvailable, case .running(let port) = state {
        setupPage(port)
      } else {
        mainPage(status)
      }
    }

    private func setupPage(_ port: Int) -> some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Button {
            showsSetup = false
          } label: {
            Image(systemName: "chevron.backward")
          }
          .buttonStyle(.borderless)
          .help(localized("MCP Server"))
          .accessibilityLabel(localized("MCP Server"))
          .accessibilityIdentifier("toolbar.mcp.setup.back")
          Text(localized("Set Up a Client"))
            .font(.headline)
        }
        setup(port)
      }
      .padding(16)
      .frame(width: 340)
    }

    private func mainPage(_ status: MCPStatus) -> some View {
      VStack(alignment: .leading, spacing: 12) {
        if let assistant {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "sparkles")
              .foregroundStyle(.secondary)
            Text(localized("Assistant"))
              .font(.headline)
          }
          Button {
            isPresented = false
            // One hop later, once the popover has gone, as for the guide.
            Task { @MainActor in assistant.action() }
          } label: {
            assistant.title.frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("toolbar.mcp.assistant")
          if let detail = assistant.detail {
            detail
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          Divider()
        }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: "point.3.connected.trianglepath.dotted")
            .foregroundStyle(.secondary)
          Text(localized("MCP Server"))
            .font(.headline)
          Spacer()
          headerButtons
        }
        if isAvailable {
          Toggle(localized("Run the MCP server"), isOn: $isEnabled)
            .toggleStyle(.switch)
          if isEnabled {
            statusView(status)
            if let access {
              access
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          if let agentActivity, agentActivity.isShown, !agentActivity.tasks.isEmpty {
            Divider()
            AgentActivityList(store: agentActivity)
          }
        } else {
          unavailable()
        }
        // The header's gear opens Settings, so the footer is left only for the server not on
        // offer, where its title is the app's way to it ("See Pro…").
        if !isAvailable {
          Divider()
          HStack {
            Spacer()
            Button {
              isPresented = false
              openSettings()
            } label: {
              // The app's key in the app's catalog.
              Text(unavailableSettingsTitle)
            }
          }
        }
      }
      .padding(16)
      .frame(width: 340)
    }
  }

  /// The kit's own symbol for a button that is both the MCP server and the app's assistant.
  enum AgentsGlyph {
    static let name = "agents.sparkle"

    /// Whether this module's bundle holds the compiled symbol. Looked up once.
    static let isBundled: Bool = {
      #if targetEnvironment(macCatalyst)
        UIImage(named: name, in: .module, with: nil) != nil
      #else
        Bundle.module.image(forResource: name) != nil
      #endif
    }()
  }

  /// Icon only, as a toolbar draws a button, or the icon with its title beside it.
  private struct ToolbarLabelStyle: LabelStyle {
    let showsTitle: Bool

    func makeBody(configuration: Configuration) -> some View {
      if showsTitle {
        Label(configuration).labelStyle(.titleAndIcon)
      } else {
        Label(configuration).labelStyle(.automatic)
      }
    }
  }

  extension MCPToolbarButton {
    /// With a question mark beside the server's title that opens the app's guide
    /// (`MCPGuideSheet`), its title the button's help: the popover closes first, since a sheet presented while a popover is
    /// still up is often dropped. `title` is the app's, such as "Research with an Agent…".
    public func guide(_ title: Text, action: @escaping () -> Void) -> Self {
      var copy = self
      copy.guide = (title, action)
      return copy
    }
  }

  extension MCPToolbarButton {
    /// With the app's own assistant above the server (`MCPKitAssistant`): a button that opens
    /// it, such as "Ask Filiation…", and a line under it, such as the allowance left or what a
    /// subscription gives. The button then shows its title, "Assistant", beside the kit's
    /// `agents.sparkle` glyph.
    public func assistant(_ title: Text, detail: Text? = nil, action: @escaping () -> Void) -> Self
    {
      var copy = self
      copy.assistant = (title, detail, action)
      return copy
    }
  }

  extension MCPToolbarButton {
    /// With the kit's status line, `MCPStatusLabel`.
    public init(
      isAvailable: Bool = true, isEnabled: Binding<Bool>, state: LoopbackListener.State,
      activity: MCPActivity, access: Text? = nil,
      unavailableSettingsTitle: LocalizedStringKey = LocalizedStringKey(localized("Settings…")),
      openSettings: @escaping () -> Void,
      @ViewBuilder setup: @escaping (_ port: Int) -> Setup,
      @ViewBuilder unavailable: @escaping () -> Unavailable
    ) {
      self.init(
        isAvailable: isAvailable, isEnabled: isEnabled, state: state, activity: activity,
        access: access, unavailableSettingsTitle: unavailableSettingsTitle,
        openSettings: openSettings,
        status: { MCPStatusLabel(status: $0, activity: activity) },
        setup: setup, unavailable: unavailable)
    }
  }

  extension MCPToolbarButton where Unavailable == EmptyView {
    /// For an app that offers the server to everybody, and words its status itself.
    public init<Status: View>(
      isEnabled: Binding<Bool>, state: LoopbackListener.State, activity: MCPActivity,
      access: Text? = nil, openSettings: @escaping () -> Void,
      @ViewBuilder status: @escaping (MCPStatus) -> Status,
      @ViewBuilder setup: @escaping (_ port: Int) -> Setup
    ) {
      self.init(
        isAvailable: true, isEnabled: isEnabled, state: state, activity: activity,
        access: access, openSettings: openSettings, status: status, setup: setup,
        unavailable: { EmptyView() })
    }

    /// For an app that offers the server to everybody.
    public init(
      isEnabled: Binding<Bool>, state: LoopbackListener.State, activity: MCPActivity,
      access: Text? = nil, openSettings: @escaping () -> Void,
      @ViewBuilder setup: @escaping (_ port: Int) -> Setup
    ) {
      self.init(
        isAvailable: true, isEnabled: isEnabled, state: state, activity: activity,
        access: access, openSettings: openSettings,
        status: { MCPStatusLabel(status: $0, activity: activity) }, setup: setup,
        unavailable: { EmptyView() })
    }
  }
#endif
