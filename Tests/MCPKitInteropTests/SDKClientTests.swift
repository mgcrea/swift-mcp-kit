import Foundation
import MCP
import MCPKit
import MCPKitLoopback
import Testing

/// The official Swift SDK's `Client` against a real `LoopbackListener`, in both eras.
///
/// Every other suite here checks the kit against its own reading of the specification, so a
/// misreading would pass them all. This one checks it against a client that passes the
/// conformance suite for 2025-11-25 and 2026-07-28, and that clients and gateways in the wild
/// are increasingly built on.
///
/// `.automatic` is the SDK's default: `server/discover` first, `initialize` only if that
/// fails. A kit that served the stateless revision badly would still connect, one era down,
/// and look fine, which is why the era is asserted every time rather than assumed.
@Suite(.serialized)
struct SDKClientTests {

  private static let token = "interop-token-do-not-ship"

  /// No 2025-06-18 era: SDK 1.0.0 cannot open there against this kit. `Client` sends
  /// `initialize` with `Version.latestHandshake` (2025-11-25) whatever the configuration, and
  /// accepts an older version only when the server answers with one. The kit echoes the
  /// version asked for, read from the body. `HTTPClientTransport(protocolVersion:)` sets only
  /// the `MCP-Protocol-Version` header before negotiation, which the kit does not read for
  /// `initialize`. Rewriting the body in `requestModifier` would test a client that does not
  /// exist. `RoundTripTests` covers 2025-06-18 over the wire with raw requests instead.
  enum Era: String, CaseIterable, CustomTestStringConvertible {
    case stateless, handshake

    var configuration: Client.Configuration {
      switch self {
      case .stateless: .default
      case .handshake: .handshake
      }
    }

    var expectedVersion: String {
      switch self {
      case .stateless: Version.v2026_07_28
      case .handshake: Version.v2025_11_25
      }
    }

    var testDescription: String { rawValue }
  }

  private func withServer<T>(
    port: Int, allowWrites: Bool = false, _ body: (URL) async throws -> T
  ) async throws -> T {
    var tools = ToolTable()
    tools.add(MCPTool(name: "read_thing", description: "Reads.", annotations: .readOnly)) { _ in
      .answer("one row", ["rows": 1])
    }
    tools.add(
      MCPTool(
        name: "echo", description: "Says it back.",
        properties: ["text": ["type": "string"]], required: ["text"],
        annotations: .readOnly)
    ) { arguments in
      .text(arguments["text"]?.stringValue ?? "<missing>")
    }
    tools.add(
      MCPTool(
        name: "write_thing", description: "Writes.", gate: .requiresWrites,
        annotations: .mutating(destructive: false))
    ) { _ in .text("wrote") }

    let listener = LoopbackListener(
      server: MCPServer(
        info: ServerInfo(name: "Interop", version: "1.0.0"),
        instructions: "Read before you write.", tools: tools),
      gate: RequestGate(port: port) { presented in
        guard let presented else { return .rejected }
        return constantTimeEquals(presented, Self.token) ? .accepted(client: "sdk") : .rejected
      },
      allowWrites: { allowWrites })

    listener.start(port: port)
    defer { listener.stop() }
    guard case .running = listener.state else {
      Issue.record("listener did not bind: \(listener.state)")
      throw CancellationError()
    }
    return try await body(URL(string: "http://127.0.0.1:\(port)/mcp")!)
  }

  private func transport(_ endpoint: URL, token: String? = token) -> HTTPClientTransport {
    HTTPClientTransport(endpoint: endpoint) { request in
      if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    }
  }

  /// Connects, runs `body`, and disconnects even when `body` throws, so a failure does not
  /// leave a client holding the next test's port.
  private func withClient<T>(
    _ endpoint: URL, era: Era, _ body: (Client, Client.ConnectionInfo) async throws -> T
  ) async throws -> T {
    let client = Client(name: "SDKInterop", version: "1.0.0", configuration: era.configuration)
    let info = try await client.connect(transport: transport(endpoint))
    do {
      let value = try await body(client, info)
      await client.disconnect()
      return value
    } catch {
      await client.disconnect()
      throw error
    }
  }

