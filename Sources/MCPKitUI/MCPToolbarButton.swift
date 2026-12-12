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
    /// The client's setup, shown in place of the rest in the compact popover (`isCompact`),
    /// with a way back. In place rather than in a popover of its own: one opened from inside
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
            // With the window's own assistant beside it, the button is both: agents of the
            // person's own, and the one in the app.
            Text(assistant == nil ? localized("MCP Server") : localized("Agents"))
          } icon: {
            Image(systemName: "point.3.connected.trianglepath.dotted")
              .overlay(alignment: .bottomTrailing) { light(status) }
          }
        }
        .help(status.summary)
        .accessibilityValue(Text(status.summary))
        .accessibilityIdentifier("toolbar.mcp")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
          popover(status)
        }
        // Opened again, the popover starts from its first page.
        .onChange(of: isPresented) { showsSetup = false }
      }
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

    /// With the app's own assistant above it, the server's section keeps to a switch and its
    /// status: the guide, the client's setup and Settings become small buttons beside its
    /// title, so that the assistant, the one thing in the popover most people can use without
    /// an agent of their own, is not lost under the setup's text (Filiation, 2026-12-12).
    private var isCompact: Bool { assistant != nil }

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
      if isCompact, showsSetup, isAvailable, case .running(let port) = state {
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
          if isCompact {
            Spacer()
            headerButtons
          }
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
          if !isCompact, case .running(let port) = state {
            Divider()
            setup(port)
          }
        } else {
          unavailable()
        }
        if !isCompact || !isAvailable {
          Divider()
        }
        // A row of its own: beside the footer's button its title was cut ("Research with an
        // Ag…", Filiation, 2026-12-09). In the compact popover it is the header's question mark.
        if !isCompact, let guide {
          Button {
            isPresented = false
            // One hop later, once the popover has gone.
            Task { @MainActor in guide.action() }
          } label: {
            guide.title.frame(maxWidth: .infinity)
          }
          .accessibilityIdentifier("toolbar.mcp.guide")
        }
        // In the compact popover the header's gear opens Settings, so the footer is left only
        // for the server not on offer, where its title is the app's way to it ("See Pro…").
        if !isCompact || !isAvailable {
          HStack {
            Spacer()
            Button {
              isPresented = false
              openSettings()
            } label: {
              // The kit's words, or the app's key in the app's catalog.
              if isAvailable {
                Text(localized("MCP Server Settings…"))
              } else {
                Text(unavailableSettingsTitle)
              }
            }
          }
        }
      }
      .padding(16)
      .frame(width: 340)
    }
  }

  extension MCPToolbarButton {
    /// With a button in the popover, above its footer, that opens the app's guide
    /// (`MCPGuideSheet`): the popover closes first, since a sheet presented while a popover is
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
    /// subscription gives. The button's label becomes "Agents", for both, and the server's
    /// section turns compact: the guide, the client's setup and Settings move to small buttons
    /// beside its title, and the footer goes unless the server is not on offer.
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
