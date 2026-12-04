#if os(macOS)
  import Darwin
  import Foundation

  /// The granted folders while their security scope is open: every check an agent's path goes
  /// through, inside `MCPSandboxFolders.withAccess(_:)` or an `MCPSandboxSession`. Nothing here
  /// outlives the call that handed it over unless a session did.
  public struct MCPSandboxScope: Sendable {
    /// The granted folders that resolved, in the order granted.
    public let folders: [URL]
    public let access: MCPSandboxFolders.Access
    let afterResolving: @Sendable () -> Void

    init(
      folders: [URL], access: MCPSandboxFolders.Access,
      afterResolving: @escaping @Sendable () -> Void = {}
    ) {
      self.folders = folders
      self.access = access
      self.afterResolving = afterResolving
    }

    /// Every folder as the refusals name it.
    var shown: [String] { folders.map(MCPSandboxFolders.shownPath) }

    private var outside: MCPSandboxRefusal { .outside(folders: shown) }

    private var allRoots: [String] { folders.flatMap(MCPSandboxFolders.roots(of:)) }

    private func isInsideAny(_ path: String) -> Bool {
      allRoots.contains { MCPSandboxFolders.path(path, isInside: $0) }
    }

    /// The granted folder `path`, as written, lies in; the innermost when one granted folder
    /// holds another, the one a path names most closely.
    private func folder(naming path: String) -> URL? {
      folders.filter { folder in
        MCPSandboxFolders.roots(of: folder).contains { MCPSandboxFolders.path(path, isInside: $0) }
      }
      .max { $0.pathComponents.count < $1.pathComponents.count }
    }

    // MARK: A file that is there

    /// A file found inside a granted folder: where it is once every link is resolved, and the
    /// granted folder its path names as written, as the refusals name it.
    public struct File: Hashable, Sendable {
      public let url: URL
      public let folder: String
    }

    /// The regular file at `path`, an absolute path or one starting `~/`, inside a granted
    /// folder, or why not; nothing is opened. Refused, in this order: with no folder granted;
    /// a path neither absolute nor `~/`; a path outside every folder as written, its `..`
    /// taken out (so a file outside is never said to exist or not); a path that does not
    /// resolve, a missing file, a loop of links; a path that resolves outside every folder
    /// through a symbolic link; anything but a regular file (a folder, a pipe, a device).
    /// Once its links are resolved, inside any granted folder will do: each was handed over.
    /// A missing file is said to be missing from the folder its path names as written.
    public func file(at path: String) -> Result<File, MCPSandboxRefusal> {
      guard !folders.isEmpty else { return .failure(.noFolder) }
      guard let absolute = MCPSandboxFolders.absolute(path) else { return .failure(.notAPath) }
      // As written, nothing on disk asked: `standardized` takes `.` and `..` out of the words
      // alone (a `..` past the root stays, and is outside), where `standardizedFileURL`
      // follows a link before a `..` when the result exists, so a file outside could be told
      // from a missing one.
      let written = URL(filePath: absolute, directoryHint: .notDirectory).standardized.path
      guard let named = folder(naming: written) else { return .failure(outside) }
      let name = MCPSandboxFolders.shownPath(named)
      // The path as given, not as written: a `..` after a link climbs from where the link
      // leads, as the system reads it, so the file checked is the one it names.
      let real: String
      switch MCPSandboxFolders.realPath(absolute) {
      case .path(let resolved): real = resolved
      case .failed(let code) where code == ENOENT || code == ENOTDIR:
        return .failure(.notFound(folder: name))
      case .failed(let code):
        return .failure(.unreadable(String(cString: strerror(code))))
      }
      guard isInsideAny(real) else { return .failure(outside) }
      afterResolving()
      let values = try? URL(fileURLWithPath: real).resourceValues(forKeys: [.isRegularFileKey])
      guard values?.isRegularFile == true else { return .failure(.notAFile) }
      return .success(File(url: URL(filePath: real, directoryHint: .notDirectory), folder: name))
    }

    /// A file opened for reading inside a granted folder: its handle, closed when the last
    /// reference to it goes, its size when it was opened, and where it was found.
    public struct Opened: @unchecked Sendable {
      public let handle: FileHandle
      public let size: Int64
      public let file: File
    }

    /// The file at `path`, found as `file(at:)` says, then opened without waiting and without
    /// following a link and asked again what it is and where: a file swapped since the check
    /// for a pipe is refused, never waited on, and one swapped for a link is refused, never
    /// read where it points. `O_NOFOLLOW` guards the last component only, so the open file is
    /// asked where it is (`F_GETPATH`) and refused when that is outside, a folder on its path
    /// having been swapped for a link, before a byte of it is read. Outside means where the
    /// open file is, as the system names it, so a file inside with a hard link outside may be
    /// refused as outside. For a file streamed rather than read whole: an upload, an import.
    public func open(_ path: String) -> Result<Opened, MCPSandboxRefusal> {
      let file: File
      switch self.file(at: path) {
      case .success(let found): file = found
      case .failure(let refusal): return .failure(refusal)
      }
      let descriptor = Darwin.open(file.url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
      guard descriptor >= 0 else {
        let code = errno
        if code == ENOENT || code == ENOTDIR { return .failure(.notFound(folder: file.folder)) }
        return .failure(.unreadable(String(cString: strerror(code))))
      }
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      var status = stat()
      guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
        try? handle.close()
        return .failure(.notAFile)
      }
      guard let opened = MCPSandboxFolders.path(of: descriptor), isInsideAny(opened) else {
        try? handle.close()
        return .failure(outside)
      }
      // Reads block again from here: O_NONBLOCK was for the open of something swapped in.
      _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) & ~O_NONBLOCK)
      return .success(Opened(handle: handle, size: Int64(status.st_size), file: file))
    }

    /// The bytes of the file at `path`, opened as `open(_:)` says. Over `limit` bytes is
    /// refused before it is read and again as it is read, for a file that grew.
    public func read(_ path: String, limit: Int) -> Result<Data, MCPSandboxRefusal> {
      let opened: Opened
      switch open(path) {
      case .success(let found): opened = found
      case .failure(let refusal): return .failure(refusal)
      }
      defer { try? opened.handle.close() }
      guard opened.size <= limit else { return .failure(.tooLarge(limit: limit)) }
      let data: Data
      do {
        data = try opened.handle.read(upToCount: limit + 1) ?? Data()
      } catch {
        return .failure(.unreadable(error.localizedDescription))
      }
      guard data.count <= limit else { return .failure(.tooLarge(limit: limit)) }
      return .success(data)
    }

    // MARK: A file to write

    /// Where a file will be written: the name under its parent with every link resolved, so
    /// what is written is where the checks looked; the granted folder its path names as
    /// written; and the root it lies under once resolved, a granted folder's path or its
    /// `realpath`, the innermost, from which an app measures what is between (a package not
    /// to write into, say).
    public struct Destination: Hashable, Sendable {
      public let url: URL
      public let folder: URL
      public let root: String
    }

    /// Where `path` is written, or why not; nothing is written, made or opened. `name` turns
    /// the path's last component into the name written (adding an extension to a bare name,
    /// say), nil for a name the app does not write. Refused, in this order: with no folder
    /// granted; a path neither absolute nor `~/`; a name ending in `/`,
    /// `.`, `..`, a hidden name, or one `name` refuses; a path outside every folder as
    /// written, its `..` taken out; the folder it names read-only or not writable; a parent that does not
    /// resolve or is no folder, an agent making none; a parent that resolves outside every
    /// folder through a symbolic link; anything already there (`lstat`, so a dangling link
    /// counts), unless `replacing` and it is a plain file, never a folder or a link.
    public func destination(
      for path: String, replacing: Bool, name rule: (String) -> String? = { $0 }
    ) -> Result<Destination, MCPSandboxRefusal> {
      guard !folders.isEmpty else { return .failure(.noFolder) }
      guard let absolute = MCPSandboxFolders.absolute(path) else { return .failure(.notAPath) }
      let last = (absolute as NSString).lastPathComponent
      guard !absolute.hasSuffix("/"), !last.isEmpty, !last.hasPrefix("."),
        let name = rule(last), !name.isEmpty, !name.hasPrefix("."), !name.contains("/")
      else { return .failure(.badName) }
      let given = (absolute as NSString).deletingLastPathComponent
      let written =
        URL(filePath: given, directoryHint: .isDirectory).standardized
        .appending(path: name, directoryHint: .notDirectory).path
      guard let folder = folder(naming: written) else { return .failure(outside) }
      let shownFolder = MCPSandboxFolders.shownPath(folder)
      guard access == .readWrite, FileManager.default.isWritableFile(atPath: folder.path) else {
        return .failure(.notWritable(folder: shownFolder))
      }
      guard case .path(let parent) = MCPSandboxFolders.realPath(given) else {
        return .failure(.noParent(folder: shownFolder))
      }
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: parent, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { return .failure(.noParent(folder: shownFolder)) }
      let destination = parent + "/" + name
      guard
        let root = allRoots.filter({ MCPSandboxFolders.path(destination, isInside: $0) })
          .max(by: { ($0 as NSString).pathComponents.count < ($1 as NSString).pathComponents.count }
          )
      else { return .failure(outside) }
      var status = stat()
      if lstat(destination, &status) == 0 {
        guard replacing, status.st_mode & S_IFMT == S_IFREG else { return .failure(.exists) }
      }
      return .success(
        Destination(
          url: URL(filePath: destination, directoryHint: .notDirectory), folder: folder, root: root)
      )
    }

    /// `files` written, each where its path says, or refused whole before anything is written,
    /// each path checked as `destination(for:replacing:name:)` says. Files of one call may go
    /// to different granted folders. Every file goes to a hidden file beside its name first,
    /// then each is renamed onto it (`renamex_np`, exclusively unless `replacing`), so a reader
    /// never sees half a file; a failure part way takes back the hidden files and, writing new
    /// names, the files this call already put in place. Answers the paths as the refusals
    /// name them; a refusal says which of `files` it is about, by the path as given.
    public func write(
      _ files: [(path: String, data: Data)], replacing: Bool,
      name rule: (String) -> String? = { $0 }
    ) -> Result<[String], MCPSandboxWriteRefusal> {
      guard !folders.isEmpty else {
        return .failure(MCPSandboxWriteRefusal(refusal: .noFolder, path: files.first?.path ?? ""))
      }
      var destinations: [URL] = []
      for file in files {
        switch destination(for: file.path, replacing: replacing, name: rule) {
        case .success(let found): destinations.append(found.url)
        case .failure(let refusal):
          return .failure(MCPSandboxWriteRefusal(refusal: refusal, path: file.path))
        }
      }
      var temporaries: [URL] = []
      defer { for url in temporaries { unlink(url.path) } }
      for (destination, file) in zip(destinations, files) {
        let temporary = destination.deletingLastPathComponent().appending(
          path: ".mcp-tmp-\(UUID().uuidString)", directoryHint: .notDirectory)
        temporaries.append(temporary)
        do {
          try file.data.write(to: temporary, options: .withoutOverwriting)
        } catch {
          return .failure(
            MCPSandboxWriteRefusal(
              refusal: .failed(
                name: destination.lastPathComponent, reason: error.localizedDescription),
              path: file.path))
        }
      }
      var placed: [URL] = []
      for (index, (temporary, destination)) in zip(temporaries, destinations).enumerated() {
        let path = files[index].path
        let flags: UInt32 = replacing ? 0 : UInt32(RENAME_EXCL)
        guard renamex_np(temporary.path, destination.path, flags) == 0 else {
          let code = errno
          if !replacing { for url in placed { unlink(url.path) } }
          if code == EEXIST {
            return .failure(MCPSandboxWriteRefusal(refusal: .exists, path: path))
          }
          return .failure(
            MCPSandboxWriteRefusal(
              refusal: .failed(
                name: destination.lastPathComponent, reason: String(cString: strerror(code))),
              path: path))
        }
        placed.append(destination)
      }
      return .success(destinations.map(MCPSandboxFolders.shownPath))
    }
  }
#endif
