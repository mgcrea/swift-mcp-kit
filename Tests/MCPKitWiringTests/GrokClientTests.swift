import Foundation
import Testing

@testable import MCPKitWiring

/// Grok Build shares Codex's `[mcp_servers.<name>]` table but not its headers key: grok 1.0.92
/// drops `http_headers` as an unrecognized field, so an entry written Codex's way reaches the
/// server with no token and is turned away.
@Suite("Grok Build")
struct GrokClientTests {

  private let server = WiredServer(key: "armada", url: "http://127.0.0.1:8790/mcp", token: "tok")

  /// The shape of a real `~/.grok/config.toml`: tables of Grok's own around where ours lands,
  /// one of them an array of tables, which the scanner must leave alone.
  private static let grokConfig = """
    [cli]
    installer = "internal"
    auto_update = true

    [[marketplace.sources]]
    name = "xAI Official"
    git = "https://github.com/xai-org/plugin-marketplace.git"

    [ui]
    yolo = false
    permission_mode = "always-approve"

    """

  @Test("Its entry carries the token under headers, never http_headers")
  func entryShape() {
    let client = WiringClient.grok(home: URL(filePath: "/Users/someone"), systemExecutables: [])
    let entry = client.entry(for: .http(url: server.url, token: server.token))
    #expect(entry["url"] as? String == server.url)
    #expect((entry["headers"] as? [String: String])?["Authorization"] == "Bearer tok")
    #expect(entry["http_headers"] == nil)
    #expect(entry["type"] == nil)
  }

  @Test("Configure leaves Grok's own tables as they were, and reads back as configured")
  func configureKeepsTheRest() throws {
    let home = try scratchDirectory()
    let client = WiringClient.grok(home: home, systemExecutables: [])
    try FileManager.default.createDirectory(
      at: client.configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(Self.grokConfig.utf8).write(to: client.configURL)
    #expect(client.status(of: server) == .notConfigured)

    try client.configure(server)
    let text = try String(contentsOf: client.configURL, encoding: .utf8)
    #expect(text.hasPrefix(Self.grokConfig))
    #expect(text.contains("headers = { Authorization = \"Bearer tok\" }"))
    #expect(!text.contains("http_headers"))
    #expect(client.status(of: server) == .configured)

    let regenerated = WiredServer(key: "armada", url: server.url, token: "new")
    #expect(client.status(of: regenerated) == .stale(server.url))

    try client.unwire(server)
    #expect(try String(contentsOf: client.configURL, encoding: .utf8) == Self.grokConfig)
  }

  @Test("An entry written Codex's way is ours and stale, and an update moves the token over")
  func codexShapedEntryIsRepaired() throws {
    let home = try scratchDirectory()
    let client = WiringClient.grok(home: home, systemExecutables: [])
    try FileManager.default.createDirectory(
      at: client.configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(
      """
      [mcp_servers.armada]
      url = "http://127.0.0.1:8790/mcp"
      http_headers = { Authorization = "Bearer tok" }
      enabled = false

      """.utf8
    ).write(to: client.configURL)
    #expect(client.status(of: server) != .configured)

    try client.configure(server)
    let block = try WiringTOML.read(client.configURL).tables["armada"]?.value
    #expect((block?["headers"] as? [String: Any])?["Authorization"] as? String == "Bearer tok")
    #expect(block?["http_headers"] == nil)
    #expect(block?["enabled"] as? Bool == false)
  }

  @Test("Installed by its binary, either where the installer puts it or the link beside it")
  func evidence() throws {
    let home = try scratchDirectory()
    let client = WiringClient.grok(home: home, systemExecutables: [])
    #expect(!client.isInstalled)

    let bin = home.appending(path: ".local/bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try Data().write(to: bin.appending(path: "grok"))
    #expect(client.isInstalled)
  }
}
