import Foundation

/// An MCP client installed on this Mac, and the file it keeps its servers in.
///
/// The catalog below is every client the apps on this package write to. Three of them take a
/// `command` only, and `acceptsHTTP` says so:
///
/// - **Claude Desktop** runs every local server as a `command`; its config is validated
///   against a stdio-only schema.
/// - **Windsurf** spells a remote server `serverUrl`, and its header shape is unverified.
/// - **LM Studio** holds bare `url` entries with no header anywhere in its file, so an entry
///   carrying a token is unverified there. A client that quietly ignores an entry is worse
///   than one that spawns a process.
///
/// An app that serves loopback HTTP and has no stdio bridge, which is every app on
/// `MCPKitLoopback` alone, lists `catalog(home:).filter(\.acceptsHTTP)`. Bastion and Cupertino
/// ship a bridge and reach all nine.
public struct WiringClient: Identifiable, Hashable, Sendable {

  /// What the file is written in.
  public enum Format: Hashable, Sendable {
    /// Strict JSON, servers under `rootKey` — `mcpServers` for most, `servers` for VS Code.
    case json(rootKey: String)
    /// `WiringTOML`: spliced in place, never re-encoded.
    case toml
  }

  public let id: String
  public let displayName: String
  public let configURL: URL
  public let format: Format
  /// Asked of LaunchServices first, which finds an app wherever it lives.
  public let bundleID: String?
  /// Paths whose presence says the client is installed — the only evidence a CLI has.
  public let evidence: [URL]
  /// An SF Symbol for a client with no app icon to draw.
  public let symbol: String
  /// A caveat worth showing beside the client.
  public let note: String?
  /// Whether an entry with a `url` and a bearer header is known to work here. False for the
  /// clients that are reached through a `command` only.
  public let acceptsHTTP: Bool
  /// Whether the file also holds per-folder blocks, `projects["<folder>"].mcpServers`, which
  /// `WiringScope.claudeProject` writes. Claude Code's alone.
  public let holdsClaudeProjects: Bool
  /// The key a TOML file's HTTP entry carries its headers under. Two clients share
  /// `[mcp_servers.<name>]` and disagree here: Codex reads `http_headers`, Grok Build reads
  /// `headers` and ignores `http_headers` with a warning, which would leave it reaching the
  /// server with no token. Unused by a JSON file, whose key is always `headers`.
  public let tomlHeadersKey: String

  public init(
    id: String, displayName: String, configURL: URL, format: Format, bundleID: String? = nil,
    evidence: [URL] = [], symbol: String, note: String? = nil, acceptsHTTP: Bool = true,
    holdsClaudeProjects: Bool = false, tomlHeadersKey: String = "http_headers"
  ) {
    self.id = id
    self.displayName = displayName
    self.configURL = configURL
    self.format = format
    self.bundleID = bundleID
    self.evidence = evidence
    self.symbol = symbol
    self.note = note
    self.acceptsHTTP = acceptsHTTP
    self.holdsClaudeProjects = holdsClaudeProjects
    self.tomlHeadersKey = tomlHeadersKey
  }

  public var rootKey: String {
    switch format {
    case .json(let rootKey): return rootKey
    case .toml: return WiringTOML.rootKey
    }
  }

  /// Where LaunchServices finds the client's app, for its icon. `nil` for a CLI.
  public var applicationURL: URL? {
    bundleID.flatMap { Workspace.application(bundleIdentifier: $0) }
  }

  /// Deliberately not `which`: an app launched by Finder inherits `PATH=/usr/bin:/bin` and
  /// would miss every Homebrew and npm-global install there is.
  public var isInstalled: Bool {
    if let bundleID, Workspace.application(bundleIdentifier: bundleID) != nil { return true }
    let fm = FileManager.default
    if evidence.contains(where: { fm.fileExists(atPath: $0.path) }) { return true }
    // A config file is evidence too: nothing but the client writes one.
    return fm.fileExists(atPath: configURL.path)
  }
}

// MARK: - The catalog

extension WiringClient {

  /// Every client, in the order the apps list them. The Claude Code row is the default config
  /// folder's; an app that knows about other `CLAUDE_CONFIG_DIR` folders adds a row per folder
  /// with `claudeCode(configURL:…)` and `claudeCodeConfigURL(directory:home:)`.
  public static func catalog(home: URL) -> [WiringClient] {
    [
      .claudeCode(
        configURL: claudeCodeConfigURL(directory: nil, home: home),
        evidence: [
          home.appending(path: ".claude"),
          URL(filePath: "/opt/homebrew/bin/claude"),
          URL(filePath: "/usr/local/bin/claude"),
        ]),
      .claudeDesktop(home: home), .cursor(home: home), .lmStudio(home: home),
      .windsurf(home: home), .visualStudioCode(home: home), .codex(home: home),
      .antigravity(home: home), .grok(home: home),
    ]
  }

