#if os(macOS)
  import Foundation
  import Testing

  @testable import MCPKitSandbox

  /// Calque's `MCPExportFolderTests` ported, with Maquette's save rules: inside a granted folder
  /// only, never over a folder or a link, over a file only when asked, all or nothing, and
  /// nothing at all through a read-only grant.
  @Suite("Writing into the granted folders")
  struct MCPSandboxWriteTests {
    /// The app's rule, as Calque's: `.pdf` or `.png`.
    static func exportName(_ name: String) -> String? {
      ["pdf", "png"].contains((name as NSString).pathExtension.lowercased()) ? name : nil
    }

    private func write(
      _ scratch: Scratch, _ paths: [String], replacing: Bool = false
    ) -> Result<[String], MCPSandboxRefusal> {
      scratch.grants.write(
        paths.map { ($0, Data($0.utf8)) }, replacing: replacing, name: Self.exportName
      ).mapError(\.refusal)
    }

    private func path(_ scratch: Scratch, _ name: String, in url: URL? = nil) -> String {
      (url ?? scratch.folder).appending(path: name).path
    }

    @Test func aFileInsideIsWrittenSubfoldersIncluded() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      try FileManager.default.createDirectory(
        at: scratch.folder.appending(path: "sub"), withIntermediateDirectories: true)
      let a = path(scratch, "a.pdf")
      let written = try write(scratch, [a, path(scratch, "sub/b.png")]).get()
      #expect(written.count == 2 && written[0].hasSuffix("/Recherches/a.pdf"))
      #expect(try Data(contentsOf: URL(filePath: a)) == Data(a.utf8))
      #expect(FileManager.default.fileExists(atPath: path(scratch, "sub/b.png")))
    }

    @Test func nothingIsWrittenWithoutAGrantOrThroughAReadOnlyOne() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      scratch.grants.revokeAll()
      #expect(write(scratch, [path(scratch, "a.pdf")]) == .failure(.noFolder))
      let reading = try Scratch(access: .read)
      defer { reading.remove() }
      try reading.grants.grant(reading.sibling)
      let sibling = try #require(
        reading.grants.folders().map(MCPSandboxFolders.shownPath).first { $0.hasSuffix("2") })
      #expect(
        write(reading, [path(reading, "a.pdf", in: reading.sibling)])
          == .failure(.notWritable(folder: sibling)))
      #expect(write(reading, []) == .success([]))
      #expect(write(scratch, []) == .failure(.noFolder))
      #expect(!FileManager.default.fileExists(atPath: path(reading, "a.pdf")))
    }

    @Test func aPathOutsideOrABadNameIsRefused() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      let outside = MCPSandboxRefusal.outside(folders: [scratch.shown])
      #expect(write(scratch, [path(scratch, "a.pdf", in: scratch.sibling)]) == .failure(outside))
      #expect(write(scratch, [path(scratch, "../Recherches2/a.pdf")]) == .failure(outside))
      #expect(write(scratch, ["relative/a.pdf"]) == .failure(.notAPath))
      for name in ["a.svg", ".a.pdf", "sub/", "..", "."] {
        #expect(write(scratch, [path(scratch, name)]) == .failure(.badName), "\(name)")
      }
      #expect(!FileManager.default.fileExists(atPath: path(scratch, "a.pdf", in: scratch.sibling)))
    }

    /// The app's rule may name the file: a bare name given the document's extension.
    @Test func theAppsRuleNamesTheFile() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      let found = try scratch.grants.withAccess {
        try $0.destination(
          for: path(scratch, "Chaise"), replacing: false,
          name: { ($0 as NSString).pathExtension.isEmpty ? $0 + ".maquette" : nil }
        ).get()
      }
      #expect(found.url.lastPathComponent == "Chaise.maquette")
      #expect(MCPSandboxFolders.shownPath(found.folder) == scratch.shown)
      // The root is the granted folder once resolved (`/var` being `/private/var`), so what
      // lies between it and the parent is the app's to measure.
      #expect(.path(found.root) == MCPSandboxFolders.realPath(scratch.folder.path))
      #expect(found.url.deletingLastPathComponent().path == found.root)
    }

    /// A folder inside that is a link to one outside resolves outside, and is refused; a
    /// missing parent is not made.
    @Test func aLinkedFolderLeadingOutsideIsRefused() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      try FileManager.default.createSymbolicLink(
        at: scratch.folder.appending(path: "door"), withDestinationURL: scratch.sibling)
      #expect(
        write(scratch, [path(scratch, "door/a.pdf")])
          == .failure(.outside(folders: [scratch.shown])))
      #expect(!FileManager.default.fileExists(atPath: path(scratch, "a.pdf", in: scratch.sibling)))
      #expect(
        write(scratch, [path(scratch, "none/a.pdf")])
          == .failure(.noParent(folder: scratch.shown)))
    }

    @Test func aFileIsReplacedOnlyWhenAskedAndAFolderOrLinkNever() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      let a = path(scratch, "a.pdf")
      _ = try write(scratch, [a]).get()
      #expect(write(scratch, [a]) == .failure(.exists))
      _ = try write(scratch, [a], replacing: true).get()
      try FileManager.default.createDirectory(
        at: scratch.folder.appending(path: "dir.pdf"), withIntermediateDirectories: false)
      #expect(write(scratch, [path(scratch, "dir.pdf")], replacing: true) == .failure(.exists))
      try FileManager.default.createSymbolicLink(
        at: scratch.folder.appending(path: "link.pdf"),
        withDestinationURL: scratch.sibling.appending(path: "target.pdf"))
      #expect(write(scratch, [path(scratch, "link.pdf")], replacing: true) == .failure(.exists))
      #expect(
        !FileManager.default.fileExists(atPath: path(scratch, "target.pdf", in: scratch.sibling)))
    }

    /// A refusal names the file it is about, as the agent gave it.
    @Test func aRefusalNamesItsFile() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      let files = [path(scratch, "a.pdf"), path(scratch, "b.svg")]
      let refused = scratch.grants.write(
        files.map { ($0, Data()) }, replacing: false, name: Self.exportName)
      #expect(refused == .failure(MCPSandboxWriteRefusal(refusal: .badName, path: files[1])))
    }

    /// Several pages, one already there: refused before any is written, no hidden file left.
    @Test func severalFilesAreWrittenAllOrNone() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      _ = try write(scratch, [path(scratch, "p-2.png")]).get()
      #expect(
        write(
          scratch, [path(scratch, "p-1.png"), path(scratch, "p-2.png"), path(scratch, "p-3.png")])
          == .failure(.exists))
      #expect(!FileManager.default.fileExists(atPath: path(scratch, "p-1.png")))
      #expect(!FileManager.default.fileExists(atPath: path(scratch, "p-3.png")))
      let hidden = try FileManager.default.contentsOfDirectory(atPath: scratch.folder.path)
        .filter { $0.hasPrefix(".") }
      #expect(hidden.isEmpty)
    }

    /// A second folder granted: one call may write into both, and outside both is refused,
    /// the refusal naming both.
    @Test func everyGrantedFolderTakesFiles() throws {
      let scratch = try Scratch(access: .readWrite)
      defer { scratch.remove() }
      try scratch.grants.grant(scratch.sibling)
      _ = try write(scratch, [path(scratch, "a.pdf"), path(scratch, "b.pdf", in: scratch.sibling)])
        .get()
      #expect(FileManager.default.fileExists(atPath: path(scratch, "b.pdf", in: scratch.sibling)))
      guard case .failure(.outside(let folders)) = write(scratch, [scratch.root.path + "/c.pdf"])
      else {
        Issue.record("a path outside both is refused as outside")
        return
      }
      #expect(folders.count == 2)
    }
  }
#endif
