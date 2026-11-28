import Foundation

/// How an entry reaches a server: a loopback URL with a bearer token, or a command the client
/// spawns — a stdio bridge into the app, for the clients that take nothing else.
public enum WiringReach: Hashable, Sendable {
  case http(url: String, token: String)
  case command(path: String, args: [String] = [], env: [String: String] = [:])
}

/// Which servers object in the file a change is about.
public enum WiringScope: Hashable, Sendable {
  /// The client's own: `rootKey` at the top of its file.
  case user
  /// One folder's block in Claude Code's file, `projects["<folder>"].mcpServers`: what
  /// `claude mcp add --scope local` writes, read by every session opened in that folder and
  /// by no other. JSON only, and only meaningful for a Claude Code client. The folder is an
  /// absolute path, spelled as Claude Code spells it — no trailing slash.
  case claudeProject(folder: String)
}

/// One write to a client's config: the entries to put in, the ones to take out, and the rule
/// that says which entries are ours.
///
/// Several keys at once, for an app that serves more than one server — a gateway with a key per
/// profile, an app with a key per surface. `WiredServer` is the one-key case.
public struct WiringChange {
  public enum Removal {
    /// These keys, each only if it holds an entry of ours.
    case keys(Set<String>)
    /// Every entry of ours, whatever its key.
    case allOwned
  }

  /// Key to entry, as `WiringClient.entry(for:)` builds them. An entry of ours already under a
  /// key keeps the keys it has that are not `WiringMerge.ownedKeys`; anything else there is
  /// replaced, which `apply` refuses unless forced.
  public var upserting: [String: [String: Any]]
  public var removing: Removal
  public var owns: WiringMerge.Ownership
  /// Appended to the config's file name for the backup of its previous contents.
  public var backupSuffix: String
  public var scope: WiringScope

  public init(
    upserting: [String: [String: Any]] = [:], removing: Removal = .keys([]),
    owns: @escaping WiringMerge.Ownership, backupSuffix: String, scope: WiringScope = .user
  ) {
    self.upserting = upserting
    self.removing = removing
    self.owns = owns
    self.backupSuffix = backupSuffix
    self.scope = scope
  }
}

extension WiringClient {

  /// The entry this client is given for `reach`, in the dialect its file speaks.
  ///
  /// Codex has no `type` — a `url` is what makes an entry streamable HTTP there — and its
  /// headers key takes a literal, which is what makes wiring it possible at all. A command is
  /// spelled with the same three keys in every file.
  public func entry(for reach: WiringReach) -> [String: Any] {
    switch reach {
    case .http(let url, let token):
      let headers = ["Authorization": "Bearer \(token)"]
      switch format {
      case .json: return ["type": "http", "url": url, "headers": headers]
      case .toml: return ["url": url, "http_headers": headers]
      }
    case .command(let path, let args, let env):
      var entry: [String: Any] = ["command": path, "args": args]
      if !env.isEmpty { entry["env"] = env }
      return entry
    }
  }

  /// The servers object `scope` names, read from the file now. Empty when the file does not
  /// exist. Cached nowhere: the file belongs to another application.
  public func servers(in scope: WiringScope = .user) throws -> [String: Any] {
    try load(scope).servers
  }

  /// Make `change`, in one read and one write. Returns the backup's URL when the file existed
  /// and changed, `nil` when nothing needed writing.
  ///
  /// Refused with `WiringError.taken` when a key being written holds an entry that is not ours,
  /// unless `force`. Retried once from the start if the file changed between the read and the
  /// write, so the second pass re-runs that check against whatever arrived.
  @discardableResult
  public func apply(_ change: WiringChange, force: Bool = false) throws -> URL? {
    try retryingIfChanged {
      let loaded = try load(change.scope)
      let before = loaded.servers
      if !force,
        let taken = WiringMerge.collisions(
          servers: before, keys: Array(change.upserting.keys), owns: change.owns
        ).first
      {
        throw WiringError.taken(client: displayName, key: taken)
      }

      let doomed: [String]
      switch change.removing {
      case .allOwned:
        doomed = before.compactMap { key, value in
          guard let entry = value as? [String: Any], change.owns(key, entry) else { return nil }
          return key
        }
      case .keys(let keys):
        doomed = keys.filter { key in
          guard let entry = before[key] as? [String: Any] else { return false }
          return change.owns(key, entry)
        }
      }
      let removed = doomed.filter { change.upserting[$0] == nil }
      guard !change.upserting.isEmpty || !removed.isEmpty else { return nil }

      var after = WiringMerge.mergedServers(before, entries: change.upserting, owns: change.owns)
      for key in removed { after.removeValue(forKey: key) }

      var written: [String: [String: Any]] = [:]
      for key in change.upserting.keys {
        let entry = after[key] as? [String: Any] ?? [:]
        written[key] = entry
        // Only our own block carries keys over; a forced write replaces somebody else's whole.
        if let document = loaded.document, let existing = before[key] as? [String: Any],
          change.owns(key, existing)
        {
          try WiringTOML.checkCarriable(document, name: key, entry: entry)
        }
      }
      return try save(
        loaded, root: loaded.root(replacing: after), upserting: written,
        backupSuffix: change.backupSuffix)
    }
  }

