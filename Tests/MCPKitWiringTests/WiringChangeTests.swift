import Foundation
import Testing

@testable import MCPKitWiring

/// The catalog, the entry shapes, and `apply` with several keys, a transport switch and a
/// Claude Code folder block: what Bastion and Cupertino need beyond one `WiredServer`.
@Suite("WiringChange")
struct WiringChangeTests {

  private let home = URL(filePath: "/Users/someone")

  /// Ours the way a gateway decides it: a loopback URL under `/s/`, or our bridge.
  private static func owns(_ key: String, _ entry: [String: Any]) -> Bool {
    if let command = entry["command"] as? String { return command.hasSuffix("/gateway-bridge") }
    guard let url = entry["url"] as? String, WiringMerge.isLoopback(url) else { return false }
    return URL(string: url)?.path.hasPrefix("/s/") == true
  }

  private static let bridge = "/Applications/Gateway.app/Contents/Helpers/gateway-bridge"

  private func client(_ format: WiringClient.Format, in directory: URL) -> WiringClient {
    let name = format == .toml ? "config.toml" : "mcp.json"
    return WiringClient(
      id: "test", displayName: "Test", configURL: directory.appending(path: name), format: format,
      evidence: [directory], symbol: "terminal")
  }

  private func http(_ client: WiringClient, _ name: String, token: String = "tok") -> [String: Any]
  {
    client.entry(for: .http(url: "http://127.0.0.1:8720/s/\(name)", token: token))
  }

  private func change(
    upserting: [String: [String: Any]] = [:], removing: WiringChange.Removal = .keys([]),
    scope: WiringScope = .user
  ) -> WiringChange {
    WiringChange(
      upserting: upserting, removing: removing, owns: Self.owns, backupSuffix: "gateway-backup",
      scope: scope)
  }

