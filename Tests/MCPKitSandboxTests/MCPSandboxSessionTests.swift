#if os(macOS)
  import Foundation
  import Testing

  @testable import MCPKitSandbox

  /// The folders held open past one call, and the sentences an agent reads.
  @Suite("Sessions and sentences")
  struct MCPSandboxSessionTests {
    /// A session reads through the folders granted when it opened, takes in one granted
    /// since on `refresh()`, lets go of one removed, and reaches nothing once closed.
    @Test func aSessionFollowsTheList() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let json = Data("{}".utf8)
      try scratch.write(json, "Recherches/a.json")
      try scratch.write(json, "Recherches2/b.json")
      let session = scratch.grants.openSession()
      #expect(try session.scope.read(scratch.folder.path + "/a.json", limit: 100).get() == json)
      #expect(session.scope.folders.count == 1)
      try scratch.grants.grant(scratch.sibling)
      session.refresh()
      #expect(try session.scope.read(scratch.sibling.path + "/b.json", limit: 100).get() == json)
      let first = try #require(scratch.grants.granted.first { $0.path == scratch.shown })
      scratch.grants.revoke(first.bookmark)
      session.refresh()
      guard
        case .failure(.outside) = session.scope.read(scratch.folder.path + "/a.json", limit: 100)
      else {
        Issue.record("a folder removed is no longer read")
        return
      }
      session.close()
      #expect(
        session.scope.read(scratch.sibling.path + "/b.json", limit: 100) == .failure(.noFolder))
      session.refresh()
      #expect(session.scope.folders.isEmpty)
    }

    /// A revoke made while another copy of the grants refreshes a stale bookmark stays made:
    /// the refresh puts a renewed bookmark only in place of one still listed.
    @Test func aRefreshNeverBringsBackARemovedFolder() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      try scratch.grants.grant(scratch.sibling)
      let moved = scratch.root.appending(path: "Moved")
      try FileManager.default.moveItem(at: scratch.folder, to: moved)
      let stale = try #require(scratch.grants.bookmarks.first)
      scratch.grants.revoke(stale)
      // As a tool would, holding the list it read before the revoke.
      _ = scratch.grants.folders()
      #expect(scratch.grants.bookmarks.count == 1)
      #expect(
        scratch.grants.granted.map(\.path).allSatisfy { $0?.hasSuffix("/Recherches2") == true })
    }

    /// Two bookmarks of one folder open it once, and a refresh keeps it open once.
    @Test func aFolderListedTwiceIsOpenedOnce() throws {
      let scratch = try Scratch()
      defer { scratch.remove() }
      let one = try #require(scratch.grants.bookmarks.first)
      scratch.grants.defaults.set([one, one], forKey: "folders")
      let session = scratch.grants.openSession()
      #expect(session.scope.folders.count == 1)
      session.refresh()
      #expect(session.scope.folders.count == 1)
      session.close()
    }

    static let wording = MCPSandboxWording(
      app: "Calque", purpose: "granted for exports", settings: "Settings › MCP Server › Exports",
      replaceHint: "pass overwrite true to replace it, or give another name")

    /// Each refusal says what went wrong and what to do, naming the app and where a folder is
    /// granted.
    @Test func theSentencesNameTheAppAndTheSetting() {
      let w = Self.wording
      #expect(
        MCPSandboxRefusal.noFolder.sentence(for: "/x/a.pdf", w)
          == "No folder is granted for exports. Ask the person to add one in Calque's "
          + "Settings › MCP Server › Exports.")
      #expect(
        MCPSandboxRefusal.outside(folders: ["~/Plans"]).sentence(for: "/tmp/a.pdf", w)
          == "\"/tmp/a.pdf\" is outside ~/Plans, the folder granted for exports: use a path "
          + "inside it, or ask the person to add another in Calque's Settings › MCP Server › "
          + "Exports.")
      #expect(
        MCPSandboxRefusal.outside(folders: ["~/Plans", "~/Rendus"]).sentence(for: "/tmp/a.pdf", w)
          .contains("the folders granted for exports, ~/Plans, ~/Rendus: use a path inside one"))
      #expect(
        MCPSandboxRefusal.exists.sentence(for: "~/Plans/a.pdf", w)
          == "\"~/Plans/a.pdf\" is there already: pass overwrite true to replace it, or give "
          + "another name.")
      #expect(
        MCPSandboxRefusal.tooLarge(limit: 10 * 1024 * 1024).sentence(for: "/x/big.json", w)
          == "\"big.json\" is too large: Calque reads at most 10 MB of it.")
      #expect(
        MCPSandboxRefusal.notAPath.sentence(for: "a.pdf", w)
          == "\"a.pdf\" is not a full path: give one starting with / or ~/.")
    }
  }
#endif
