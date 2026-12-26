// swift-tools-version: 6.0
import PackageDescription

// An MCP server that runs *inside* a Mac or iOS app, on the loopback interface.
//
// Six products, deliberately split, on the same rule `swift-support-kit` splits by:
//
//   MCPKit           The protocol. Foundation only — no sockets, no SwiftUI, no Security.
//                    Every rule in the specification is a pure function over a frame here,
//                    so the conformance suite runs offline, on any platform, with nothing
//                    bound. That is the whole reason this target has no dependencies.
//   MCPKitLoopback   The listener: a POSIX socket on 127.0.0.1, a hand-written HTTP/1.1
//                    parser, the Host/Origin/bearer checks and the Keychain token.
//   MCPKitUI         The settings panel every consuming app otherwise builds again.
//   MCPKitWiring     Writing the server into the MCP clients on this Mac: their config
//                    files, merged or spliced so nothing else in them moves. It depends on
//                    nothing here, because it never talks to the server — it describes one.
//   MCPKitSandbox    The folders a sandboxed Mac app lets agents reach: the person's grants,
//                    kept as security-scoped bookmarks, and every check an agent's path goes
//                    through before a byte is read or written. Foundation and Darwin only,
//                    macOS only, no actor: the tools reach files off the main actor, and the
//                    checks are tested without a view. Each app keeps its own rules of what
//                    a file may be (an extension, a cap); where a path leads is decided here,
//                    once, because six copies of it had already drifted apart.
//
// Why this is not part of `swift-support-kit`: that package CANNOT open a connection, and
// that is a requirement rather than a coincidence — it is what keeps the consuming apps'
// App Store privacy label at "Data Not Collected". This one binds a listening socket, so
// it needs its own package rather than a version of that one which quietly gained a
// network dependency. Same reasoning that produced `swift-cloudflare-kit`.
//
// The platform floor is macOS 15 / iOS 17 because nothing here needs more: a BSD socket,
// Foundation, and (in Loopback) Security for the token. The apps consuming it today all
// target macOS 26, and a floor raised to match them would lock out other consumers for no
// gain.
//
// `defaultLocalization` is what gives `Bundle.module` a localization table at all, and it names
// the language the source is written in. `MCPKitUI` owns a `Resources/Localizable.xcstrings`,
// because a bare `Text("…")` inside a package resolves against `Bundle.main`, the host app's
// bundle, finds no entry there, and draws the English key to a French user with no build error
// and no crash. Every string it draws goes through `localized(_:)`, which names `.module`, and
// `MCPKitUILocalizationTests` holds the catalog to the call sites, as swift-support-kit does.
//
// The other three have no catalog. What they say is mostly read by an agent (a fault, the
// write gate's refusal) or written into a file (a client's config). The exception is the few
// failures `MCPKitUI` shows as they come, the listener's and the Bastion link's, which are
// still English.
let package = Package(
  name: "swift-mcp-kit",
  defaultLocalization: "en",
  platforms: [.macOS(.v15), .iOS(.v17)],
  products: [
    .library(name: "MCPKit", targets: ["MCPKit"]),
    .library(name: "MCPKitLoopback", targets: ["MCPKitLoopback"]),
    .library(name: "MCPKitActivity", targets: ["MCPKitActivity"]),
    .library(name: "MCPKitUI", targets: ["MCPKitUI"]),
    .library(name: "MCPKitWiring", targets: ["MCPKitWiring"]),
    .library(name: "MCPKitSandbox", targets: ["MCPKitSandbox"]),
    .library(name: "MCPKitMarkdown", targets: ["MCPKitMarkdown"]),
    .library(name: "MCPKitAssistant", targets: ["MCPKitAssistant"]),
    .library(name: "MCPKitSymbols", targets: ["MCPKitSymbols"]),
  ],
  dependencies: [
    // Test-only: the official SDK's client, run against this kit's listener in
    // `MCPKitInteropTests`. No library target depends on it, and SwiftPM does not fetch a
    // dependency used only by a package's tests for the packages that depend on it, so the
    // apps never resolve it.
    .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0")
  ],
  targets: [
    .target(name: "MCPKit"),
    .target(name: "MCPKitLoopback", dependencies: ["MCPKit"]),
    // What agents report they are doing, and the views that show it. Depends on no socket, so
    // an iOS app can show tasks that reach it some other way.
    .target(
      name: "MCPKitActivity",
      dependencies: ["MCPKit"],
      resources: [.process("Resources")]
    ),
    .target(
      name: "MCPKitUI",
      dependencies: ["MCPKitLoopback", "MCPKitWiring", "MCPKitActivity", "MCPKitSymbols"],
      resources: [.process("Resources")]
    ),
    .target(name: "MCPKitWiring"),
    .target(name: "MCPKitSandbox"),
    // Agents' Markdown, drawn as it streams: the parser is Foundation only, the views SwiftUI
    // with AppKit text views on the Mac. Shared by the in-app assistant and Drakar, whose
    // renderer it was.
    .target(name: "MCPKitMarkdown"),
    // The kit's own symbols (`AgentsGlyph`), SwiftUI only: what the toolbar's button and the
    // assistant's panel both draw, and what an app draws to match them.
    .target(name: "MCPKitSymbols", resources: [.process("Resources")]),
    // The window's own assistant: the app's tools, called in-process, driven by a model
    // reached through the relay, for people who run no agent of their own. Opens a
    // connection, to the relay only.
    .target(
      name: "MCPKitAssistant",
      dependencies: ["MCPKit", "MCPKitMarkdown", "MCPKitSymbols"],
      resources: [.process("Resources")]
    ),
    .testTarget(name: "MCPKitTests", dependencies: ["MCPKit"]),
    .testTarget(name: "MCPKitLoopbackTests", dependencies: ["MCPKitLoopback"]),
    // The official SDK's client against a real listener, in both eras. The kit's own suites
    // check the kit against its reading of the specification; this checks it against a client
    // that passes the conformance suite, which is the reading agents actually run.
    .testTarget(
      name: "MCPKitInteropTests",
      dependencies: ["MCPKitLoopback", .product(name: "MCP", package: "swift-sdk")]),
    .testTarget(name: "MCPKitWiringTests", dependencies: ["MCPKitWiring"]),
    // Real folders, links, pipes and bookmarks in a scratch folder, the grants in a defaults
    // suite of the test's own.
    .testTarget(name: "MCPKitSandboxTests", dependencies: ["MCPKitSandbox"]),
    .testTarget(name: "MCPKitMarkdownTests", dependencies: ["MCPKitMarkdown"]),
    .testTarget(name: "MCPKitAssistantTests", dependencies: ["MCPKitAssistant", "MCPKit"]),
    .testTarget(name: "MCPKitSymbolsTests", dependencies: ["MCPKitSymbols"]),
    .testTarget(name: "MCPKitActivityTests", dependencies: ["MCPKitActivity", "MCPKit"]),
    // The client-wiring controller's policy, against config files in a scratch folder. No view
    // is drawn: what a row shows is a function of `status(of:)`, which is what this tests.
    .testTarget(name: "MCPKitUITests", dependencies: ["MCPKitUI", "MCPKitWiring"]),
    // Depends on no module: it reads the sources and the catalog off disk, so a lookup that
    // happens to resolve at runtime for the wrong reason cannot fool it.
    .testTarget(name: "MCPKitUILocalizationTests"),
  ]
)