  private func json(_ url: URL) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
  }

  // MARK: - The catalog

  @Test("The catalog holds the nine clients, three of them reached by command only")
  func catalog() {
    let catalog = WiringClient.catalog(home: home)
    #expect(
      catalog.map(\.id) == [
        "claude-code", "claude-desktop", "cursor", "lm-studio", "windsurf", "vscode", "codex",
        "antigravity", "grok",
      ])
    #expect(
      Set(catalog.filter { !$0.acceptsHTTP }.map(\.id))
        == ["claude-desktop", "lm-studio", "windsurf"])
    #expect(catalog[0].configURL.path == "/Users/someone/.claude.json")
    #expect(
      catalog[1].configURL.path
        == "/Users/someone/Library/Application Support/Claude/claude_desktop_config.json")
    #expect(catalog[7].configURL.path == "/Users/someone/.gemini/config/mcp_config.json")
    #expect(catalog[7].bundleID == nil)
    #expect(catalog[8].configURL.path == "/Users/someone/.grok/config.toml")
    #expect(catalog[8].rootKey == "mcp_servers")
    #expect(catalog[8].tomlHeadersKey == "headers")
    #expect(catalog.first { $0.id == "codex" }?.tomlHeadersKey == "http_headers")
  }

  @Test("Antigravity is installed by its CLI, never by a ~/.gemini that Gemini CLI shares")
  func antigravityEvidence() throws {
    let directory = try scratchDirectory()
    try FileManager.default.createDirectory(
      at: directory.appending(path: ".gemini"), withIntermediateDirectories: true)
    let client = WiringClient.antigravity(home: directory, systemExecutables: [])
    #expect(!client.isInstalled)

    try FileManager.default.createDirectory(
      at: directory.appending(path: ".gemini/antigravity-cli"), withIntermediateDirectories: true)
    #expect(client.isInstalled)
  }

  @Test("Claude Code's default folder keeps its file beside it, every other folder inside")
  func claudeCodeConfigURL() {
    #expect(
      WiringClient.claudeCodeConfigURL(directory: nil, home: home).path
        == "/Users/someone/.claude.json")
    #expect(
      WiringClient.claudeCodeConfigURL(directory: home.appending(path: ".claude"), home: home)
        .path == "/Users/someone/.claude.json")
    #expect(
      WiringClient.claudeCodeConfigURL(directory: home.appending(path: ".claude-work"), home: home)
        .path == "/Users/someone/.claude-work/.claude.json")
  }

  // MARK: - Entry shapes

  @Test("A command entry is spelled the same in JSON and TOML, with no empty env")
  func commandEntry() {
    for format in [WiringClient.Format.json(rootKey: "mcpServers"), .toml] {
      let client = client(format, in: home)
      let bare = client.entry(for: .command(path: Self.bridge, args: ["--server=a"]))
      #expect(bare["command"] as? String == Self.bridge)
      #expect(bare["args"] as? [String] == ["--server=a"])
      #expect(bare["env"] == nil)
      #expect(bare["type"] == nil)

      let withEnv = client.entry(for: .command(path: Self.bridge, env: ["TOKEN": "t"]))
      #expect(withEnv["env"] as? [String: String] == ["TOKEN": "t"])
    }
  }

  // MARK: - Several keys

  @Test("Several entries go in and come out in one write each, somebody else's left alone")
  func severalKeys() throws {
    let client = client(.json(rootKey: "mcpServers"), in: try scratchDirectory())
    let theirs: [String: Any] = ["command": "/usr/local/bin/theirs"]
    try JSONSerialization.data(withJSONObject: ["mcpServers": ["theirs": theirs], "keep": 1])
      .write(to: client.configURL)

    try client.apply(change(upserting: ["a": http(client, "a"), "b": http(client, "b")]))
    var servers = try client.servers()
    #expect(Set(servers.keys) == ["a", "b", "theirs"])

    // A key that is not ours is never removed, even when named.
    try client.apply(change(removing: .keys(["a", "theirs"])))
    servers = try client.servers()
    #expect(Set(servers.keys) == ["b", "theirs"])

    try client.apply(change(removing: .allOwned))
    #expect(Set(try client.servers().keys) == ["theirs"])
    #expect(try json(client.configURL)["keep"] as? Int == 1)
  }

  @Test("A key holding somebody else's server refuses the whole change unless forced")
  func collisionRefusesWholeChange() throws {
    let client = client(.json(rootKey: "mcpServers"), in: try scratchDirectory())
    try JSONSerialization.data(withJSONObject: ["mcpServers": ["b": ["command": "/bin/theirs"]]])
      .write(to: client.configURL)
    let before = try Data(contentsOf: client.configURL)

    #expect(throws: WiringError.taken(client: "Test", key: "b")) {
      try client.apply(change(upserting: ["a": http(client, "a"), "b": http(client, "b")]))
    }
    #expect(try Data(contentsOf: client.configURL) == before)

    try client.apply(change(upserting: ["b": http(client, "b")]), force: true)
    #expect((try client.servers()["b"] as? [String: Any])?["command"] == nil)
  }

  @Test("A change that touches nothing writes nothing, and creates no file")
  func noOp() throws {
    let client = client(.json(rootKey: "mcpServers"), in: try scratchDirectory())
    #expect(try client.apply(change(removing: .allOwned)) == nil)
    #expect(try client.apply(change(removing: .keys(["a"]))) == nil)
    #expect(!FileManager.default.fileExists(atPath: client.configURL.path))
  }

  // MARK: - Switching transport

  @Test(
    "Switching an entry between HTTP and a bridge leaves no key of the old shape, and keeps the user's"
  )
  func transportSwitch() throws {
    let client = client(.json(rootKey: "mcpServers"), in: try scratchDirectory())
    try client.apply(change(upserting: ["a": http(client, "a")]))
    var root = try json(client.configURL)
    var servers = root["mcpServers"] as? [String: Any] ?? [:]
    var a = servers["a"] as? [String: Any] ?? [:]
    a["disabled"] = true
    servers["a"] = a
    root["mcpServers"] = servers
    try JSONSerialization.data(withJSONObject: root).write(to: client.configURL)

    let bridged = client.entry(for: .command(path: Self.bridge, args: ["--server=a"]))
    try client.apply(change(upserting: ["a": bridged]))
    let entry = try client.servers()["a"] as? [String: Any] ?? [:]
    #expect(Set(entry.keys) == ["command", "args", "disabled"])

    try client.apply(change(upserting: ["a": http(client, "a")]))
    let back = try client.servers()["a"] as? [String: Any] ?? [:]
    #expect(Set(back.keys) == ["type", "url", "headers", "disabled"])
  }

  @Test("A bridge entry in Codex's TOML round-trips, and its removal returns the original bytes")
  func tomlCommandRoundTrip() throws {
    let client = client(.toml, in: try scratchDirectory())
    let original = "model = \"gpt-5.5\"\n\n[projects.\"/r\"]\ntrust_level = \"trusted\"\n"
    try Data(original.utf8).write(to: client.configURL)

    let bridged = client.entry(
      for: .command(path: Self.bridge, args: ["--server=a"], env: ["TOKEN": "t"]))
    try client.apply(change(upserting: ["a": bridged]))
    let entry = try client.servers()["a"] as? [String: Any] ?? [:]
    #expect(entry["command"] as? String == Self.bridge)
    #expect(entry["args"] as? [String] == ["--server=a"])
    #expect((entry["env"] as? [String: Any])?["TOKEN"] as? String == "t")

    try client.apply(change(removing: .allOwned))
    #expect(try String(contentsOf: client.configURL, encoding: .utf8) == original)
  }

  // MARK: - Claude Code folder blocks

  @Test("A folder block is written inside projects, and nothing else in the file moves")
  func claudeProjectScope() throws {
    let directory = try scratchDirectory()
    let client = WiringClient.claudeCode(
      configURL: directory.appending(path: ".claude.json"), evidence: [directory])
    let original: [String: Any] = [
      "mcpServers": ["theirs": ["command": "/bin/theirs"]],
      "projects": [
        "/Users/someone/work": ["allowedTools": ["Bash"], "mcpServers": [:]],
        "/Users/someone/other": ["mcpServers": ["x": ["command": "/bin/x"]]],
      ],
      "numStartups": 12,
    ]
    try JSONSerialization.data(withJSONObject: original).write(to: client.configURL)

    let work = WiringScope.claudeProject(folder: "/Users/someone/work")
    try client.apply(change(upserting: ["a": http(client, "a")], scope: work))
    #expect(Set(try client.servers(in: work).keys) == ["a"])
    #expect(Set(try client.servers().keys) == ["theirs"])

    let root = try json(client.configURL)
    let projects = root["projects"] as? [String: Any] ?? [:]
    let block = projects["/Users/someone/work"] as? [String: Any] ?? [:]
    #expect(block["allowedTools"] as? [String] == ["Bash"])
    #expect(projects["/Users/someone/other"] != nil)
    #expect(root["numStartups"] as? Int == 12)

    // A folder that has never been opened gets a block of its own.
    let fresh = WiringScope.claudeProject(folder: "/Users/someone/new")
    try client.apply(change(upserting: ["a": http(client, "a")], scope: fresh))
    #expect(Set(try client.servers(in: fresh).keys) == ["a"])

    try client.apply(change(removing: .allOwned, scope: work))
    #expect(try client.servers(in: work).isEmpty)
    #expect(Set(try client.servers(in: fresh).keys) == ["a"])
  }

  @Test("A folder block in a TOML config is refused by name")
  func claudeProjectScopeNeedsJSON() throws {
    let client = client(.toml, in: try scratchDirectory())
    let scope = WiringScope.claudeProject(folder: "/r")
    #expect(throws: WiringError.unsupportedScope(client: "Test")) {
      try client.apply(change(upserting: ["a": http(client, "a")], scope: scope))
    }
  }

  // MARK: - Review fixes

  @Test("The user scope and two folder blocks change in one write, backed up as they were before")
  func batchIsOneWrite() throws {
    let directory = try scratchDirectory()
    let client = WiringClient.claudeCode(
      configURL: directory.appending(path: ".claude.json"), evidence: [directory])
    let original: [String: Any] = [
      "mcpServers": [:], "projects": ["/w": ["mcpServers": ["old": http(client, "old")]]],
    ]
    try JSONSerialization.data(withJSONObject: original).write(to: client.configURL)
    let originalBytes = try Data(contentsOf: client.configURL)

    let backup = try client.apply([
      change(upserting: ["a": http(client, "a")]),
      change(
        upserting: ["a": http(client, "a")], removing: .allOwned,
        scope: .claudeProject(folder: "/w")),
      change(upserting: ["a": http(client, "a")], scope: .claudeProject(folder: "/x")),
    ])
    #expect(try backup.map { try Data(contentsOf: $0) } == originalBytes)
    #expect(Set(try client.servers().keys) == ["a"])
    #expect(Set(try client.servers(in: .claudeProject(folder: "/w")).keys) == ["a"])
    #expect(Set(try client.claudeProjects().keys) == ["/w", "/x"])
  }

  @Test("A batch with a refused change writes none of them")
  func batchRefusedWhole() throws {
    let directory = try scratchDirectory()
    let client = WiringClient.claudeCode(
      configURL: directory.appending(path: ".claude.json"), evidence: [directory])
    try JSONSerialization.data(withJSONObject: [
      "projects": ["/w": ["mcpServers": ["a": ["command": "/bin/theirs"]]]]
    ]).write(to: client.configURL)
    let before = try Data(contentsOf: client.configURL)

    #expect(throws: WiringError.taken(client: "Claude Code", key: "a")) {
      try client.apply([
        change(upserting: ["a": http(client, "a")]),
        change(upserting: ["a": http(client, "a")], scope: .claudeProject(folder: "/w")),
      ])
    }
    #expect(try Data(contentsOf: client.configURL) == before)
  }

  @Test("A folder block is refused for every client but Claude Code")
  func folderBlockOnlyForClaudeCode() throws {
    let client = WiringClient.cursor(home: try scratchDirectory())
    #expect(throws: WiringError.unsupportedScope(client: "Cursor")) {
      try client.apply(
        change(upserting: ["a": http(client, "a")], scope: .claudeProject(folder: "/r")))
    }
    #expect(!FileManager.default.fileExists(atPath: client.configURL.path))
  }

  @Test("Rewriting unchanged TOML blocks of ours leaves the file as it is")
  func tomlUnchangedBlocksStay() throws {
    let client = client(.toml, in: try scratchDirectory())
    let b = http(client, "b")
    let a = http(client, "a")
    try client.apply(change(upserting: ["b": b]))
    try client.apply(change(upserting: ["a": a]))
    let text = try String(contentsOf: client.configURL, encoding: .utf8)
    // b was written first, so it sits above a; a sorted re-render would swap them.
    #expect(
      text.range(of: "[mcp_servers.b]")!.lowerBound < text.range(of: "[mcp_servers.a]")!.lowerBound)

    #expect(try client.apply(change(upserting: ["a": a, "b": b])) == nil)
    #expect(try String(contentsOf: client.configURL, encoding: .utf8) == text)
  }
}