  private func text(of result: CallTool.Result) -> String {
    result.content.compactMap {
      if case .text(let string, _, _) = $0 { string } else { nil }
    }.joined()
  }

  // MARK: -

  @Test("The SDK connects in the era it asked for", arguments: Era.allCases)
  func connects(era: Era) async throws {
    let port = era == .stateless ? 18_901 : 18_911
    try await withServer(port: port) { endpoint in
      try await withClient(endpoint, era: era) { _, info in
        #expect(info.protocolVersion == era.expectedVersion)
        #expect(info.isStateless == (era == .stateless))
        #expect(info.serverInfo?.name == "Interop")
        #expect(info.capabilities.tools != nil)
        // `server/discover` carries no instructions; only `initialize` does.
        if era == .handshake { #expect(info.instructions == "Read before you write.") }
      }
    }
  }

  @Test("The listing decodes, annotations and schema included", arguments: Era.allCases)
  func listing(era: Era) async throws {
    let port = era == .stateless ? 18_902 : 18_912
    try await withServer(port: port) { endpoint in
      try await withClient(endpoint, era: era) { client, _ in
        let page = try await client.listTools()
        #expect(page.nextCursor == nil)
        #expect(page.tools.map(\.name) == ["read_thing", "echo"])
        let echo = try #require(page.tools.first { $0.name == "echo" })
        #expect(echo.annotations.readOnlyHint == true)
        #expect(echo.inputSchema.objectValue?["type"] == .string("object"))
        #expect(echo.inputSchema.objectValue?["required"] == .array([.string("text")]))
      }
    }
  }

  @Test("A call returns text and structured content", arguments: Era.allCases)
  func call(era: Era) async throws {
    let port = era == .stateless ? 18_903 : 18_913
    try await withServer(port: port) { endpoint in
      try await withClient(endpoint, era: era) { client, _ in
        let result = try await client.callTool(name: "read_thing")
        #expect(!result.isError)
        #expect(text(of: result).contains("one row"))
        #expect(result.structuredContent?.objectValue?["rows"] == .int(1))
      }
    }
  }

  @Test("Arguments the SDK encodes reach the handler intact", arguments: Era.allCases)
  func arguments(era: Era) async throws {
    let port = era == .stateless ? 18_904 : 18_914
    // Not ASCII and not short, so an encoding slip anywhere on the way would show.
    let said = "Élise a dit « bonjour » 👋 — \(String(repeating: "x", count: 300))"
    try await withServer(port: port) { endpoint in
      try await withClient(endpoint, era: era) { client, _ in
        let result = try await client.callTool(name: "echo", arguments: ["text": .string(said)])
        #expect(!result.isError)
        #expect(text(of: result) == said)
      }
    }
  }

  @Test("The write gate hides, refuses, and opens", arguments: Era.allCases)
  func writeGate(era: Era) async throws {
    let base = era == .stateless ? 18_905 : 18_915
    try await withServer(port: base, allowWrites: false) { endpoint in
      try await withClient(endpoint, era: era) { client, _ in
        #expect(try await !client.listTools().tools.map(\.name).contains("write_thing"))
        // A tool error the model can read, not a thrown protocol error.
        let refused = try await client.callTool(name: "write_thing")
        #expect(refused.isError)
        #expect(text(of: refused).contains("Allow writes"))
      }
    }
    try await withServer(port: base + 1, allowWrites: true) { endpoint in
      try await withClient(endpoint, era: era) { client, _ in
        #expect(try await client.listTools().tools.map(\.name).contains("write_thing"))
        let wrote = try await client.callTool(name: "write_thing")
        #expect(!wrote.isError)
        #expect(text(of: wrote) == "wrote")
      }
    }
  }

  /// The kit answers an unknown name with a tool error listing what exists, so a model can
  /// correct itself. The SDK documents a thrown `MCPError` as the other legal answer; this pins
  /// down which one the kit gives and that the SDK reads it.
  @Test("An unknown tool is a readable tool error", arguments: Era.allCases)
  func unknownTool(era: Era) async throws {
    let port = era == .stateless ? 18_907 : 18_917
    try await withServer(port: port) { endpoint in
      try await withClient(endpoint, era: era) { client, _ in
        let result = try await client.callTool(name: "no_such_tool")
        #expect(result.isError)
        #expect(text(of: result).contains("read_thing"))
      }
    }
  }

  @Test("Several calls on one connection, concurrently", arguments: Era.allCases)
  func concurrentCalls(era: Era) async throws {
    let port = era == .stateless ? 18_908 : 18_918
    try await withServer(port: port) { endpoint in
      try await withClient(endpoint, era: era) { client, _ in
        try await withThrowingTaskGroup(of: String.self) { group in
          for index in 0..<8 {
            group.addTask {
              let result = try await client.callTool(
                name: "echo", arguments: ["text": .string("call \(index)")])
              return self.text(of: result)
            }
          }
          var answers: Set<String> = []
          for try await answer in group { answers.insert(answer) }
          #expect(answers == Set((0..<8).map { "call \($0)" }))
        }
      }
    }
  }

  /// `Client.ping()` sends a real `ping` on a handshake connection. The 2025-11-25 schema
  /// says the receiver MUST answer it; the kit used to answer -32601.
  @Test("The SDK's ping is answered in the handshake era")
  func handshakePing() async throws {
    try await withServer(port: 18_921) { endpoint in
      try await withClient(endpoint, era: .handshake) { client, info in
        #expect(info.protocolVersion == Version.v2025_11_25)
        try await client.ping()
        // Twice, to show the first left nothing behind.
        try await client.ping()
      }
    }
  }

  /// At 2026-07-28 `Client.ping()` never sends `ping`, which that revision removed: it sends
  /// `server/discover` instead, the stateless way to ask whether a server is there, so it
  /// succeeds. A raw `ping` still goes out unchecked (the SDK refuses nothing locally), and the
  /// kit refuses it with -32601, as the SDK's own server does.
  @Test("At 2026-07-28 the SDK pings with server/discover, and a raw ping is refused")
  func statelessPing() async throws {
    try await withServer(port: 18_922) { endpoint in
      try await withClient(endpoint, era: .stateless) { client, info in
        #expect(info.protocolVersion == Version.v2026_07_28)
        try await client.ping()
        await #expect {
          _ = try await client.send(Ping.request()).value
        } throws: { error in
          guard case .methodNotFound = error as? MCPError else { return false }
          return true
        }
      }
    }
  }

  /// The kit has no channel for `notifications/tools/list_changed`. The SDK's `listChanged` is
  /// a `Bool` that decodes an absent key as `false`, so this cannot tell absent from `false`;
  /// the unit suite checks the key is absent.
  @Test("The SDK sees no tools.listChanged", arguments: Era.allCases)
  func noListChanged(era: Era) async throws {
    let port = era == .stateless ? 18_923 : 18_924
    try await withServer(port: port) { endpoint in
      try await withClient(endpoint, era: era) { _, info in
        #expect(info.protocolVersion == era.expectedVersion)
        let tools = try #require(info.capabilities.tools)
        #expect(tools.listChanged == false)
      }
    }
  }

  @Test("A wrong token fails the connect rather than hanging it")
  func wrongToken() async throws {
    try await withServer(port: 18_920) { endpoint in
      let client = Client(
        name: "SDKInterop", version: "1.0.0",
        configuration: Client.Configuration(protocolMode: .automatic, connectTimeout: .seconds(20)))
      await #expect(throws: (any Error).self) {
        try await client.connect(transport: transport(endpoint, token: "wrong"))
      }
      await client.disconnect()
    }
  }
}
