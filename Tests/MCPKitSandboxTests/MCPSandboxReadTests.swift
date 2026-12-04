#if os(macOS)
  import Darwin
  import Foundation
  import Testing

  @testable import MCPKitSandbox

  /// A folder `Recherches` and its sibling `Recherches2`, whose name begins the same, in a fresh
  /// folder of the temporary one; `Recherches` granted in a defaults suite of the test's own.
  struct Scratch {
    let root: URL
    let folder: URL
    let sibling: URL
    var grants: MCPSandboxFolders
    let suite: String

    init(access: MCPSandboxFolders.Access = .read) throws {
      root = FileManager.default.temporaryDirectory.appending(
        path: "sandbox-\(UUID().uuidString)")
      folder = root.appending(path: "Recherches")
      sibling = root.appending(path: "Recherches2")
      for url in [folder, sibling] {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      }
      suite = "MCPKitSandboxTests-\(UUID().uuidString)"
      grants = MCPSandboxFolders(
        defaults: UserDefaults(suiteName: suite)!, key: "folders", formerKey: "folder",
        access: access)
      try grants.grant(folder)
    }

    func remove() {
      grants.defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }

    /// `data` written at `path` under the root, its folders made.
    @discardableResult
    func write(_ data: Data, _ path: String) throws -> URL {
      let url = root.appending(path: path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url)
      return url
    }

    func read(_ path: String, limit: Int = Scratch.limit) -> Result<Data, MCPSandboxRefusal> {
      grants.read(path, limit: limit)
    }

    /// The folder as the refusals name it, as the grant resolves it.
    var shown: String {
      grants.folders().first.map(MCPSandboxFolders.shownPath) ?? "no folder"
    }

    static let limit = 10 * 1024 * 1024
  }

  /// Filiation's `MCPReadFoldersTests` (itself Maquette's `MCPImageFolderTests`) ported: a path
  /// inside read whole; every way out of the folders refused by name, fast, a hostile path or
  /// file never read.
  @Suite("Reading from the granted folders")
  struct MCPSandboxReadTests {
    static let json = Data(#"[{"op": "add_person", "given": "Jean"}]"#.utf8)

    /// The bookmark resolves to the folder chosen, listed by its path, and is gone once
    /// removed; with none, nothing is read.
    @Test func aBookmarkRoundTripsAndRemoveTakesItBack() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let bookmark = try #require(scratch.grants.bookmarks.first)
      let resolved = try #require(scratch.grants.folders().first)
      #expect(
        resolved.standardizedFileURL.resolvingSymlinksInPath().path
          == scratch.folder.standardizedFileURL.resolvingSymlinksInPath().path)
      #expect(scratch.grants.granted.map(\.path) == [scratch.shown])
      #expect(scratch.shown.hasSuffix("/Recherches"))
      try scratch.write(Self.json, "Recherches/batch.json")
      #expect(throws: Never.self) { try scratch.read(scratch.folder.path + "/batch.json").get() }
      scratch.grants.revoke(bookmark)
      #expect(scratch.grants.bookmarks.isEmpty && scratch.grants.folders().isEmpty)
      #expect(scratch.read(scratch.folder.path + "/batch.json") == .failure(.noFolder))
    }

    /// A second folder granted: a file in either is read, a file outside both is refused
    /// naming both, a missing file is said to be missing from the folder its path names, and
    /// a folder granted again is listed once. Removing one leaves the other.
    @Test func everyGrantedFolderIsRead() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let second = scratch.sibling
      try scratch.grants.grant(second)
      try scratch.grants.grant(scratch.folder)
      #expect(scratch.grants.granted.count == 2)
      try scratch.write(Self.json, "Recherches/batch.json")
      let other = Data(#"{"operations": []}"#.utf8)
      try scratch.write(other, "Recherches2/lot.json")
      try scratch.write(Self.json, "outside.json")
      #expect(try scratch.read(scratch.folder.path + "/batch.json").get() == Self.json)
      #expect(try scratch.read(second.path + "/lot.json").get() == other)
      let shown = scratch.grants.folders().map(MCPSandboxFolders.shownPath)
      #expect(shown.count == 2)
      #expect(
        scratch.read(scratch.root.path + "/outside.json") == .failure(.outside(folders: shown)))
      let secondShown = try #require(shown.first { $0.hasSuffix("/Recherches2") })
      let firstShown = try #require(shown.first { $0.hasSuffix("/Recherches") })
      #expect(
        scratch.read(second.path + "/missing.json") == .failure(.notFound(folder: secondShown)))
      let first = try #require(scratch.grants.granted.first { $0.path == firstShown })
      scratch.grants.revoke(first.bookmark)
      #expect(scratch.grants.granted.map(\.path) == [secondShown])
      #expect(
        scratch.read(scratch.folder.path + "/batch.json")
          == .failure(.outside(folders: [secondShown])))
    }

    /// A folder inside another, both granted: both stay listed, and a missing file is said to
    /// be missing from the innermost, the one its path names most closely.
    @Test func aMissingFileIsNamedByTheInnermostFolder() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let inner = scratch.folder.appending(path: "Actes")
      try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
      try scratch.grants.grant(inner)
      #expect(scratch.grants.granted.count == 2)
      let innerShown = try #require(
        scratch.grants.folders().map(MCPSandboxFolders.shownPath).first { $0.hasSuffix("/Actes") })
      #expect(
        scratch.read(inner.path + "/missing.json") == .failure(.notFound(folder: innerShown)))
    }

    /// The one folder kept before the list is read as the list, and carried into it, its old
    /// key cleared, the first time the list is saved.
    @Test func theFormerSingleGrantIsCarriedIntoTheList() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let defaults = scratch.grants.defaults
      let bookmark = try #require(scratch.grants.bookmarks.first)
      defaults.removeObject(forKey: "folders")
      defaults.set(bookmark, forKey: "folder")
      try scratch.write(Self.json, "Recherches/batch.json")
      #expect(try scratch.read(scratch.folder.path + "/batch.json").get() == Self.json)
      try scratch.grants.grant(scratch.sibling)
      #expect(scratch.grants.granted.count == 2)
      #expect(defaults.data(forKey: "folder") == nil)
    }

    /// An empty bookmark, a screenshot's stand-in for none, is no grant.
    @Test func anEmptyBookmarkIsNoGrant() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      scratch.grants.defaults.set([Data()], forKey: "folders")
      #expect(scratch.grants.bookmarks.isEmpty)
      #expect(scratch.read(scratch.folder.path + "/a.json") == .failure(.noFolder))
    }

    /// A file inside, and one in a folder inside, read whole, byte for byte. A link inside to
    /// a file inside is taken, and a `..` that stays inside.
    @Test func aPathInsideIsReadWhole() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let nested = Data(#"{"operations": []}"#.utf8)
      try scratch.write(Self.json, "Recherches/batch.json")
      try scratch.write(nested, "Recherches/lots/Lot B.JSON")
      try scratch.write(Self.json, "Recherches/bare")
      let base = scratch.folder.path
      #expect(try scratch.read(base + "/batch.json").get() == Self.json)
      #expect(try scratch.read(base + "/lots/./Lot B.JSON").get() == nested)
      #expect(try scratch.read(base + "/bare").get() == Self.json)
      try FileManager.default.createSymbolicLink(
        atPath: base + "/link.json", withDestinationPath: base + "/lots/Lot B.JSON")
      #expect(try scratch.read(base + "/link.json").get() == nested)
      #expect(try scratch.read(base + "/lots/../batch.json").get() == Self.json)
    }

    /// `file(at:)` finds without opening: the file where its links lead, and the folder its
    /// path names.
    @Test func aFileIsFoundWithoutBeingRead() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      try scratch.write(Self.json, "Recherches/batch.json")
      let base = scratch.folder.path
      try FileManager.default.createSymbolicLink(
        atPath: base + "/link.json", withDestinationPath: base + "/batch.json")
      let found = try scratch.grants.withAccess { try $0.file(at: base + "/link.json").get() }
      #expect(found.url.lastPathComponent == "batch.json")
      #expect(found.folder == scratch.shown)
    }

    /// `open(_:)` hands over the file streamed: readable after the folders' scope closed, its
    /// size as opened; a pipe and a folder never opened.
    @Test func aFileIsOpenedForStreaming() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      try scratch.write(Self.json, "Recherches/batch.json")
      let base = scratch.folder.path
      #expect(mkfifo(base + "/pipe", 0o600) == 0)
      let opened = try scratch.grants.open(base + "/batch.json").get()
      defer { try? opened.handle.close() }
      #expect(opened.size == Int64(Self.json.count))
      #expect(try opened.handle.readToEnd() == Self.json)
      #expect(scratch.grants.open(base + "/pipe").map(\.size) == .failure(.notAFile))
      #expect(
        scratch.grants.open(scratch.root.path + "/x").map(\.size)
          == .failure(.outside(folders: [scratch.shown])))
    }

    /// `~/` is the person's home, not the sandbox's container; `~` alone, `~name/`, a relative
    /// path, an empty one and one holding a control character are no path.
    @Test func aTildeIsThePersonsHome() throws {
      let home = MCPSandboxFolders.home
      #expect(!home.contains("/Library/Containers/"), "\(home)")
      #expect(MCPSandboxFolders.absolute("~/Recherches/a.json") == home + "/Recherches/a.json")
      #expect(MCPSandboxFolders.absolute("/tmp/a.json") == "/tmp/a.json")
      for path in [
        "~", "~olivier/a.json", "Recherches/a.json", "./a.json", "", "../a.json",
        "/tmp/a.json\u{0}", "~/a.json\u{0}.txt", "/tmp/a\nb.json", "/tmp/a\u{7F}.json",
      ] {
        #expect(MCPSandboxFolders.absolute(path) == nil, "\(path)")
      }
      let scratch = try Scratch()
      defer { scratch.remove() }
      #expect(scratch.read("batch.json") == .failure(.notAPath))
    }

    /// Every way out of the folder refused, the folder named: `..` past it, a sibling whose
    /// name begins the same, the folder itself, a link inside pointing out (to a file, to a
    /// folder outside, and `..` climbing from where that link leads, which as written stays
    /// inside), the root; a file missing inside said to be missing, one outside never said to
    /// exist or not.
    @Test func everyWayOutOfTheFolderIsRefused() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let base = scratch.folder.path
      try scratch.write(Self.json, "outside.json")
      try scratch.write(Self.json, "Recherches2/batch.json")
      try FileManager.default.createSymbolicLink(
        atPath: base + "/out.json", withDestinationPath: scratch.root.path + "/outside.json")
      try FileManager.default.createSymbolicLink(
        atPath: base + "/away", withDestinationPath: scratch.sibling.path)
      let outside = MCPSandboxRefusal.outside(folders: [scratch.shown])
      for path in [
        base + "/../outside.json", scratch.sibling.path + "/batch.json", base, base + "/",
        base + "/out.json", base + "/away/batch.json", base + "/away/../outside.json", "/",
        "/etc/hosts", scratch.root.path + "/missing.json",
      ] {
        #expect(scratch.read(path) == .failure(outside), "\(path)")
      }
      #expect(scratch.read(base + "/missing.json") == .failure(.notFound(folder: scratch.shown)))
    }

    /// The refusals name the folder by a path an agent can give back: `~/` for the person's
    /// home when the folder is inside it, else the whole path.
    @Test func theRefusalsNameTheFolderByAPathAnAgentCanUse() throws {
      let home = MCPSandboxFolders.home
      #expect(MCPSandboxFolders.shownPath(URL(filePath: home + "/Recherches")) == "~/Recherches")
      #expect(
        MCPSandboxFolders.shownPath(URL(filePath: home + "/Documents/Recherches/"))
          == "~/Documents/Recherches")
      #expect(MCPSandboxFolders.shownPath(URL(filePath: home)) == "~")
      #expect(
        MCPSandboxFolders.shownPath(URL(filePath: "/Volumes/Archives")) == "/Volumes/Archives")
      #expect(
        MCPSandboxFolders.shownPath(URL(filePath: home + "2/Recherches")) == home + "2/Recherches")
      let scratch = try Scratch()
      defer { scratch.remove() }
      try scratch.write(Self.json, "Recherches/batch.json")
      guard
        case .failure(.notFound(let shown)) = scratch.read(scratch.folder.path + "/missing.json")
      else {
        Issue.record("a missing file is said to be missing")
        return
      }
      #expect(try scratch.read(shown + "/batch.json").get() == Self.json)
    }

    /// A folder on the path swapped for a link to a folder outside once the path is resolved
    /// and found inside, before the file is opened: the open file says it is outside, and it
    /// is refused unread. `O_NOFOLLOW` guards only the file itself.
    @Test func aFolderSwappedForALinkAfterTheCheckIsRefused() throws {
      var scratch = try Scratch()
      defer { scratch.remove() }
      try scratch.write(Self.json, "Recherches/d/batch.json")
      try scratch.write(Self.json, "elsewhere/batch.json")
      let root = scratch.root
      scratch.grants.afterResolving = {
        try? FileManager.default.moveItem(
          at: root.appending(path: "Recherches/d"), to: root.appending(path: "moved"))
        try? FileManager.default.createSymbolicLink(
          at: root.appending(path: "Recherches/d"),
          withDestinationURL: root.appending(path: "elsewhere"))
      }
      #expect(
        scratch.read(scratch.folder.path + "/d/batch.json")
          == .failure(.outside(folders: [scratch.shown])))
      let swapped = try FileManager.default.destinationOfSymbolicLink(
        atPath: scratch.folder.path + "/d")
      #expect(swapped.hasSuffix("/elsewhere"), "the swap was made")
    }

    /// A file of exactly the limit is read whole: the cap is the most read, not one byte less.
    @Test func aFileOfTheLimitIsRead() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let full = try scratch.write(Data(), "Recherches/full.json")
      let handle = try FileHandle(forWritingTo: full)
      try handle.truncate(atOffset: UInt64(Scratch.limit))
      try handle.close()
      #expect(try scratch.read(full.path).get().count == Scratch.limit)
    }

    /// Hostile paths and files, each refused by name and never read: thousands of `..`; a
    /// loop of links; a NUL, past which the system would not read; a pipe, which a read would
    /// wait on for ever; a folder; a sparse file a byte over the limit, refused by its size
    /// before it is read. How long the slowest took is printed, not asserted.
    @Test func hostileInputsAreRefusedFastByName() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let base = scratch.folder.path
      try scratch.write(Self.json, "Recherches/batch.json")
      try FileManager.default.createSymbolicLink(
        atPath: base + "/a.json", withDestinationPath: base + "/b.json")
      try FileManager.default.createSymbolicLink(
        atPath: base + "/b.json", withDestinationPath: base + "/a.json")
      #expect(mkfifo(base + "/pipe.json", 0o600) == 0)
      try FileManager.default.createDirectory(
        atPath: base + "/folder.json", withIntermediateDirectories: false)
      let big = try scratch.write(Data(), "Recherches/big.json")
      let handle = try FileHandle(forWritingTo: big)
      try handle.truncate(atOffset: UInt64(Scratch.limit + 1))
      try handle.close()
      let cases: [(String, MCPSandboxRefusal)] = [
        (
          base + String(repeating: "/..", count: 5000) + "/etc/hosts",
          .outside(folders: [scratch.shown])
        ),
        (base + "/a.json", .unreadable(String(cString: strerror(ELOOP)))),
        (base + "/batch.json\u{0}", .notAPath),
        (base + "/batch.json\u{0}.txt", .notAPath),
        (base + "/pipe.json", .notAFile),
        (base + "/folder.json", .notAFile),
        (base + "/big.json", .tooLarge(limit: Scratch.limit)),
      ]
      let clock = ContinuousClock()
      var slowest = Duration.zero
      for (path, refusal) in cases {
        let start = clock.now
        let read = scratch.read(path)
        slowest = max(slowest, clock.now - start)
        #expect(read == .failure(refusal), "\(path.prefix(80))")
      }
      print("sandbox-hostile: slowest refusal \(slowest)")
    }

    /// Reads at once, off any actor, each read whole.
    @Test func readsAtOnceAreEachReadWhole() async throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      try scratch.write(Self.json, "Recherches/batch.json")
      let grants = scratch.grants
      let path = scratch.folder.path + "/batch.json"
      let reads = try await withThrowingTaskGroup(of: Data.self) { group in
        for _ in 0..<8 { group.addTask { try grants.read(path, limit: Scratch.limit).get() } }
        return try await group.reduce(into: []) { $0.append($1) }
      }
      #expect(reads == Array(repeating: Self.json, count: 8))
    }
  }
#endif