  /// The file a Claude Code config folder keeps its user-scope servers in.
  ///
  /// The asymmetry is Claude Code's own: the default folder is `~/.claude`, but its file is
  /// `~/.claude.json`, beside it. A folder named by `CLAUDE_CONFIG_DIR` keeps its file inside.
  /// `~/.claude/.claude.json` exists on a Mac that has run a recent Claude Code, holding
  /// first-run bookkeeping and no servers, so a rule of the shape "the `.claude.json` in the
  /// folder" picks the wrong file for the default one. Pass `nil` for the default folder.
  public static func claudeCodeConfigURL(directory: URL?, home: URL) -> URL {
    guard let directory else { return home.appending(path: ".claude.json") }
    let standardized = directory.standardizedFileURL.resolvingSymlinksInPath()
    let defaultFolder = home.appending(path: ".claude").standardizedFileURL
      .resolvingSymlinksInPath()
    if standardized == defaultFolder { return home.appending(path: ".claude.json") }
    return directory.appending(path: ".claude.json")
  }

  /// Claude Code's user-scope servers — the top-level `mcpServers` every session reads.
  ///
  /// The file is a parameter because it moves: `~/.claude.json` for the default config folder,
  /// but `<folder>/.claude.json`, *inside* the folder, for one named by `CLAUDE_CONFIG_DIR`. An
  /// app that knows about several accounts makes one client per folder.
  public static func claudeCode(
    configURL: URL, evidence: [URL] = [], id: String = "claude-code",
    displayName: String = "Claude Code"
  ) -> WiringClient {
    WiringClient(
      id: id, displayName: displayName, configURL: configURL,
      format: .json(rootKey: "mcpServers"), evidence: evidence, symbol: "terminal",
      holdsClaudeProjects: true)
  }

  /// One client, not three: the ChatGPT app, the Codex CLI and the IDE extension read this one
  /// file, so separate rows would write the same key twice and a removal from any would take
  /// out the others.
  public static func codex(home: URL) -> WiringClient {
    WiringClient(
      id: "codex", displayName: "ChatGPT & Codex",
      configURL: home.appending(path: ".codex/config.toml"), format: .toml,
      // The ChatGPT app took the CLI's name.
      bundleID: "com.openai.codex",
      evidence: [
        home.appending(path: ".codex"),
        URL(filePath: "/Applications/ChatGPT.app"),
        URL(filePath: "/opt/homebrew/bin/codex"),
        URL(filePath: "/usr/local/bin/codex"),
      ],
      symbol: "terminal",
      note: "The ChatGPT app, the Codex CLI and the IDE extension all read this file.")
  }

  public static func cursor(home: URL) -> WiringClient {
    WiringClient(
      id: "cursor", displayName: "Cursor",
      configURL: home.appending(path: ".cursor/mcp.json"),
      format: .json(rootKey: "mcpServers"),
      // Cursor ships under its Electron packager's id.
      bundleID: "com.todesktop.230313mzl4w4u92",
      evidence: [URL(filePath: "/Applications/Cursor.app")],
      symbol: "cursorarrow")
  }

  /// `User/mcp.json`, never `User/settings.json`: that one is JSONC, and a round trip through
  /// `JSONSerialization` would delete every comment somebody wrote in it.
  public static func visualStudioCode(home: URL) -> WiringClient {
    WiringClient(
      id: "vscode", displayName: "Visual Studio Code",
      configURL: home.appending(path: "Library/Application Support/Code/User/mcp.json"),
      format: .json(rootKey: "servers"),
      bundleID: "com.microsoft.VSCode",
      evidence: [
        URL(filePath: "/Applications/Visual Studio Code.app"),
        URL(filePath: "/opt/homebrew/bin/code"),
        URL(filePath: "/usr/local/bin/code"),
      ],
      symbol: "chevron.left.forwardslash.chevron.right")
  }

