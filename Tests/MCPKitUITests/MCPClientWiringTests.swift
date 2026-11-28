import Foundation
import MCPKitWiring
import Testing

@testable import MCPKitUI

/// The policy Armada's controller held, now every app's: which clients are listed, what a
/// missing token does, and which configs `rewire()` may touch unasked.
@MainActor
@Suite("MCPClientWiring")
struct MCPClientWiringTests {

  private let directory: URL

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appending(path: "mcpkit-ui-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  private func client(_ id: String, acceptsHTTP: Bool = true) -> WiringClient {
    WiringClient(
      id: id, displayName: id, configURL: directory.appending(path: "\(id).json"),
      format: .json(rootKey: "mcpServers"), evidence: [directory], symbol: "terminal",
      acceptsHTTP: acceptsHTTP)
  }

  private final class Box {
    var port = 8790
    var token: String? = "tok"
  }

  private func wiring(
    _ clients: [WiringClient], box: Box, autoRewires: Bool = true
  ) -> MCPClientWiring {
    MCPClientWiring(
      appName: "Drakar", key: "drakar", autoRewires: autoRewires, subsystem: "test",
      clients: { clients }, url: { "http://127.0.0.1:\(box.port)/mcp" }, token: { box.token })
  }

  @Test("A client that takes no URL is never listed")
  func dropsCommandOnlyClients() {
    let wiring = wiring([client("a"), client("desktop", acceptsHTTP: false)], box: Box())
    #expect(wiring.clients.map(\.id) == ["a"])
  }

  @Test("Configure, then Remove, and the status follows the file")
  func configureAndRemove() throws {
    let a = client("a")
    let wiring = wiring([a], box: Box())
    #expect(wiring.status(of: a) == .notConfigured)

    try wiring.configure(a)
    #expect(wiring.status(of: a) == .configured)
    #expect(wiring.revision == 1)

    try wiring.remove(a)
    #expect(wiring.status(of: a) == .notConfigured)
  }

  @Test("With no token nothing is written, and an entry can still be removed")
  func noToken() throws {
    let a = client("a")
    let box = Box()
    let wiring = wiring([a], box: box)
    try wiring.configure(a)

    box.token = nil
    #expect(wiring.server == nil)
    #expect(
      wiring.status(of: a)
        == .unreadable("Drakar has no token to write, because the Keychain refused it."))
    #expect(throws: (any Error).self) { try wiring.configure(a) }

    #expect(wiring.holdsEntry(in: a))
    try wiring.remove(a)
    #expect(!wiring.holdsEntry(in: a))
    box.token = "tok"
    #expect(wiring.status(of: a) == .notConfigured)
  }

  @Test("Rewire updates a stale entry of ours, and never a client nobody configured")
  func rewire() throws {
    let configured = client("configured")
    let untouched = client("untouched")
    let box = Box()
    let wiring = wiring([configured, untouched], box: box)
    try wiring.configure(configured)

    box.port = 9000
    #expect(wiring.status(of: configured) == .stale("http://127.0.0.1:8790/mcp"))
    wiring.rewire()
    #expect(wiring.status(of: configured) == .configured)
    #expect(wiring.status(of: untouched) == .notConfigured)
    #expect(!FileManager.default.fileExists(atPath: untouched.configURL.path))
  }

  @Test("A build that may not rewire leaves a stale entry as it is")
  func rewireOff() throws {
    let a = client("a")
    let box = Box()
    let wiring = wiring([a], box: box, autoRewires: false)
    try wiring.configure(a)

    box.token = "new"
    wiring.rewire()
    #expect(wiring.status(of: a) == .stale("http://127.0.0.1:8790/mcp"))
  }
}
