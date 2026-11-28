import Foundation

/// A loopback MCP server, as a client config should name it.
public struct WiredServer: Hashable, Sendable {
  /// The key the entry is filed under. It becomes part of every tool name a model reads —
  /// `mcp__<key>__<tool>` — so it should be the app's short name and nothing more.
  public let key: String
  public let url: String
  public let token: String
  /// Appended to the config's file name for the backup of its previous contents.
  public let backupSuffix: String

  public init(key: String, url: String, token: String, backupSuffix: String? = nil) {
    self.key = key
    self.url = url
    self.token = token
    self.backupSuffix = backupSuffix ?? "\(key)-backup"
  }

  /// The entry at `key` is ours when it is filed under our key and reaches a loopback URL.
  ///
  /// Both halves. The key alone would claim a hand-written `armada` that runs something else;
  /// the URL alone would claim every other app on this package, since they all serve
  /// `http://127.0.0.1:<port>/mcp`. The port and token are deliberately not compared: an entry
  /// left behind by an old port or a regenerated token is ours, and it is the one most worth
  /// updating.
  public func owns(key: String, entry: [String: Any]) -> Bool {
    guard key == self.key, let url = entry["url"] as? String else { return false }
    return WiringMerge.isLoopback(url)
  }
}

public enum WiringStatus: Equatable, Sendable {
  case notInstalled
  case notConfigured
  case configured
  /// Ours, but reaching another port or carrying another token. Configure fixes it.
  case stale(String?)
  /// Somebody else's server is under our key. Carries where it points.
  case taken(String?)
  case unreadable(String)
}

public enum WiringError: LocalizedError, Equatable {
  /// Nothing was written. The recovery is a decision, not a retry: `configure(force:)`.
  case taken(client: String, key: String)
  /// A `WiringScope.claudeProject` change against a client other than Claude Code.
  case unsupportedScope(client: String)

  public var errorDescription: String? {
    switch self {
    case .taken(let client, let key):
      return
        "\(client)'s config already has an entry named '\(key)' that points somewhere else. "
        + "Nothing was changed."
    case .unsupportedScope(let client):
      return "\(client)'s config has no per-folder servers. Nothing was changed."
    }
  }
}

// MARK: - Operations

extension WiringClient {

  /// The entry this client is given for `server`. `entry(for: .http(…))`, kept by name.
  public func entry(for server: WiredServer) -> [String: Any] {
    entry(for: .http(url: server.url, token: server.token))
  }

  /// Read from the file on every call, and cached nowhere: the file belongs to another
  /// application, and any cached answer is one it can make stale.
  public func status(of server: WiredServer) -> WiringStatus {
    guard isInstalled else { return .notInstalled }
    let current: [String: Any]
    do { current = try servers() } catch { return .unreadable(error.localizedDescription) }
    switch WiringMerge.state(
      of: current, key: server.key, expected: entry(for: server), owns: server.owns)
    {
    case .missing: return .notConfigured
    case .matches: return .configured
    case .stale(let found): return .stale(found)
    case .foreign(let found): return .taken(found)
    }
  }

  /// Whether the config holds an entry of ours at all, current or not.
  ///
  /// The gate for rewriting a config unasked — after a token is regenerated, say. Wiring a
  /// client is somebody's decision; keeping a wired one current is not a way to make it for
  /// them.
  public func isWired(_ server: WiredServer) -> Bool {
    guard let current = try? servers() else { return false }
    return current.contains { key, value in
      guard let entry = value as? [String: Any] else { return false }
      return server.owns(key: key, entry: entry)
    }
  }

  /// Add or update our entry. Returns the backup's URL when the file existed and changed.
  ///
  /// `force` overwrites somebody else's entry under our key, and is the answer to
  /// `WiringError.taken` and nothing else.
  @discardableResult
  public func configure(_ server: WiredServer, force: Bool = false) throws -> URL? {
    try apply(
      WiringChange(
        upserting: [server.key: entry(for: server)], owns: server.owns,
        backupSuffix: server.backupSuffix),
      force: force)
  }

  /// Every entry of ours out of the config. A file that does not exist is nothing to do.
  @discardableResult
  public func unwire(_ server: WiredServer) throws -> URL? {
    try apply(
      WiringChange(removing: .allOwned, owns: server.owns, backupSuffix: server.backupSuffix))
  }
}
