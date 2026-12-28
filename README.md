# swift-mcp-kit

[![swift](https://img.shields.io/badge/swift-6.0-orange.svg)](https://swift.org)
[![platforms](https://img.shields.io/badge/platforms-macOS%2015%20%7C%20iOS%2017-lightgrey.svg)](#requirements)
[![license](https://img.shields.io/github/license/mgcrea/swift-mcp-kit.svg)](./LICENSE)

An [MCP](https://modelcontextprotocol.io) server that runs **inside** a Mac app, on the
loopback interface — so an agent can read what the app knows and ask it to do things,
without the app growing a backend.

It speaks the stateless `2026-07-28` revision **and** the two handshake-era revisions before
it, from one endpoint.

```swift
var tools = ToolTable()
tools.add(MCPTool(name: "list_sites", description: "Every site.", annotations: .readOnly)) { _ in
  .answer("3 sites", ["sites": [...]])
}

let listener = LoopbackListener(
  server: MCPServer(info: ServerInfo(name: "Almanac", version: "1.0.0"), tools: tools),
  gate: RequestGate(port: 8788, verify: tokenStore.verdict(for:)),
  allowWrites: { userDefaults.bool(forKey: "mcpAllowWrites") })

listener.start(port: 8788)
```

## Why dual-era

The stateless `2026-07-28` revision is cheap to serve because of what it *removed*. There is
no `initialize` handshake, no `Mcp-Session-Id`, no GET stream and no stream resumability, so
a server is one `POST` endpoint and a pure function. `MCPKit` has no dependencies and no
sockets, and its whole suite runs offline.

Speaking the older revisions too is not nostalgia. The `@modelcontextprotocol/sdk` in wide
use is 1.30.0, whose `LATEST_PROTOCOL_VERSION` is `2025-11-25`. A server that spoke only the
newest revision would be correct and unusable at the same time.

| | `2025-06-18` | `2025-11-25` | `2026-07-28` |
| --- | --- | --- | --- |
| Negotiation | `initialize` | `initialize` | `server/discover`, per-request `_meta` |
| Sessions | `Mcp-Session-Id` | `Mcp-Session-Id` | none |
| Result envelope | plain | plain | `resultType`, `ttlMs`, `cacheScope` |
| `structuredContent` | read, plus a text copy | read | read |

## Why not the official Swift SDK

The official [swift-sdk](https://github.com/modelcontextprotocol/swift-sdk)
[reached 1.0](https://www.swift.org/blog/swift-sdk-for-mcp-reaches-1.0/) in December 2026. It
serves `2026-07-28` and every handshake revision, passes the conformance suite as a client
and as a server, and covers the whole specification: resources, prompts, elicitation, tasks
and OAuth included. This kit was written while it was at 0.12.1, without the stateless
revision, which was the first reason to write one. That reason is gone. These remain:

- **No dependencies.** `MCPKit` is Foundation only. The SDK brings swift-system, swift-log,
  swift-crypto and Yams into every app that links it.
- **A value, not an actor.** `MCPServer` is a pure function of the request and the write
  toggle, which is what lets the suite run with nothing bound. The SDK's `Server` and
  transports are actors with registered handlers, and in the handshake era, sessions.
- **The write gate and the audit line are the point of the package.** A tool hidden from the
  listing and refused when called while writes are off, and one audit entry per request
  naming who the token said it was. The SDK could do both through handlers of our own, and
  those handlers are most of what is here.
- **The listener stays either way.** The SDK's HTTP server transports open no socket, so
  `MCPKitLoopback` (the listener, the `Host`/`Origin`/bearer checks, the Keychain token)
  would be kept as it is.
- **What the SDK adds, no app here serves yet.** Every consuming app offers tools only.
  Resources, prompts, elicitation or tasks would be the reason to look again.
- **iOS 17, for what it is worth.** The SDK needs iOS 18. Every consuming app targets iOS 26,
  so this weighs least.

What the SDK does here is check the kit. `MCPKitInteropTests` runs its `Client` against a real
`LoopbackListener`, once at `2026-07-28` and once through `initialize`: connecting, listing,
calling, arguments, the write gate, an unknown tool, concurrent calls, `ping`, the advertised
capabilities and a wrong token. The SDK always asks for `2025-11-25`, so `2025-06-18` is
covered by raw requests in `RoundTripTests` instead. It is
a test-only dependency, and SwiftPM does not fetch a dependency used only by a package's tests
for the packages that depend on it, so no app resolves it.

Its first run found the kit's `server/discover` answering `protocolVersions` where the
specification says `supportedVersions`. Every suite of the kit's own passed, having been
written from the same misreading, and a client that follows the specification could not
connect at `2026-07-28` at all. The SDK does not fall back to `initialize` on a result it
cannot read.

## Why this is not part of `swift-support-kit`

[`swift-support-kit`](https://github.com/mgcrea/swift-support-kit) **cannot open a
connection**, and that is a requirement rather than a coincidence: it is what keeps the
consuming apps' App Store privacy label at "Data Not Collected". This package binds a
listening socket, so it needs its own home rather than a version of that one which quietly
gained a network dependency. Same reasoning that produced
[`swift-cloudflare-kit`](https://github.com/mgcrea/swift-cloudflare-kit).

## The nine products

| | |
| --- | --- |
| `MCPKit` | The protocol. Foundation only — no sockets, no SwiftUI. Every specification rule is a pure function over a frame, which is what lets the suite run offline on any platform. |
| `MCPKitLoopback` | The listener: a POSIX socket on `127.0.0.1`, a hand-written HTTP/1.1 parser, the `Host`/`Origin`/bearer checks, and the Keychain token. |
| `MCPKitActivity` | What agents say they are doing: `AgentActivityStore`, the card a window draws (`AgentActivityOverlay`), the toolbar's list and the settings row. SwiftUI and `MCPKit` only, so it builds for iOS. See [Agent activity](#agent-activity). |
| `MCPKitUI` | The settings panel every consuming app otherwise builds again, a row per MCP client with Configure and Remove, `BastionRow`, and a toolbar button with a status light. |
| `MCPKitSymbols` | `AgentsGlyph` draws the dotted MCP triangle, a sparkle for its apex, in the toolbar, assistant panel and app menus. `AgentGlow` and `AgentGlowLayer` light what an agent just changed on an app's canvas: how long, and the band of colour along the outlines the app gives. `agentGlow(_:in:accent:second:)` puts the same light round a SwiftUI row, and `waitsToBeSeen(_:)` on the window’s document view keeps what changed while the person was elsewhere lit until they are back. |
| `MCPKitWiring` | Writing the server into the MCP clients installed on this Mac (the nine in `WiringClient.catalog`, over HTTP or a stdio bridge) so nobody pastes a token into a config by hand. |
| `MCPKitSandbox` | The folders a sandboxed Mac app lets agents reach, kept as security-scoped bookmarks, and every check a path goes through before a byte is read or written. macOS only, Foundation and Darwin. See [Granted folders](#granted-folders). |
| `MCPKitMarkdown` | Streaming Markdown for a chat transcript: a block parser that tolerates a half-received message, and the SwiftUI views that draw it. Taken from Drakar. |
| `MCPKitAssistant` | An in-app assistant for people with no agent of their own: `AssistantSession` runs the app's `ToolTable` in-process against a relay that holds the model key and checks the app's subscription, and `AssistantPanel` draws the conversation. `AssistantSubscription` is the app's StoreKit subscription, shown to the relay on every turn and offered in the App Store's sheet when there is none; with `trialProductID:` (opt-in, e.g. Calque Pro) the buyer's own purchase of that product, never a Family Sharing copy, stands in when no subscription runs, for the relay's one-off trial (`trial_ended` once spent), and a task keeps the credential it began with to its end, stopping with `no_subscription` rather than move to another account; the panel says so over the composer, and `trialOffer(_:action:)` adds the app's way to that purchase beside Subscribe; `HTTPRelayTransport(app:subscription:)` reaches the fleet's relay (`AssistantRelay`); `assistantWindowStyle()` places the title and controls in a dedicated Mac window’s toolbar. The composer offers Try Harder for one follow-up at a time outside open tasks. In a document window it shares the right column with the inspector: `AssistantSideColumn` holds the two, `AssistantToolbarToggle` and `InspectorToolbarToggle` choose (their bindings from `AssistantSideColumnPane.isShown(column:pane:)`), last in the toolbar and side by side. The MCP server has no button beside them: `mcpServer { … }` puts its `MCPToolbarButton`, with `besideAssistant()`, in the panel’s header, and the toggle’s `light:`, from `MCPStatus.assistantLight(_:)`, lights it, with the column away, while an agent works, is turned away or the server fails; an app where the person can hide the Assistant toggle shows the server’s button in its place. `moreActions { … }` and `separateWindow { … }` fill the header’s More menu, which stays in reach under `conversationDisabled(_:)`, where `title(_:)` names what the conversation is about; the header shows what is left of the allowance as a bar and its figure, the session’s own or the balance an app gives with `allowance(_:showPlans:)`, a click then opening the app’s plans; the draft is the session’s (`draft`), so the column can be taken away and put back, and `onQuestion` fires as a question is asked, where an app settles which document it is about; `callSummary` in the configuration words what a tool’s row says after the tool’s title, for an app to name what the call gives by id; the panel’s `onAsk(_:)` fires just before it, for an app whose windows each have a panel on the one conversation. A streaming reply is shown in batches of 50 ms and followed only from its end: scrolling up to read stays put. With skills published, the assistant can ask the person a question and offer its answers (`ask_skill_question`, with a skill loaded or not): the panel draws them as buttons, or as boxes to tick, under the reply, and an app with a view of its own reads `openQuestion` and calls `answer(_:)`; typing an answer always works. Use `windowWelcome { ... }` to replace the standard mark, hint and example questions while keeping the app’s starters. Skills the app publishes to the relay are offered when the tools they require are (`capabilities` names the operations), and loaded with a kit tool, `load_skill`; `send(_:task:)` opts a question into one of the relay's tasks (`AssistantTask(type:vendors:)`, vendors approved explicitly, `[.anthropic]` by default): the app checks the answer when `onTaskAnswered` fires, then calls `retryTask(feedback:)`, which replays no edit, or `reportTaskOutcome(_:)`, and a relay with no policy for the type (`task_unconfigured`) gets the question as an ordinary turn, the only refusal the kit falls back from; `imageTransport: .upload` sends tools' pictures by address rather than inline, never resized. Skills and pictures are designed in Calque's `docs/superpowers/specs/2026-12-13-assistant-skills-design.md`. The design is in [`docs/superpowers/specs/2026-12-11-in-app-assistant-design.md`](docs/superpowers/specs/2026-12-11-in-app-assistant-design.md). |

## Agent activity

An agent working for minutes can tell the person what it is doing, in a card over the app's
window, with links to the things it names. MCP has no way for a client to push progress to a
server, so it is a tool: `table.addProgressTool(prefix:target:mentionKinds:sink:)` adds
`<prefix>_report_progress`, always listed and read-only, and `AgentReport.instructions(toolName:)`
is the paragraph to add to the server's instructions.

```swift
let store = AgentActivityStore()            // one for the app, memory only
store.resolver = PersonLinks(…)             // the app's AgentMentionResolver
store.isShown = prefs.bool(forKey: "agentReports")   // kept in line with the preference

table.addProgressTool(
  prefix: "filiation", target: AgentTarget(name: "tree", description: "…"),
  mentionKinds: ["person": "a person's id"]
) { report in
  // The target as the agent wrote it (a name, a prefix, nothing): resolved to the app's own
  // key, so a window can tell its tasks, or refused with a sentence the agent reads.
  var report = report
  report.target = try await resolveTree(report.target)
  return try await store.receiver(report)
}

// In each window:
canvas.overlay(alignment: .topTrailing) {
  AgentActivityOverlay(store: store) { $0.target == tree.id.uuidString }
}
// And the toolbar button lists the tasks once the store is in its environment:
MCPToolbarButton(…).environment(store)
```

An app with one window passes no `target` and matches every task. `MCPActivity.record(_:at:)`
given the whole `AuditEntry` also keeps the last tool called, which `MCPStatusLabel` names.

A message is Markdown with bold, italic and two kinds of link: `mcp:<kind>/<id>`, which the
app's `AgentMentionResolver` labels (its own name for the thing, or plain text for what it
withholds) and opens, and `https`, drawn with its host. No other link is ever clickable. The
design: [docs/superpowers/specs/2026-12-03-agent-activity-design.md](docs/superpowers/specs/2026-12-03-agent-activity-design.md).

## Security

The bind address is `127.0.0.1` and **is not configurable**. "Bind address" as a preference
is how `0.0.0.0` ends up in a support thread as a workaround. The port is a preference; the
interface is not.

Checks run in this order, and the order is the property rather than the tidiness:

1. **`Host` must be loopback.** This is what closes DNS rebinding, where a page the user
   visits resolves a name it controls to `127.0.0.1` and then talks to this server.
2. **`Origin`, if present, must be loopback.** Absent is allowed — real MCP clients are not
   browsers and send none, so requiring it would refuse every genuine caller.
3. **Then the bearer token**, compared in constant time.
4. **Only then the route.** An unauthenticated caller that could tell `404` from `405` would
   be able to map the endpoints before presenting a credential.

Reversing 1 and 3 would turn the refusal into a measurement: a rebinding probe would learn
from the status code whether the token it guessed was valid.

Four further decisions worth knowing about:

- **A locked Keychain is `503`, never `401`.** "I cannot tell" is a different answer from
  "no", and collapsing them tells a correctly-configured user their credential is bad.
- **"No token" and "wrong token" get the identical sentence.** An error that distinguished
  them would confirm a guess was well-formed, which is halfway to right.
- **`GET` and `DELETE` on the endpoint answer `405`, not `404`.** A `404` sends an older
  client hunting for the deprecated HTTP+SSE endpoint instead of telling it the truth.
- **A body nested more than 64 deep is a parse error** (`Dialect.maximumDepth`), measured by a
  scan of its bytes before anything decodes it. The decode recurses on a connection thread of
  512 KB, and a body about 300 deep ran it out of stack and took the app with it. A body that
  is not UTF-8 (one holding a zero byte, as UTF-16 and UTF-32 always do) is refused first,
  since the scan reads UTF-8 and the decoder would read the others.

## `GET /health` and the audit line

A liveness route answering `{ok, server, version, protocolVersions, writesAllowed}` — the
protocol versions a build speaks are otherwise only discoverable by guessing wrong. Behind the
token, like everything else.

An optional `AuditSink` gets exactly one entry per request, refusals included. `AuditEntry`
**cannot carry arguments**, and that is why it is a type rather than a closure over the frame:
a tool that takes a secret must be auditable without the audit becoming the place that secret
gets written down.

```swift
LoopbackListener(server: server, gate: gate, allowWrites: { … }) { entry in
  logger.info("\(entry.method ?? "?") \(entry.name ?? "-") \(entry.outcome)")
}
```

It tells `writeGateRefused` apart from an ordinary `toolError` — "an agent tried a write while
the gate was off" is the line worth having. And it keeps two identities apart: `client` is who
the **token** said this was; `declaredClient` is what the request claimed in `_meta`, which is
self-reported, trivially forged, and never an input to a decision.

## The write gate

Tools declare a `ToolGate`, and with writes off a gated tool is **absent from `tools/list`**
rather than offered and refused — a model handed a tool it will always be refused for will
plan around it and then report a failure the person cannot act on. It is *also* refused at
call time, because `tools/list` is advisory: a client may hold a cached listing, or call a
name it guessed.

`ToolGate` is deliberately **not** the same thing as `readOnlyHint`. A tool that writes an
export file is honestly `readOnlyHint: false`, and putting a data-export feature behind a
safety switch would be the wrong reading of both. The gate governs changes to the user's
data, preferences and credentials.

The refusal tells the agent to turn on "Allow writes" in the app. An app that knows where its
switch is says so in its own words with `ToolTable.writeGateRefusal`:

```swift
tools.writeGateRefusal = { name in
  String(localized: "'\(name)' changes a document. Turn on Allow writes in Settings › MCP Server.")
}
```

## Images

A tool that draws something hands it back inline: `ToolResult.image(_:data:mimeType:_:)` sends
a lede, the picture as base64, and the structured data about it. Inline rather than a path,
because the server lives in an app, and a sandboxed app's container is often where the client
on the same Mac cannot read; every supported revision takes `image` content.

```swift
.image("The plot at 1:500.", data: png, mimeType: "image/png", ["metres_per_pixel": 0.25])
```

Base64 costs a third more than the bytes, so send an image the size it is meant to be seen.

## Configuring clients

A server nobody can reach is a switch that does nothing, and reaching this one by hand means
pasting a port and a bearer token into another application's config file. `MCPKitWiring` does
that write, and undoes it:

```swift
let server = WiredServer(key: "almanac", url: "http://127.0.0.1:8788/mcp", token: token)
let client = WiringClient.claudeCode(configURL: home.appending(path: ".claude.json"))

switch client.status(of: server) {
case .notConfigured, .stale: try client.configure(server)
case .taken: break  // somebody else's server is under that key: ask, then configure(force:)
default: break
}
try client.unwire(server)
```

The files belong to other applications, so every write holds the same rules:

- **Nothing that is not ours moves.** JSON is merged by key; a `config.toml` (Codex's, Grok's) is spliced
  line by line and never re-encoded, so its comments and prose survive byte for byte. A shape
  the splice could corrupt (`mcp_servers` defined at the top of the file, a server whose value
  spans lines) is refused by line, and so is an update to our own block that would drop a key
  somebody added to it and the scanner cannot read back (a float, a datetime, a multi-line
  string).
- **Ownership is our key *and* a loopback URL.** Every app on this package serves
  `http://127.0.0.1:<port>/mcp`, so a rule reading only the URL would let one app's Remove
  delete another's entry.
- **A key already holding somebody else's server is refused** unless the caller forces it.
- **Every write is backed up, atomic, 0600,** refused if the file changed since it was read,
  and skipped entirely when it would change nothing.

`WiringClient.catalog(home:)` holds the nine clients: Claude Code, Claude Desktop, Cursor,
LM Studio, Windsurf, VS Code, ChatGPT & Codex, Antigravity CLI and Grok Build. Codex and Grok
Build share `[mcp_servers.<name>]` but not its headers key (`http_headers` and `headers`), which
each client carries as `tomlHeadersKey`. Three of them, Claude Desktop,
LM Studio and Windsurf, take a `command` only (`acceptsHTTP` is false), so an app with no stdio
bridge lists `catalog(home:).filter(\.acceptsHTTP)`. A Claude Code row per `CLAUDE_CONFIG_DIR`
folder is `claudeCode(configURL:…)` with `claudeCodeConfigURL(directory:home:)`, which knows the
default folder's file sits beside it rather than inside.

### Several entries, a bridge, a folder

An app that serves more than one server (a gateway with a key per profile, an app with a key
per surface) writes them in one `apply`, with its own rule for which entries are ours:

```swift
let entries = Dictionary(uniqueKeysWithValues: surfaces.map { surface in
  ("cupertino-\(surface.id)",
   client.entry(for: client.acceptsHTTP
     ? .http(url: "http://127.0.0.1:\(port)/s/\(surface.id)", token: token)
     : .command(path: bridge, args: ["--server=\(surface.id)"])))
})
try client.apply(WiringChange(
  upserting: entries, removing: .keys(switchedOff), owns: isOurs,
  backupSuffix: "cupertino-backup"))
```

An entry of ours that is rewritten keeps every key that is not one of `WiringMerge.ownedKeys`
(`disabled`, `enabled = false`, a timeout), and loses every key of its old shape, so switching
between HTTP and a bridge never leaves a `url` beside a `command`. `scope:
.claudeProject(folder:)` writes into `projects["<folder>"].mcpServers` of Claude Code's file
instead, which every session opened in that folder reads, and nothing else in the file moves.

### A row per client

`MCPKitUI` draws the list, so an app does not write it again. `MCPClientWiring` holds the
policy (which clients, what each one's file says, when a config may be rewritten unasked) and
`MCPClientRow` is one client's line in a settings `Form`, with Configure, Update, Remove and
Replace…:

```swift
let wiring = MCPClientWiring(
  appName: "Drakar", key: "drakar", autoRewires: true, subsystem: "io.mgcrea.drakar",
  url: { "http://127.0.0.1:\(port)/mcp" }, token: { controller.token })

Section("Clients") {
  ForEach(wiring.clients) { MCPClientRow(client: $0, wiring: wiring) }
}
```

Call `wiring.rewire()` after the token is regenerated or the port moves: it updates each client
already holding a stale entry of ours, and never one nobody configured. Pass `autoRewires: false`
for a Debug build that writes the same key as the installed app with a token of its own.

### Handing the server to Bastion

[Bastion](https://bastion.mgcrea.io) can stand in front of a loopback server: the token in its
Keychain instead of every client's config, each call in its Activity window, and a write switch
of its own over the tools that change data. `BastionLink` asks it to, with a link rather than a
file write, so a sandboxed app can do it too:

```swift
let link = BastionLink(
  server, displayName: "Pochette", summary: "Tags, renames and organizes music files.",
  writeTools: ["pochette_edit_tags", "pochette_move_files", "pochette_undo"])
if BastionLink.installedApplication != nil { try await link.open() }
```

`open()` opens `bastion://add-server?…` in Bastion itself, found by bundle identifier and never
by scheme alone, because any app may claim a scheme and this link carries the token. Bastion
reads it with `BastionLink(link:)`, the same type, shows what it was handed, and adds nothing
until the person confirms. Only a literal `127.0.0.1` or `[::1]` URL is accepted.

In a settings form, `MCPKitUI.BastionRow` is the whole row: the button where Bastion is
installed, and where it is not, a sentence on what Bastion is with a link to its site. The
closure runs when the button is pressed, so the token is read then:

```swift
BastionRow { BastionLink(server, displayName: "Pochette", writeTools: Tools.writeTools) }
```

### A toolbar button, with a light

A server two levels into Settings is a server nobody finds. `MCPToolbarButton` puts it in the
window's toolbar, with a light that means the same in every app: none while nothing listens,
green while the server does, pulsing once at each request, orange when a request was turned
away for its token (a client set up before a Regenerate), red when the listener failed. The
pulse is one beat per request rather than an effect left running: an animation inside an
`NSToolbar` item has AppKit lay the whole toolbar out at every frame.
Its popover holds the switch and the status, with small buttons beside the server's title for
the guide, the app's setup section (a page in place, with a way back) and Settings.

There is no connection to call connected: each request stands alone over loopback HTTP. So the
light reads `MCPActivity`, when a request was last served and last turned away, which the app
records from its `AuditSink` on the main actor:

```swift
audit: { [weak self] entry in
  guard let kind = MCPActivity.Kind(entry.outcome) else { return }
  let date = Date.now
  Task { @MainActor in self?.activity.record(kind, at: date) }
}
```

A sandboxed app cannot write a client's config, so its setup section is `MCPCopySetup`: a
client to pick, its configuration to copy with the token, and Add to Bastion. An app that may
write the configs puts its own client rows there instead. `isAvailable: false` and the
`unavailable` view are for a server behind a purchase:

```swift
MCPToolbarButton(
  isAvailable: pro.isPro, isEnabled: $isEnabled, state: mcp.state, activity: mcp.activity,
  access: Text("Agents can read and preview, and change nothing."),
  unavailableSettingsTitle: "See Pro…", openSettings: { /* select the pane, open Settings */ }
) { port in
  MCPCopySetup(serverName: "pochette", port: port, token: { mcp.token }) { token in
    BastionLink(WiredServer(key: "pochette", url: "http://127.0.0.1:\(port)/mcp", token: token),
      displayName: "Pochette", writeTools: Tools.writeTools)
  }
} unavailable: {
  Text("The MCP server comes with Pro.")
}
```

`MCPStatusLabel` is the same status line for a settings form.

The popover's words are the kit's, translated in its own catalog (see
[Localization](#localization)). Two places say more than a translation can fix, so an app may
word them itself: `status:` draws the line under the switch in place of `MCPStatusLabel`, whose
`.starting` says the server starts with the app's window, and `MCPCopySetup`'s `hint:` says
where each client's copied text goes in place of `setupHint`:

```swift
MCPToolbarButton(
  isEnabled: $isEnabled, state: mcp.state, activity: mcp.activity, openSettings: showSettings
) { status in
  ServerStatusLine(status: status)  // the app's own view
} setup: { port in
  MCPCopySetup(serverName: "maquette", port: port, token: { mcp.token }) { token in
    MCPSetup.bastionLink(port: port, token: token)
  } hint: { snippet in
    Text(Wording.setupHint(snippet))
  }
}
```

### A first task with an agent

A server that is on and configured still leaves the person with nothing to ask. `MCPGuideSheet`
is one page of four steps: turn the server on, choose what the agent may see (the app's own
`access` view), connect a client (the app's `setup`, as in the popover, with a line that turns
from "Waiting for an agent…" to "Claude Code connected" once a request is served), and copy one
of the app's `MCPStarter` prompts. It turns no switch by itself; a starter that needs writes
offers the write switch beside it. `.guide(_:action:)` on `MCPToolbarButton` adds a question mark
to the popover that opens it:

```swift
MCPToolbarButton(/* … */)
  .guide(Text("Research with an Agent…")) { isShowingGuide = true }

MCPGuideSheet(
  title: Text("Research with an Agent"), isAvailable: pro.isPro, isEnabled: $isEnabled,
  allowsWrites: $allowsWrites, state: mcp.state, activity: mcp.activity,
  starters: [MCPStarter(id: "gaps", title: "Find what is missing", detail: "Changes nothing.",
    prompt: "In Filiation, …")]
) { port in
  MCPCopySetup(/* … */)
} access: {
  Picker("Living people", selection: $policy) { /* … */ }
} unavailable: {
  Text("The MCP server comes with Pro.")
}
```

The connected line names the client from `MCPActivity.lastClient`, the name it gave of itself,
which only `record(_ entry: AuditEntry, at:)` keeps: record the whole entry, not its kind. A
client of the handshake era gives its name in `initialize` alone, so a call that names nobody
leaves the last name as it was.

## Localization

`MCPKitUI` and `MCPKitActivity` ship their own strings in English, French, German, Italian and
Spanish, each in its own `Sources/<module>/Resources/Localizable.xcstrings`. Which language shows follows **the app's**
language, not the Mac's: an English-only app on a French Mac stays English throughout, and an app
translated into one of those languages gets the panel, the toolbar button and its popover in it,
beside its own screens. An app that ships a language the kit lacks shows the kit's words in
English inside its translated window.

Two kinds of text, two catalogs:

- **What the kit says** — the status lines, "Allow writes", the setup hints, "Add to Bastion…",
  `MCPStatus.summary` — lives in the kit's catalog and is looked up with `bundle: .module`. The
  app has nothing to add.
- **What the app says** — `access:`, `unavailableSettingsTitle:`, the `status:`, `hint:` and
  `unavailable` views — is a `LocalizedStringKey` or a view of its own, resolved in the app's
  catalog like any other string it writes. Where such a parameter has a default, the default is
  the kit's word already translated, handed over as a key the app's catalog does not hold, so it
  draws as it is.

Names and paths are not translated: Bastion, Claude Code, Codex, Cursor, VS Code, MCP,
`~/.codex/config.toml`, `127.0.0.1`. Nor is anything that leaves the app: the configuration
`MCPCopySetup` copies, what an agent is told, what `MCPKitWiring` writes. Two failures `MCPKitUI`
shows as they come are still English: the listener's (`LoopbackListener.State.failed`) and
Bastion link's.

Every lookup goes through `localized(_:)` rather than a bare `Text("…")`, because a literal inside
a package resolves against `Bundle.main` and silently draws English. That hides the literal from
Xcode's extractor, so `MCPKitUILocalizationTests` does the extractor's job: every call site has an
entry, every entry has a call site, every shipped language is complete, no literal reaches SwiftUI
unwrapped, no entry generates a Swift symbol (Xcode 26 turns "MCP Server" and "MCP server" into
one, which breaks every app linking the module while `swift build` stays green), and the catalog
compiles with `xcstringstool` into every language. Each translation also keeps its key's format
specifiers, names and paths.

Adding a string means adding its French, German, Italian and Spanish in the same commit
(`CatalogScanner.shippedLanguages`). A new UI module joins `CatalogScanner.Module.all`. To edit a
catalog by script, Python's `json.dumps(d, indent=2, separators=(',', ': '), ensure_ascii=False,
sort_keys=True)` plus a final newline reproduces these files byte for byte (checked 2026-12-03).
The `' : '` separator Xcode writes in the apps' own catalogs rewrites every line here.

## Granted folders

A sandboxed app reads only what the person handed it, so an agent's path is a file it cannot
open. `MCPSandboxFolders` is a list of folders the person chose in Settings › MCP Server, each
kept as an app-scoped security-scoped bookmark under the app's own defaults key. A path is
reached only when it lies inside one of them once `..` and every symbolic link are resolved.

```swift
static let exports = MCPSandboxFolders(key: "mcpExportFolders", formerKey: "mcpExportFolder",
                                       access: .readWrite)

try exports.grant(panelURL)                       // the pane's Add
exports.granted                                   // the pane's rows, path and bookmark
let data = exports.read(path, limit: 10 << 20)    // Result<Data, MCPSandboxRefusal>
exports.write([(path, pdf)], replacing: overwrite,
              name: { ($0 as NSString).pathExtension.lowercased() == "pdf" ? $0 : nil })
```

- One list per purpose. Read-only or read-write is fixed when the bookmark is made, so an app
  with an images grant and a documents grant keeps two. A purpose that should hold one folder
  is still a list whose pane offers no Add once it has one.
- `formerKey` carries a single bookmark kept before the list into it.
- `~/` is the person's home from `getpwuid_r`, never the container. A control character makes
  no path, so a NUL cannot cut the system's C string short.
- `..` is folded in the words before the disk is asked, so a file outside is never said to
  exist or not. Both a folder's path and its `realpath` count (`/tmp`, `/private/tmp`).
  Inside is strictly inside, component by component: `~/Recherches2` is not in `~/Recherches`.
- Nested grants both stay; a refusal names the innermost.
- A stale bookmark is made again when a tool resolves it, never while the pane draws.
- A read opens with `O_NOFOLLOW | O_NONBLOCK`, then checks `fstat` and `F_GETPATH` before a
  byte is read, so a pipe or a folder swapped in for a link after the check is refused.
- A write resolves the parent by path, as the copies it replaces did: a folder swapped for a
  link between the check and the write is followed (a later `openat` could close that).
- A write resolves the parent, makes no folder, replaces only a plain file and only when asked,
  and lands through a hidden file and `renamex_np`, every file of a call or none.
- `withAccess { scope in … }` opens every folder's scope for one call. `openSession()` keeps
  them open past it, for a send or an import that outlives the tool call; `refresh()` it after
  the pane's Remove.

What a file may be is the app's: its extensions (the `name` rule), its caps (`limit`), a
package not to write into (checked on the `Destination` answered, whose `root` is where the
granted folder begins once resolved). `open(_:)` hands over a checked `FileHandle` for a file
streamed rather than read whole. `MCPSandboxRefusal` is a
case per check, and `sentence(for:_:)` words it for the agent in English with the app's name
and its settings path (`MCPSandboxWording`). That sentence is part of the security surface:
it is what tells an agent to ask the person rather than look for another way in.

## Requirements

macOS 15+ / iOS 17+, Swift 6. The floor is what the package needs — a BSD socket,
Foundation, and `Security` for the token — not what its consumers target.

Building the tests needs Swift 6.2.3 or later, because `MCPKitInteropTests` builds the
official SDK. Its first run fetches the SDK, and it binds ports 18901 to 18920 on loopback.

Mac Catalyst is supported, toolbar button and Bastion included, for an app that must be
Catalyst on the Mac (one reading HomeKit, say). Under Catalyst the pasteboard is UIKit's, and
Bastion is found and its link opened through LaunchServices as on the Mac: the link goes out
only when the app that claims `bastion://` is Bastion itself, since it carries the token.

## License

MIT
