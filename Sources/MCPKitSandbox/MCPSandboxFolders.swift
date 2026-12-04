#if os(macOS)
  import Darwin
  import Foundation

  /// The folders a sandboxed app lets agents reach: each chosen by the person in an open panel
  /// (Settings › MCP Server) and kept in the app's defaults, under the app's own key, as an
  /// app-scoped security-scoped bookmark, so the list holds across launches. An agent names a
  /// file by its path, which is reached only when it lies inside one of them once `..` and
  /// every symbolic link are resolved.
  ///
  /// One list per purpose. Whether a grant reads only or reads and writes is fixed when its
  /// bookmark is made, so an app with an images grant and a documents grant keeps two lists
  /// under two keys. A purpose that wants a single slot is still a list: its pane simply offers
  /// no Add once one folder is there.
  ///
  /// What a file may be (an extension, a cap, a package not to write into) is the app's rule,
  /// passed in or checked on what this answers. What this holds is the part that has to be
  /// the same everywhere: where a path leads.
  ///
  /// Not tied to an actor: the tools read and write files off the main actor, and the pane
  /// reads `granted` while it draws.
  public struct MCPSandboxFolders: @unchecked Sendable {
    /// What a grant lets the app do in its folders, fixed when its bookmark is made.
    public enum Access: Sendable, Hashable {
      /// A read-only bookmark (`.securityScopeAllowOnlyReadAccess`): nothing is ever written.
      case read
      /// Read and write.
      case readWrite
    }

    /// Where the grants are kept: the app's defaults, or a test's own suite, never the app's
    /// defaults from a test, which the Debug and App Store copies share.
    public let defaults: UserDefaults
    /// The defaults key the list is kept under.
    public let key: String
    /// Where a single bookmark was kept before the list, read as a list of one and cleared
    /// the first time the list is saved.
    public let formerKey: String?
    public let access: Access

    /// Run once a path is resolved and found inside, before the file is opened: nothing in an
    /// app, a test's swap of a folder on the path for a link in that moment.
    public var afterResolving: @Sendable () -> Void = {}

    public init(
      defaults: UserDefaults = .standard, key: String, formerKey: String? = nil, access: Access
    ) {
      self.defaults = defaults
      self.key = key
      self.formerKey = formerKey
      self.access = access
    }

    /// One granted folder as a pane lists it: its bookmark, which names it for Remove, and its
    /// path as the refusals name it, nil once the folder can no longer be found (deleted, or
    /// granted by the other build, the Debug and App Store copies sharing the defaults).
    public struct Granted: Hashable, Identifiable, Sendable {
      public let bookmark: Data
      public let path: String?
      public var id: Data { bookmark }
    }

    // MARK: The list

    /// The bookmarks kept, in the order granted; the former single grant until the list is
    /// first saved. An empty bookmark (a screenshot's stand-in for none) is no grant.
    public var bookmarks: [Data] {
      if let list = defaults.array(forKey: key) as? [Data] { return list.filter { !$0.isEmpty } }
      if let formerKey, let one = defaults.data(forKey: formerKey), !one.isEmpty { return [one] }
      return []
    }

    private func save(_ bookmarks: [Data]) {
      defaults.set(bookmarks, forKey: key)
      if let formerKey { defaults.removeObject(forKey: formerKey) }
    }

    /// Held across every read-modify-write of a list, in every instance: a tool refreshing a
    /// stale bookmark off the main actor while the pane removes a folder would otherwise save
    /// the list it read, and grant the removed folder again.
    private static let listLock = NSLock()

    private func change(_ body: ([Data]) -> [Data]) {
      Self.listLock.withLock { save(body(bookmarks)) }
    }

    /// `folder`, as the open panel handed it over, added to the list; granted again in place
    /// of itself when it is there already. The bookmark is made inside the folder's security
    /// scope, which a panel's URL holds only while it is used.
    public func grant(_ folder: URL) throws {
      let data = try bookmark(for: folder)
      let path = folder.standardizedFileURL.path
      change { list in
        list.filter { Self.resolve($0)?.url.standardizedFileURL.path != path } + [data]
      }
    }

    /// A grant taken back: a row's Remove in the pane.
    public func revoke(_ bookmark: Data) { change { $0.filter { $0 != bookmark } } }

    /// Every grant taken back.
    public func revokeAll() { change { _ in [] } }

    /// The granted folders that still resolve, in the order granted. A stale bookmark (the
    /// folder moved or renamed) is made again where it now is, unless `refreshing` is off,
    /// and put in place of the stale one only if that one is still in the list when saved.
    public func folders(refreshing: Bool = true) -> [URL] {
      var urls: [URL] = []
      var renewed: [Data: Data] = [:]
      for bookmark in bookmarks {
        guard let (url, stale) = Self.resolve(bookmark) else { continue }
        urls.append(url)
        if stale, refreshing, let fresh = try? self.bookmark(for: url) {
          renewed[bookmark] = fresh
        }
      }
      if !renewed.isEmpty { change { $0.map { renewed[$0] ?? $0 } } }
      return urls
    }

    /// What the pane lists, in the order granted. Read while a view is drawn, so a stale
    /// bookmark is not made again here: that writes the defaults.
    public var granted: [Granted] {
      bookmarks.map { Granted(bookmark: $0, path: Self.resolve($0).map { Self.shownPath($0.url) }) }
    }

    private func bookmark(for folder: URL) throws -> Data {
      let scoped = folder.startAccessingSecurityScopedResource()
      defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
      return try folder.bookmarkData(
        options: access == .read
          ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : [.withSecurityScope],
        includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolve(_ bookmark: Data) -> (url: URL, stale: Bool)? {
      var stale = false
      guard
        let url = try? URL(
          resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil,
          bookmarkDataIsStale: &stale)
      else { return nil }
      return (url, stale)
    }

    // MARK: Reaching the folders

    /// `body` run with every granted folder's security scope open, closed when it returns.
    /// Anything that reaches a file under a folder, the app's own reads and writes included,
    /// runs inside: the checks, and the scope they leave open, are the same call.
    public func withAccess<T>(_ body: (MCPSandboxScope) throws -> T) rethrows -> T {
      let folders = folders()
      let opened = folders.filter { $0.startAccessingSecurityScopedResource() }
      defer { for folder in opened { folder.stopAccessingSecurityScopedResource() } }
      return try body(
        MCPSandboxScope(folders: folders, access: access, afterResolving: afterResolving))
    }

    /// The bytes of the file at `path`, checked as `MCPSandboxScope.read(_:limit:)` says.
    public func read(_ path: String, limit: Int) -> Result<Data, MCPSandboxRefusal> {
      withAccess { $0.read(path, limit: limit) }
    }

    /// The file at `path` opened for reading, checked as `MCPSandboxScope.open(_:)` says. The
    /// folders' scope closes when this returns; a file already open stays readable.
    public func open(_ path: String) -> Result<MCPSandboxScope.Opened, MCPSandboxRefusal> {
      withAccess { $0.open(path) }
    }

    /// `files` written, checked as `MCPSandboxScope.write(_:replacing:name:)` says.
    public func write(
      _ files: [(path: String, data: Data)], replacing: Bool,
      name: (String) -> String? = { $0 }
    ) -> Result<[String], MCPSandboxWriteRefusal> {
      withAccess { $0.write(files, replacing: replacing, name: name) }
    }

    /// The folders opened for as long as the session is held, rather than for one call: a
    /// send or an import that outlives the tool call that started it.
    public func openSession() -> MCPSandboxSession { MCPSandboxSession(folders: self) }
  }

  // MARK: - Paths

  extension MCPSandboxFolders {
    /// `path` made absolute: as given when it starts with `/`, against the person's home when
    /// it starts with `~/`; nil for anything else, a relative path, `~` alone or `~name/`.
    /// Nil too for a path holding a control character: Swift's words would keep a NUL that
    /// the system's C string stops at, so `batch.json\0.txt` would reach `batch.json` under a
    /// name no file has; no file an agent means has one.
    public static func absolute(_ path: String) -> String? {
      guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
      else { return nil }
      if path.hasPrefix("/") { return path }
      guard path.hasPrefix("~/") else { return nil }
      return home + path.dropFirst(1)
    }

    /// The person's home folder, not the sandbox's container, which `NSHomeDirectory()` and
    /// `~` expansion answer: read once from the user database with `getpwuid_r`, whose answer
    /// lives in a buffer of its own. `getpwuid`'s lives in one the process shares, and the
    /// checks run off the main actor, where another thread's lookup could overwrite it.
    public static let home: String = {
      var buffer = [CChar](repeating: 0, count: max(sysconf(Int32(_SC_GETPW_R_SIZE_MAX)), 16_384))
      return buffer.withUnsafeMutableBufferPointer { buffer in
        var entry = passwd()
        var found: UnsafeMutablePointer<passwd>?
        guard getpwuid_r(getuid(), &entry, buffer.baseAddress, buffer.count, &found) == 0,
          found != nil, let dir = entry.pw_dir
        else { return NSHomeDirectory() }
        return String(cString: dir)
      }
    }()

    /// The folder's path as the bookmark gives it and as it resolves, `/tmp` being
    /// `/private/tmp`: a path is inside the folder when it is inside either.
    public static func roots(of folder: URL) -> [String] {
      let given = folder.standardizedFileURL.path
      guard case .path(let real) = realPath(given), real != given else { return [given] }
      return [given, real]
    }

    /// A path resolved, or the `errno` its resolution stopped on.
    public enum Resolved: Equatable, Sendable {
      case path(String)
      case failed(Int32)
    }

    /// `path` with every `..`, `.` and symbolic link resolved (`realpath(3)`), or the error
    /// it stopped on: `ENOENT` for a missing file, `ELOOP` for a loop of links.
    public static func realPath(_ path: String) -> Resolved {
      guard let resolved = realpath(path, nil) else { return .failed(errno) }
      defer { free(resolved) }
      return .path(String(cString: resolved))
    }

    /// Where the file open on `descriptor` is, as the system names it (`F_GETPATH`): every
    /// link on the way resolved, whatever the path it was opened by. Nil when the system
    /// cannot say.
    public static func path(of descriptor: Int32) -> String? {
      var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      let found = buffer.withUnsafeMutableBufferPointer { buffer in
        fcntl(descriptor, F_GETPATH, buffer.baseAddress!)
      }
      guard found != -1 else { return nil }
      return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    /// Whether `path` names something strictly inside `folder`, component by component, so
    /// `~/Recherches2/a.json` is not inside `~/Recherches`, nor is the folder itself.
    public static func path(_ path: String, isInside folder: String) -> Bool {
      let inner = (path as NSString).pathComponents
      let outer = (folder as NSString).pathComponents
      return inner.count > outer.count && Array(inner.prefix(outer.count)) == outer
    }

    /// A path as the refusals name it, one an agent can give back: `~/` standing for the
    /// person's home when it is inside it (`~/Recherches`), else the whole path.
    public static func shownPath(_ url: URL) -> String {
      let path = url.standardizedFileURL.path
      if path == home { return "~" }
      guard Self.path(path, isInside: home) else { return path }
      let inner = (path as NSString).pathComponents.dropFirst(
        (home as NSString).pathComponents.count)
      return "~/" + inner.joined(separator: "/")
    }
  }
#endif