  /// The config itself in Finder, or the folder it will be written in when there is none yet.
  public func reveal() {
    let exists = FileManager.default.fileExists(atPath: configURL.path(percentEncoded: false))
    Workspace.reveal(exists ? configURL : configURL.deletingLastPathComponent())
  }

  // MARK: - The file

  struct Loaded {
    let stamp: WiringFile.Stamp
    /// The whole JSON document, or `[rootKey: servers]` for TOML — which is what lets one merge
    /// serve both.
    let root: [String: Any]
    let document: WiringTOML.Document?
    let rootKey: String
    let scope: WiringScope

    var servers: [String: Any] {
      switch scope {
      case .user:
        return root[rootKey] as? [String: Any] ?? [:]
      case .claudeProject(let folder):
        let projects = root["projects"] as? [String: Any]
        let project = projects?[folder] as? [String: Any]
        return project?["mcpServers"] as? [String: Any] ?? [:]
      }
    }

    /// `root` with the servers object `scope` names replaced, and nothing else in it moved.
    func root(replacing servers: [String: Any]) -> [String: Any] {
      var root = root
      switch scope {
      case .user:
        root[rootKey] = servers
      case .claudeProject(let folder):
        var projects = root["projects"] as? [String: Any] ?? [:]
        var project = projects[folder] as? [String: Any] ?? [:]
        project["mcpServers"] = servers
        projects[folder] = project
        root["projects"] = projects
      }
      return root
    }
  }

  /// The stamp is taken before the read, so it describes the bytes the change is computed from.
  func load(_ scope: WiringScope) throws -> Loaded {
    let stamp = WiringFile.stamp(of: configURL)
    switch format {
    case .json:
      let root = stamp == .absent ? [:] : try WiringFile.readJSON(configURL)
      return Loaded(stamp: stamp, root: root, document: nil, rootKey: rootKey, scope: scope)
    case .toml:
      guard scope == .user else { throw WiringError.unsupportedScope(client: displayName) }
      let document = stamp == .absent ? WiringTOML.empty : try WiringTOML.read(configURL)
      return Loaded(
        stamp: stamp, root: [rootKey: document.servers], document: document, rootKey: rootKey,
        scope: scope)
    }
  }

  private func save(
    _ loaded: Loaded, root: [String: Any], upserting: [String: [String: Any]],
    backupSuffix: String
  ) throws -> URL? {
    switch format {
    case .json:
      // Compared as values before serialising. A client writes its file in its own key order
      // and this writes sorted, so byte equality would call an unchanged config changed and
      // reorder somebody's file on every pass.
      guard !NSDictionary(dictionary: root).isEqual(to: loaded.root) else { return nil }
      return try WiringFile.write(
        json: root, to: configURL, backupSuffix: backupSuffix, expecting: loaded.stamp)
    case .toml:
      let document = loaded.document ?? WiringTOML.empty
      let after = root[rootKey] as? [String: Any] ?? [:]
      let removed = Set(document.tables.keys).subtracting(after.keys)
      let text = WiringTOML.spliced(document, removing: removed, upserting: upserting)
      guard text != document.text else { return nil }
      return try WiringFile.write(
        Data(text.utf8), to: configURL, backupSuffix: backupSuffix, expecting: loaded.stamp)
    }
  }

  /// Once more when the file changed underneath, re-reading from the start. Twice, not until it
  /// succeeds: a file rewritten faster than this can read it is not a race worth re-entering.
  private func retryingIfChanged<T>(_ body: () throws -> T) throws -> T {
    do {
      return try body()
    } catch WiringFile.WriteError.changedUnderneath(_) {
      return try body()
    }
  }
}
