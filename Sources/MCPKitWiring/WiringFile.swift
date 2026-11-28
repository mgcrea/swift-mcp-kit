import Foundation

/// Reading and writing a client's config file, which belongs to another application.
///
/// Ported from Bastion, where it was `ClientWiringMerge` and Cupertino carried a copy. Four
/// properties every write here holds, because the file is somebody else's: every unrelated key
/// survives, the previous contents are recoverable, a crash mid-write cannot leave a truncated
/// file, and a change computed from bytes that have since been replaced is refused rather than
/// landed.
public enum WiringFile {

  public enum ReadError: LocalizedError, Equatable {
    case notJSONObject(URL)

    public var errorDescription: String? {
      switch self {
      case .notJSONObject(let url):
        return "\(url.lastPathComponent) is not a JSON object; leaving it alone"
      }
    }
  }

  public enum WriteError: LocalizedError, Equatable {
    /// The file moved on between the read and the swap, so the change in hand was computed
    /// from bytes that are no longer there.
    case changedUnderneath(URL)

    public var errorDescription: String? {
      switch self {
      case .changedUnderneath(let url):
        return "\(url.lastPathComponent) changed while it was being read; nothing was written"
      }
    }
  }

  /// An empty file reads as an empty object: it is what some clients leave behind, and
  /// refusing it would make a client unconfigurable for want of two braces.
  public static func readJSON(_ url: URL) throws -> [String: Any] {
    let data = try settledContents(of: url)
    if data.isEmpty { return [:] }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw ReadError.notJSONObject(url)
    }
    return object
  }

  /// The file's bytes, read a second time when the first read finds none.
  ///
  /// Empty is also what a config looks like halfway through another process rewriting it —
  /// truncate, then write — and taken at its word there, the merge wrote back a file holding
  /// only our entries over everything the user had. One more look, a moment later, tells that
  /// apart from a file that really is empty.
  static func settledContents(of url: URL) throws -> Data {
    let data = try Data(contentsOf: url)
    guard data.isEmpty else { return data }
    Thread.sleep(forTimeInterval: 0.25)
    return try Data(contentsOf: url)
  }

  /// What a file looked like when the caller read it.
  ///
  /// Size and modification date rather than a hash: the only question is "did anything touch
  /// it", which two `stat` fields answer for free. `absent` is a state, not an error — a file
  /// created in the window between read and write is precisely what this exists to catch.
  public enum Stamp: Equatable, Sendable {
    case absent
    case present(size: Int, modified: Date)
  }

  /// `FileManager`, not `URL.resourceValues`: an `NSURL` caches the values it was already asked
  /// for, so two stamps taken from one `URL` around a write come back identical and the
  /// precondition silently passes.
  ///
  /// Of the file, not of a symlink to it: `attributesOfItem` does not follow one, and a link's
  /// own size and date never move when the file does.
  public static func stamp(of url: URL) -> Stamp {
    let url = url.resolvingSymlinksInPath()
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
      let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date
    else { return .absent }
    return .present(size: size, modified: modified)
  }

  /// What a write does about file modes.
  public enum Protection: Equatable, Sendable {
    /// The file holds a secret, a bearer token: it is never readable by anyone else at any
    /// moment of the write. The temp file is 0600 from its creation, the live file is made 0600
    /// before the swap (which hands the new file the old one's mode), and the backup and the
    /// result are 0600.
    case secret
    /// The file holds no secret, a `.mcp.json` meant to be committed say: every mode is left
    /// as it was, and a file created fresh gets `newFileMode` when one is given.
    case plain(newFileMode: Int?)
  }

  /// Called just before the swap with the file about to be replaced. For tests, which read its
  /// mode at that moment; nil otherwise.
  nonisolated(unsafe) static var beforeSwap: ((URL) -> Void)?

  /// Backup, temp file beside the target, swap. Returns the backup's URL when one was made.
  ///
  /// `expecting` narrows a race rather than closing it: a process holding its own copy of the
  /// file — Claude Code for the length of a session, the ChatGPT app on launch — still wins by
  /// writing after this. Nothing short of a lock neither side takes would change that.
  ///
  /// Modes follow `protection`. `.secret`, the default, is right for every entry this package
  /// builds, which carries a bearer token: the file and its backup end at 0600 and neither is
  /// readable by anyone else at any moment. `.plain` is for a file that holds no secret.
  ///
  /// A config that is a symlink — into a dotfiles repository, most often — is written through:
  /// stamped, swapped and chmodded at the file it points at, and the link left as it was.
  /// Against the link itself `replaceItemAt` refused, and `copyItem` made a "backup" that was a
  /// second link to the live file rather than a copy of it. The backup stays beside the path
  /// the client reads, not beside the file: inside a dotfiles repository a stray backup holding
  /// a bearer token is one `git add .` from being published.
  @discardableResult
  public static func write(
    _ data: Data, to url: URL, backupSuffix: String, expecting: Stamp? = nil,
    protection: Protection = .secret
  ) throws -> URL? {
    let fm = FileManager.default
    let configured = url
    let url = url.resolvingSymlinksInPath()
    let secret = protection == .secret

    // Before the backup: a write that is not going to happen must not leave one behind.
    if let expecting, stamp(of: url) != expecting {
      throw WriteError.changedUnderneath(configured)
    }
    // Neither must a write that changes nothing: a new backup, a new mtime, and a client told
    // to reload, for no reason.
    if let current = try? Data(contentsOf: url), current == data { return nil }

    var backup: URL?
    let existed = fm.fileExists(atPath: url.path)
    if existed {
      let copy = configured.appendingPathExtension(backupSuffix)
      try? fm.removeItem(at: copy)
      try fm.copyItem(at: url, to: copy)
      // A copy keeps the mode of what it copied, so a world-readable config left a sibling
      // holding the previous token at that mode, where nobody thinks to look.
      if secret { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path) }
      backup = copy
    } else {
      try fm.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    // Write beside the target, then swap: a config half-written because the machine slept is
    // worse than one not written at all.
    let temp = try temporaryFile(holding: data, beside: url, secret: secret)
    do {
      // `replaceItemAt` gives the new file the ORIGINAL's mode: a 0644 config would hold the
      // token at 0644 from the swap until a chmod after it, and keep it there if that chmod
      // failed. So the live file is made 0600 first, failing closed before anything is
      // swapped; the chmod after the swap stays as a backstop.
      if secret, existed {
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      }
      beforeSwap?(url)
      _ = try fm.replaceItemAt(url, withItemAt: temp)
    } catch {
      // `replaceItemAt` consumes the temp on success only.
      try? fm.removeItem(at: temp)
      throw error
    }
    switch protection {
    case .secret:
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    case .plain(let newFileMode?) where !existed:
      try? fm.setAttributes([.posixPermissions: newFileMode], ofItemAtPath: url.path)
    case .plain:
      break
    }
    return backup
  }

  /// `data` in a new file beside `url`, for the swap. A secret's is created 0600 with
  /// `O_EXCL`, so it is never readable by anyone else, not even between its creation and a
  /// chmod; a umask can only take bits away, so the mode is set exactly afterwards too.
  static func temporaryFile(holding data: Data, beside url: URL, secret: Bool) throws -> URL {
    let temp = url.deletingLastPathComponent()
      .appendingPathComponent(".mcpkit-\(UUID().uuidString).tmp")
    guard secret else {
      try data.write(to: temp, options: .atomic)
      return temp
    }
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    func fail(_ code: Int32) -> Error {
      close(fd)
      unlink(temp.path)
      return POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    guard fchmod(fd, 0o600) == 0 else { throw fail(errno) }
    let bytes = [UInt8](data)
    var offset = 0
    while offset < bytes.count {
      let written = bytes.withUnsafeBufferPointer {
        Foundation.write(fd, $0.baseAddress! + offset, bytes.count - offset)
      }
      if written < 0 {
        if errno == EINTR { continue }
        throw fail(errno)
      }
      // No progress on a non-empty write is a failure, not a reason to spin.
      if written == 0 { throw fail(EIO) }
      offset += written
    }
    guard close(fd) == 0 else {
      let code = errno
      unlink(temp.path)
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    return temp
  }

  /// The JSON half: serialise, then write the bytes.
  @discardableResult
  public static func write(
    json root: [String: Any], to url: URL, backupSuffix: String, expecting: Stamp? = nil,
    protection: Protection = .secret
  ) throws -> URL? {
    try write(
      JSONSerialization.data(
        withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
      to: url, backupSuffix: backupSuffix, expecting: expecting, protection: protection)
  }
}
