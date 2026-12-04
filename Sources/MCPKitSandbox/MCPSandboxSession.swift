#if os(macOS)
  import Foundation

  /// The granted folders held open past one call: a send whose files must stay readable until
  /// its last part is up, an import that runs after the tool answered. A folder's scope opens
  /// when the session finds it in the list and closes when it leaves the list (`refresh()`
  /// after the pane's Remove), when the session is closed, or when it is released.
  ///
  /// Thread-safe: the pane refreshes it on the main actor while a send reads through it.
  public final class MCPSandboxSession: @unchecked Sendable {
    private let grants: MCPSandboxFolders
    private let lock = NSLock()
    /// Open folders, keyed by their path, in the order granted, and whether this session
    /// opened their scope: not one an unsandboxed process (a test) reaches as it is.
    private var open: [(path: String, url: URL, started: Bool)] = []
    private var closed = false

    init(folders: MCPSandboxFolders) {
      grants = folders
      refresh()
    }

    deinit { close() }

    /// The checks, against the folders open now.
    public var scope: MCPSandboxScope {
      lock.withLock {
        MCPSandboxScope(
          folders: open.map(\.url), access: grants.access, afterResolving: grants.afterResolving)
      }
    }

    /// The list read again: a folder granted since is opened, one removed since is closed.
    /// A folder whose scope did not open is tried again. Two bookmarks of one folder open it
    /// once.
    public func refresh() {
      lock.withLock {
        guard !closed else { return }
        let current = grants.folders()
        var next: [(path: String, url: URL, started: Bool)] = []
        for url in current {
          let path = url.standardizedFileURL.path
          guard !next.contains(where: { $0.path == path }) else { continue }
          if let kept = open.first(where: { $0.path == path }), kept.started {
            next.append(kept)
          } else {
            next.append((path, url, url.startAccessingSecurityScopedResource()))
          }
        }
        for kept in open where kept.started && !next.contains(where: { $0.path == kept.path }) {
          kept.url.stopAccessingSecurityScopedResource()
        }
        open = next
      }
    }

    /// Every folder closed; the session reaches nothing after.
    public func close() {
      lock.withLock {
        guard !closed else { return }
        closed = true
        for kept in open where kept.started { kept.url.stopAccessingSecurityScopedResource() }
        open = []
      }
    }
  }
#endif