  /// Command entries only: its config is validated against a stdio-only schema.
  public static func claudeDesktop(home: URL) -> WiringClient {
    WiringClient(
      id: "claude-desktop", displayName: "Claude Desktop",
      configURL: home.appending(
        path: "Library/Application Support/Claude/claude_desktop_config.json"),
      format: .json(rootKey: "mcpServers"),
      bundleID: "com.anthropic.claudefordesktop",
      evidence: [URL(filePath: "/Applications/Claude.app")],
      symbol: "sparkles", acceptsHTTP: false)
  }

  /// Command entries only. LM Studio does take a URL — its own config may hold remote servers —
  /// but as a bare `url` with no header anywhere in the file, so an entry carrying a token is
  /// unverified here.
  public static func lmStudio(home: URL) -> WiringClient {
    WiringClient(
      id: "lm-studio", displayName: "LM Studio",
      configURL: home.appending(path: ".lmstudio/mcp.json"),
      format: .json(rootKey: "mcpServers"),
      bundleID: "ai.elementlabs.lmstudio",
      evidence: [URL(filePath: "/Applications/LM Studio.app"), home.appending(path: ".lmstudio")],
      symbol: "cpu", acceptsHTTP: false)
  }

  /// Command entries only: Windsurf's documented remote shape is a `serverUrl`, and whether it
  /// sends a header from one is unverified.
  public static func windsurf(home: URL) -> WiringClient {
    WiringClient(
      id: "windsurf", displayName: "Windsurf",
      configURL: home.appending(path: ".codeium/windsurf/mcp_config.json"),
      format: .json(rootKey: "mcpServers"),
      bundleID: "com.exafunction.windsurf",
      evidence: [
        URL(filePath: "/Applications/Windsurf.app"), home.appending(path: ".codeium/windsurf"),
      ],
      symbol: "wind", acceptsHTTP: false)
  }

  /// Antigravity CLI (`agy`).
  ///
  /// `agy mcp add` writes a remote server Windsurf's way, `serverUrl` + `headers`, but agy
  /// 1.5.18 reads `type`/`url`/`headers` as well: a loopback probe saw `Authorization: Bearer …`
  /// on `initialize` and `tools/list` from both shapes. `agy mcp disable` adds `disabled: true`
  /// beside the entry's keys, which an update keeps. Its own edits rewrite the file `0644`,
  /// token included, until the next write here puts it back to `0600`.
  ///
  /// Evidence is the CLI, never `~/.gemini` alone, which Gemini CLI shares. No `bundleID`: the
  /// Antigravity IDE is a separate application, and nothing yet says it reads this file.
  public static func antigravity(
    home: URL,
    systemExecutables: [URL] = [
      URL(filePath: "/opt/homebrew/bin/agy"), URL(filePath: "/usr/local/bin/agy"),
    ]
  ) -> WiringClient {
    WiringClient(
      id: "antigravity", displayName: "Antigravity CLI",
      configURL: home.appending(path: ".gemini/config/mcp_config.json"),
      format: .json(rootKey: "mcpServers"),
      evidence: [
        home.appending(path: ".gemini/antigravity-cli"), home.appending(path: ".local/bin/agy"),
      ] + systemExecutables,
      symbol: "terminal")
  }

  /// Grok Build (`grok`).
  ///
  /// The same `[mcp_servers.<name>]` table as Codex, but headers under `headers`: grok 1.0.92
  /// reports `http_headers` as an unrecognized field and drops it. It needs no `type`, a `url`
  /// is what makes an entry streamable HTTP, as in Codex.
  ///
  /// Grok also reads `mcpServers` from `~/.claude.json`, so a Mac whose default Claude Code
  /// folder is wired already reaches the server from Grok. An entry here outranks that one —
  /// `grok inspect` lists the `config.toml` entry and not the other — which is what makes
  /// writing it worth it: Grok stops depending on one Claude account's file.
  ///
  /// The installer puts the binary in `~/.grok/bin` and links it from `~/.local/bin`. No
  /// `bundleID`: the Grok app is a chat client, and nothing says it reads this file.
  public static func grok(
    home: URL,
    systemExecutables: [URL] = [
      URL(filePath: "/opt/homebrew/bin/grok"), URL(filePath: "/usr/local/bin/grok"),
    ]
  ) -> WiringClient {
    WiringClient(
      id: "grok", displayName: "Grok Build",
      configURL: home.appending(path: ".grok/config.toml"), format: .toml,
      evidence: [
        home.appending(path: ".grok/bin/grok"), home.appending(path: ".local/bin/grok"),
      ] + systemExecutables,
      symbol: "terminal",
      note: "Grok Build also reads Claude Code's ~/.claude.json; an entry here takes precedence.",
      tomlHeadersKey: "headers")
  }
}
