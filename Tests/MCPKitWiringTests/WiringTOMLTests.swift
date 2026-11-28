import Foundation
import Testing

@testable import MCPKitWiring

/// The scanner's refusals and the renderer's escaping, ported from Bastion's `wiring-check`
/// alongside the fixes that made them necessary. Every write begins with a read, so a scan that
/// throws is a client that cannot be written to: a refusal is enough.
@Suite("WiringTOML")
struct WiringTOMLTests {

  private let server = WiredServer(key: "armada", url: "http://127.0.0.1:8790/mcp", token: "tok")

  private func codex(in directory: URL) -> WiringClient {
    WiringClient(
      id: "codex", displayName: "Codex", configURL: directory.appending(path: "config.toml"),
      format: .toml, evidence: [directory], symbol: "terminal")
  }

  // MARK: - Shapes refused rather than guessed at

  @Test(
    "A shape the splice would corrupt is refused",
    arguments: [
      ("a dotted key under [mcp_servers]", "[mcp_servers]\nfoo.command = \"/bin/foo\"\n"),
      ("an array of tables", "[[mcp_servers.foo]]\ncommand = \"/bin/foo\"\n"),
      ("an unterminated multi-line string", "a = \"\"\"\nnever closed\n"),
      ("an unterminated single-line string", "[mcp_servers.a]\ncommand = \"/bin/a\n"),
      ("an unclosed table header", "[mcp_servers.a\n"),
      ("trailing junk after a header", "[mcp_servers.a] oops\n"),
      ("a key with no value", "[mcp_servers.a]\ncommand\n"),
      ("an unclosed inline table", "[mcp_servers]\nfoo = { command = \"/bin/foo\"\n"),
      // Legal TOML: an array inside an inline table may span lines. A server under a bare
      // [mcp_servers] was recorded as one line, so a wire landed inside the array and an
      // unwire left its tail behind.
      (
        "a server under [mcp_servers] whose value spans lines",
        "[mcp_servers]\nfoo = { command = \"npx\", args = [\n  \"-y\",\n  \"pkg\"\n] }\n"
      ),
      // Invisible to the scanner, so the write appended a [mcp_servers.<name>] that redefines
      // the table: invalid TOML, and Codex then reads none of the file.
      (
        "mcp_servers as an inline table at the top of the file",
        "model = \"o3\"\nmcp_servers = { foo = { command = \"/bin/foo\" } }\n"
      ),
      // Valid TOML once spliced, but the server it defines is invisible, which breaks the
      // invariant that the scanner never fails to name one.
      (
        "a dotted mcp_servers key at the top of the file",
        "mcp_servers.foo.command = \"/bin/foo\"\n"
      ),
    ])
  func refuses(_ label: String, _ text: String) {
    #expect(throws: WiringTOML.ScanError.self, "\(label)") { try WiringTOML.scan(text) }
  }

  @Test("A key called mcp_servers inside some other table is somebody else's")
  func otherTablesMCPServersKey() throws {
    let document = try WiringTOML.scan("[profiles.work]\nmcp_servers = 1\n")
    #expect(document.tables.isEmpty)
  }

  @Test("A refusal names the line, because the remedy is a person looking at it")
  func refusalNamesTheLine() {
    do {
      _ = try WiringTOML.scan("model = \"x\"\n[mcp_servers]\nfoo.bar = 1\n")
      Issue.record("expected a refusal")
    } catch {
      #expect(error.localizedDescription.contains("line 3"))
    }
  }

  @Test("Configuring a top-level mcp_servers config refuses and leaves the file alone")
  func configureRefusesTopLevelTable() throws {
    let client = codex(in: try scratchDirectory())
    let original = "model = \"o3\"\nmcp_servers = { other = { command = \"x\" } }\n"
    try Data(original.utf8).write(to: client.configURL)

    #expect(throws: WiringTOML.ScanError.self) { try client.configure(server) }
    #expect(try String(contentsOf: client.configURL, encoding: .utf8) == original)
    guard case .unreadable = client.status(of: server) else {
      Issue.record("expected unreadable, got \(client.status(of: server))")
      return
    }
  }

  // MARK: - What a rewrite carries

