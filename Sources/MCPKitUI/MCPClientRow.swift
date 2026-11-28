#if os(macOS) || targetEnvironment(macCatalyst)
  import MCPKitWiring
  import SwiftUI

  #if os(macOS)
    import AppKit
  #endif

  /// One MCP client in an app's MCP settings: what its config says about the server, and the
  /// button that changes it.
  ///
  /// The status is read off the client's file on every redraw rather than kept — see
  /// `MCPClientWiring.status(of:)` — so the row cannot go on showing an answer that the app's
  /// own last write has since contradicted. Drawn as a `LabeledContent`, to sit in a grouped
  /// `Form` section:
  ///
  /// ```swift
  /// Section("Clients") {
  ///   ForEach(wiring.clients) { MCPClientRow(client: $0, wiring: wiring) }
  /// }
  /// ```
  public struct MCPClientRow<Icon: View>: View {
    private let client: WiringClient
    private let wiring: MCPClientWiring
    private let icon: Icon

    @State private var failure: String?
    @State private var confirmsReplace = false

    /// `icon` stands in for the client's own, for an app that draws some clients its own way
    /// (Claude Code has no app, so an app may lend it a Claude glyph).
    public init(
      client: WiringClient, wiring: MCPClientWiring, @ViewBuilder icon: () -> Icon
    ) {
      self.client = client
      self.wiring = wiring
      self.icon = icon()
    }

    public var body: some View {
      let status = wiring.status(of: client)
      LabeledContent {
        HStack(spacing: 8) { actions(for: status) }
      } label: {
        HStack(spacing: 8) {
          icon.frame(width: 20, height: 20)
          VStack(alignment: .leading, spacing: 2) {
            // A name, in every language.
            Text(verbatim: client.displayName)
            Text(summary(of: status))
              .font(.caption)
              .foregroundStyle(tint(of: status))
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
      }
      .help(
        client.note
          ?? (client.configURL.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
      )
      .contextMenu {
        Button(localized("Reveal in Finder")) { wiring.reveal(client) }
      }
      .alert(
        localized("Replace the existing “\(wiring.key)” entry?"), isPresented: $confirmsReplace
      ) {
        Button(localized("Replace"), role: .destructive) {
          perform { try wiring.configure(client, force: true) }
        }
        Button(localized("Cancel"), role: .cancel) {}
      } message: {
        Text(replaceMessage)
      }
      .alert(
        localized("Couldn’t change \(client.displayName)"),
        isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
      ) {
        Button(localized("OK"), role: .cancel) {}
      } message: {
        Text(failure ?? "")
      }
    }

    private var replaceMessage: String {
      let name = client.displayName
      let key = wiring.key
      let app = wiring.appName
      let suffix = wiring.backupSuffix
      return localized(
        "\(name) already has a server named \(key) that \(app) did not add. Replacing it removes that server from \(name). The previous file is kept beside it with an .\(suffix) suffix."
      )
    }

    @ViewBuilder private func actions(for status: WiringStatus) -> some View {
      let noServer = wiring.server == nil
      switch status {
      case .notConfigured:
        Button(localized("Configure")) { perform { try wiring.configure(client) } }
          .disabled(noServer)
      case .configured:
        Button(localized("Remove")) { perform { try wiring.remove(client) } }
      case .stale:
        Button(localized("Update")) { perform { try wiring.configure(client) } }
          .disabled(noServer)
        Button(localized("Remove")) { perform { try wiring.remove(client) } }
      case .taken:
        Button(localized("Replace…")) { confirmsReplace = true }
          .disabled(noServer)
      case .unreadable, .notInstalled:
        Button(localized("Reveal")) { wiring.reveal(client) }
        // With no token every status reads unreadable, but taking our entry out needs none.
        if noServer, wiring.holdsEntry(in: client) {
          Button(localized("Remove")) { perform { try wiring.remove(client) } }
        }
      }
    }

    private func summary(of status: WiringStatus) -> String {
      let key = wiring.key
      switch status {
      case .notInstalled: return localized("Not installed")
      case .notConfigured: return localized("Not configured")
      case .configured: return localized("Configured")
      case .stale: return localized("Configured with an old port or token")
      case .taken(let found?): return localized("Another server is named \(key): \(found)")
      case .taken(nil): return localized("Another server is named \(key)")
      case .unreadable(let why): return why
      }
    }

    private func tint(of status: WiringStatus) -> Color {
      switch status {
      case .configured: .green
      case .stale, .taken: .orange
      case .unreadable: .red
      case .notInstalled, .notConfigured: .secondary
      }
    }

    private func perform(_ change: () throws -> Void) {
      do { try change() } catch { failure = error.localizedDescription }
    }
  }

  extension MCPClientRow where Icon == MCPClientIcon {
    /// The row with the client's own app icon, or its SF Symbol where it has none.
    public init(client: WiringClient, wiring: MCPClientWiring) {
      self.init(client: client, wiring: wiring) { MCPClientIcon(client: client) }
    }
  }

  /// A client's app icon where LaunchServices finds its app, and its SF Symbol otherwise — a
  /// CLI, an app not on this Mac, and Mac Catalyst, which has no way to draw another app's icon.
  public struct MCPClientIcon: View {
    private let client: WiringClient

    public init(client: WiringClient) { self.client = client }

    public var body: some View {
      #if os(macOS)
        if let app = client.applicationURL {
          Image(nsImage: NSWorkspace.shared.icon(forFile: app.path(percentEncoded: false)))
            .resizable()
        } else {
          symbol
        }
      #else
        symbol
      #endif
    }

    private var symbol: some View {
      Image(systemName: client.symbol).foregroundStyle(.secondary)
    }
  }
#endif
