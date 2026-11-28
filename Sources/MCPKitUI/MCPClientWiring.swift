#if os(macOS) || targetEnvironment(macCatalyst)
  import Foundation
  import MCPKitWiring
  import Observation
  import os

  /// Writes an app's loopback server into the MCP clients on this Mac, and takes it back out:
  /// the step between "the server is on" and "an agent can reach it", which used to be a
  /// configuration to copy and paste.
  ///
  /// Everything about touching another application's file is `MCPKitWiring`'s. What is here is
  /// the policy every app on the kit otherwise writes again: which clients, what status each
  /// one reads, and when a config may be rewritten without anyone pressing a button.
  ///
  /// **Kept current unasked, only where it is safe.** Regenerating the token or moving the port
  /// breaks every client still holding the old values, so `rewire()` updates each config that
  /// already holds a stale entry of ours, and never one that has none. Pass `autoRewires: false`
  /// for a build that shares its key with another copy of the app but not its token — a Debug
  /// build whose Keychain item is its own, writing the same `armada` key the installed app
  /// does, would point the real clients at a token the installed app does not have. A build
  /// with its own key (`drakar-dev`) can keep rewiring on.
  ///
  /// Statuses are read off disk on every call and cached nowhere. `revision` is bumped on every
  /// write made here, which is how a view reading a status learns the file changed.
  @MainActor
  @Observable
  public final class MCPClientWiring {
    /// The app's name, in the sentences a row shows.
    public let appName: String
    /// The key the entry is filed under.
    public let key: String
    public let backupSuffix: String
    public let autoRewires: Bool

    public private(set) var revision = 0

    @ObservationIgnored private let listClients: @MainActor () -> [WiringClient]
    @ObservationIgnored private let url: @MainActor () -> String
    @ObservationIgnored private let token: @MainActor () -> String?
    @ObservationIgnored private let tokenProblem: @MainActor () -> String?
    @ObservationIgnored private let logger: Logger

    /// - Parameters:
    ///   - clients: the rows to show, read on every redraw. Clients that take no URL are
    ///     dropped from it, since this writes nothing else. The default is every installed
    ///     client in `WiringClient.catalog(home:)`.
    ///   - url: the address to write, from the stored port rather than the bound one, so it
    ///     matches the listener the switch will start.
    ///   - token: the bearer token, `nil` or empty when the Keychain refused it. An entry
    ///     without one would reach the server and be turned away at the door, so nothing is
    ///     written then.
    ///   - tokenProblem: why there is no token, when the app knows better than the default
    ///     sentence.
    public init(
      appName: String, key: String, backupSuffix: String? = nil, autoRewires: Bool,
      subsystem: String,
      clients: @escaping @MainActor () -> [WiringClient] = MCPClientWiring.installedClients,
      url: @escaping @MainActor () -> String,
      token: @escaping @MainActor () -> String?,
      tokenProblem: @escaping @MainActor () -> String? = { nil }
    ) {
      self.appName = appName
      self.key = key
      self.backupSuffix = backupSuffix ?? "\(key)-backup"
      self.autoRewires = autoRewires
      self.listClients = clients
      self.url = url
      self.token = token
      self.tokenProblem = tokenProblem
      self.logger = Logger(subsystem: subsystem, category: "wiring")
    }

    /// Every client in the catalog that takes a URL and is installed on this Mac.
    public static func installedClients() -> [WiringClient] {
      WiringClient.catalog(home: URL.homeDirectory)
        .filter { $0.acceptsHTTP && $0.isInstalled }
    }

    public var clients: [WiringClient] { listClients().filter(\.acceptsHTTP) }

    /// The entry as it should read now, or `nil` with no token to put in it.
    public var server: WiredServer? {
      guard let token = token(), !token.isEmpty else { return nil }
      return WiredServer(key: key, url: url(), token: token, backupSuffix: backupSuffix)
    }

    /// Why Configure is off.
    public var unavailableReason: String {
      tokenProblem()
        ?? localized("\(appName) has no token to write, because the Keychain refused it.")
    }

    public func status(of client: WiringClient) -> WiringStatus {
      // Read so a view calling this redraws after a write; the answer itself comes off disk.
      _ = revision
      guard let server else { return .unreadable(unavailableReason) }
      return client.status(of: server)
    }

    /// Whether the client's file holds an entry of ours, current or not. Answered with no token
    /// too, so a row can still offer Remove while the Keychain is refusing it.
    public func holdsEntry(in client: WiringClient) -> Bool {
      _ = revision
      return client.isWired(
        WiredServer(key: key, url: "", token: "", backupSuffix: backupSuffix))
    }

    public func configure(_ client: WiringClient, force: Bool = false) throws {
      guard let server else { throw Unavailable(message: unavailableReason) }
      try client.configure(server, force: force)
      revision += 1
      logger.info("configured \(client.displayName, privacy: .public)")
    }

    /// Needs no token: ownership is the key and a loopback URL, so an entry can be taken out
    /// even while the Keychain is refusing to say what the token is.
    public func remove(_ client: WiringClient) throws {
      try client.unwire(
        server ?? WiredServer(key: key, url: "", token: "", backupSuffix: backupSuffix))
      revision += 1
      logger.info(
        "removed \(self.key, privacy: .public) from \(client.displayName, privacy: .public)")
    }

    public func reveal(_ client: WiringClient) { client.reveal() }

    /// Update every client whose entry is ours and out of date. Call it after the token is
    /// regenerated or the port changes.
    ///
    /// Silent: a config that is locked or unreadable is not a reason to fail a token
    /// regeneration, so each outcome goes to the log and the rows go on reporting what each
    /// file actually holds.
    public func rewire() {
      guard autoRewires, let server else { return }
      for client in clients {
        // `stale` is only ever an entry of ours, so a client nobody configured is never touched.
        guard case .stale = client.status(of: server) else { continue }
        do {
          try client.configure(server)
          revision += 1
          logger.info(
            "updated \(client.displayName, privacy: .public) to the current port and token")
        } catch {
          logger.error(
            "left \(client.displayName, privacy: .public) unchanged: \(error.localizedDescription, privacy: .public)"
          )
        }
      }
    }

    struct Unavailable: LocalizedError {
      let message: String
      var errorDescription: String? { message }
    }
  }
#endif