  /// Our block is re-rendered rather than edited in place, so a key the user added to it has to
  /// be something the scanner could read and `render` can write back.
  private static let ourBlock = """
    model = "o3"

    [mcp_servers.armada]
    url = "http://127.0.0.1:9000/mcp"
    http_headers = { Authorization = "Bearer old" }
    enabled = false
    startup_timeout_sec = 20
    enabled_tools = ["get_fleet"]

    """

  @Test("A rewrite keeps every key the user added to our block")
  func carriesReadableKeys() throws {
    let client = codex(in: try scratchDirectory())
    try Data(Self.ourBlock.utf8).write(to: client.configURL)

    try client.configure(server)
    let block = try WiringTOML.read(client.configURL).tables["armada"]?.value
    #expect(block?["enabled"] as? Bool == false)
    #expect(block?["startup_timeout_sec"] as? Int == 20)
    #expect(block?["enabled_tools"] as? [String] == ["get_fleet"])
    #expect((block?["http_headers"] as? [String: Any])?["Authorization"] as? String == "Bearer tok")
  }

  @Test(
    "A key in our block the scanner cannot read back is refused, not dropped",
    arguments: [
      "tool_timeout_sec = 60.5",
      "started = 1979-05-27T07:32:00Z",
      "note = \"\"\"\nspans\nlines\n\"\"\"",
      "disabled_tools = [\n  \"a\",\n  \"b\",\n]",
      // A readable sibling under the same parent once hid these: the parent was in the merged
      // entry, so the float beside it was dropped rather than refused.
      "tools.get_shop = \"keep\"\ntools.timeout = 1.5",
      "[mcp_servers.armada.tools.get_shop]\napproval = \"never\"\nweight = 2.5",
    ])
  func refusesUnreadableCarriedKeys(_ extra: String) throws {
    let client = codex(in: try scratchDirectory())
    let original = Self.ourBlock + extra + "\n"
    try Data(original.utf8).write(to: client.configURL)

    #expect(throws: WiringTOML.ScanError.self) { try client.configure(server) }
    #expect(try String(contentsOf: client.configURL, encoding: .utf8) == original)
  }

  @Test("An unreadable key we are about to overwrite does not block the rewrite")
  func unreadableOwnedKeyIsReplaced() throws {
    let client = codex(in: try scratchDirectory())
    let text = """
      [mcp_servers.armada]
      url = "http://127.0.0.1:9000/mcp"
      http_headers = {
      }

      """
    // A multi-line inline table is not legal TOML 1.0, but it is what a hand edit leaves, and
    // the scanner types it as nothing. We write `http_headers` ourselves, so nothing is lost.
    try Data(text.utf8).write(to: client.configURL)
    try client.configure(server)
    let block = try WiringTOML.read(client.configURL).tables["armada"]?.value
    #expect((block?["http_headers"] as? [String: Any])?["Authorization"] as? String == "Bearer tok")
  }

  @Test("Forcing over somebody else's block replaces it whole, unreadable keys included")
  func forceReplacesForeignBlock() throws {
    let client = codex(in: try scratchDirectory())
    let text = "[mcp_servers.armada]\ncommand = \"/bin/theirs\"\ntimeout = 1.5\n"
    try Data(text.utf8).write(to: client.configURL)

    #expect(throws: WiringError.self) { try client.configure(server) }
    try client.configure(server, force: true)
    let block = try WiringTOML.read(client.configURL).tables["armada"]?.value
    #expect(block?["command"] == nil)
    #expect(block?["url"] as? String == server.url)
  }

  // MARK: - Escaping

  @Test("CRLF and DEL are escaped, so a string never writes a raw line break")
  func escapesCRLFAndDEL() throws {
    // "\r\n" is one Character: a loop over Characters matched neither case and wrote it raw.
    let rendered = WiringTOML.render(
      name: "armada", entry: ["url": "a\r\nb", "note": "x\u{7F}y"], newline: "\n")
    // By scalar: `String.contains("\r")` cannot see the CR inside a "\r\n" grapheme.
    #expect(!rendered.unicodeScalars.contains("\r"))
    #expect(!rendered.unicodeScalars.contains("\u{7F}"))
    #expect(rendered.components(separatedBy: "\n").count == 4)

    let block = try WiringTOML.scan(rendered).tables["armada"]?.value
    #expect(block?["url"] as? String == "a\r\nb")
    #expect(block?["note"] as? String == "x\u{7F}y")
  }
}
