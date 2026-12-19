import Foundation
import Testing

@testable import MCPKit

@Suite("MCPServer")
struct ServerTests {

  private func server() -> MCPServer {
    var tools = ToolTable()
    tools.add(MCPTool(name: "read_thing", description: "Reads.", annotations: .readOnly)) { _ in
      .answer("one row", ["rows": 1])
    }
    tools.add(
      MCPTool(
        name: "write_thing", description: "Writes.", gate: .requiresWrites,
        annotations: .mutating(destructive: false))
    ) { _ in .text("wrote") }
    return MCPServer(
      info: ServerInfo(name: "TestServer", version: "1.0.0"),
      instructions: "Numbers are UTC.", tools: tools)
  }

  private func request(
    _ method: String, version: MCPVersion = .v20260728, params: JSONValue = .object([:])
  ) -> MCPRequest {
    MCPRequest(
      id: .int(1), method: method, params: params, version: version,
      clientInfo: ClientInfo(name: "T", version: "1"), clientCapabilities: .object([:]))
  }

  // MARK: - Discovery, both eras

  /// The stateless revision made `server/discover` mandatory: with no handshake there is
  /// nowhere else to state what the server is or which versions it accepts.
  @Test("server/discover reports identity and every supported version")
  func discover() async throws {
    let response = await server().respond(to: request("server/discover"), allowWrites: false)
    let result = try #require(response.body?["result"])
    // At this revision the identity rides in `_meta`, not in a `serverInfo` field.
    #expect(
      result["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == .string("TestServer"))
    #expect(result["serverInfo"] == nil)
    // `supportedVersions`, as the specification's `DiscoverResult` spells it. The kit sent
    // `protocolVersions` until 2026-12-19, and a client following the specification could not read it.
    let versions = try #require(result["supportedVersions"]?.arrayValue)
    #expect(result["protocolVersions"] == nil)
    #expect(versions.first == .string("2026-07-28"))
    #expect(versions.contains(.string("2025-11-25")))
    #expect(result["capabilities"]?["tools"] != nil)
    #expect(result["instructions"] == .string("Numbers are UTC."))
    // A `CacheableResult`: both fields are required.
    #expect(result["ttlMs"] == .int(MCPServer.listingTTL))
    #expect(result["cacheScope"] == .string("private"))
  }

  @Test("initialize echoes the version the client asked for")
  func initializeEchoes() async throws {
    let response = await server().respond(
      to: request(
        "initialize", version: .v20251125, params: ["protocolVersion": "2025-11-25"]),
      allowWrites: false)
    let result = try #require(response.body?["result"])
    #expect(result["protocolVersion"] == .string("2025-11-25"))
    #expect(result["serverInfo"]?["name"] == .string("TestServer"))
    #expect(result["instructions"] == .string("Numbers are UTC."))
  }

  /// One long-lived server answers every editor on the machine. A handshake that could only
  /// happen once would mean the second client to connect is refused for having arrived
  /// second — the bug the SDK's own guarded default has.
  @Test("initialize is idempotent across independent clients")
  func initializeIsIdempotent() async throws {
    let server = server()
    for _ in 0..<3 {
      let response = await server.respond(
        to: request(
          "initialize", version: .v20251125, params: ["protocolVersion": "2025-11-25"]),
        allowWrites: false)
      #expect(response.body?["result"] != nil)
      #expect(response.body?["error"] == nil)
    }
  }

  /// The kit has no channel for `notifications/tools/list_changed`: GET is 405, and there is
  /// no `subscriptions/listen`. Advertising `listChanged` promised a notification that never
  /// came, and a client trusting it would never re-read the listing after the write toggle.
  @Test("Neither discovery nor initialize advertises tools.listChanged")
  func noListChanged() async throws {
    let discover = await server().respond(to: request("server/discover"), allowWrites: false)
    let initialize = await server().respond(
      to: request(
        "initialize", version: .v20251125, params: ["protocolVersion": "2025-11-25"]),
      allowWrites: false)
    for response in [discover, initialize] {
      let tools = try #require(response.body?["result"]?["capabilities"]?["tools"])
      // Absent, not `false`: `false` is the default, and the wire has no reason to carry it.
      #expect(tools == .object([:]))
      #expect(tools["listChanged"] == nil)
    }
  }

  // MARK: - Ping

  /// 2025-06-18 and 2025-11-25 say the receiver MUST respond promptly to `ping`, with an
  /// empty result. Until 2026-12-19 the kit told a client pinging it that the method did not
  /// exist, which a keep-alive reads as a dead server.
  @Test("A handshake-era ping gets an empty result", arguments: [MCPVersion.v20251125, .v20250618])
  func handshakePing(_ version: MCPVersion) async throws {
    let response = await server().respond(to: request("ping", version: version), allowWrites: false)
    #expect(response.httpStatus == 200)
    #expect(response.body?["error"] == nil)
    let result = try #require(response.body?["result"])
    // The kit adds nothing: `resultType` is not in these revisions, and the optional `_meta`
    // is the stateless envelope's, which the handshake era does not get.
    #expect(result == .object([:]))
    #expect(result["resultType"] == nil)
    #expect(result["_meta"] == nil)
  }

  /// A ping before `initialize` has no version to send: no header, no `_meta`. The handshake
  /// revisions allow exactly that ping, so it parses, as the newest handshake revision.
  @Test("A ping that states no version parses, as the newest handshake revision")
  func versionlessPing() async throws {
    let body: JSONValue = ["jsonrpc": "2.0", "id": 7, "method": "ping"]
    let parsed = Dialect.parse(headers: HTTPHeaders([:]), body: try JSONEncoder().encode(body))
    let request = try #require(try? parsed.get())
    #expect(request.version == .latestHandshake)
    let response = await server().respond(to: request, allowWrites: false)
    #expect(response.httpStatus == 200)
    #expect(response.body?["result"] == .object([:]))
  }

  /// Any other request that states no version is still refused: only `ping` may come first.
  @Test("A tools/list that states no version is still refused")
  func versionlessListRefused() async throws {
    let body: JSONValue = ["jsonrpc": "2.0", "id": 8, "method": "tools/list"]
    let parsed = Dialect.parse(headers: HTTPHeaders([:]), body: try JSONEncoder().encode(body))
    #expect(throws: (any Error).self) { try parsed.get() }
  }

  /// 2026-07-28 removed `ping`. The refusal lives in `Dialect.parse`, not in `respond` (which
  /// would answer it), so this checks that the parse refuses it before `respond` is reached.
  @Test("A stateless ping is method-not-found")
  func statelessPing() async throws {
    let body: JSONValue = [
      "jsonrpc": "2.0", "id": 1, "method": "ping",
      "params": [
        "_meta": [
          "io.modelcontextprotocol/protocolVersion": "2026-07-28",
          "io.modelcontextprotocol/clientInfo": ["name": "T", "version": "1"],
          "io.modelcontextprotocol/clientCapabilities": [:],
        ]
      ],
    ]
    let headers = HTTPHeaders(["mcp-protocol-version": "2026-07-28", "mcp-method": "ping"])
    let parsed = Dialect.parse(headers: headers, body: try JSONEncoder().encode(body))
    let fault = try #require(parsed.failure)
    #expect(fault.code == .methodNotFound)
    #expect(fault.frame["error"]?["code"] == .int(-32601))
  }

  // MARK: - Stateless envelope

  @Test("A stateless result carries resultType and serverInfo")
  func statelessEnvelope() async throws {
    let response = await server().respond(to: request("tools/list"), allowWrites: false)
    let result = try #require(response.body?["result"])
    #expect(result["resultType"] == .string("complete"))
    #expect(
      result["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == .string("TestServer"))
  }

  /// Those two fields belong to the stateless revision. Emitting them to a handshake-era
  /// client would be inventing a field its schema does not have.
  @Test("A handshake-era result carries neither resultType nor cache fields")
  func handshakeEnvelope() async throws {
    let response = await server().respond(
      to: request("tools/list", version: .v20251125), allowWrites: false)
    let result = try #require(response.body?["result"])
    #expect(result["resultType"] == nil)
    #expect(result["ttlMs"] == nil)
    #expect(result["tools"] != nil)
  }

  @Test("tools/list is cacheable and private to this install")
  func listingIsCacheable() async throws {
    let response = await server().respond(to: request("tools/list"), allowWrites: false)
    let result = try #require(response.body?["result"])
    #expect(result["ttlMs"]?.intValue != nil)
    // The listing varies with a toggle only this user can see, so a shared intermediary
    // must never hand one user's listing to another.
    #expect(result["cacheScope"] == .string("private"))
  }

  // MARK: - The gate, end to end

  @Test("The listing honours the write gate")
  func listingHonoursGate() async throws {
    let off = await server().respond(to: request("tools/list"), allowWrites: false)
    let names = try #require(off.body?["result"]?["tools"]?.arrayValue).map { $0["name"] }
    #expect(names.contains(.string("read_thing")))
    #expect(!names.contains(.string("write_thing")))

    let on = await server().respond(to: request("tools/list"), allowWrites: true)
    #expect(try #require(on.body?["result"]?["tools"]?.arrayValue).count == 2)
  }

  @Test("A gated call is refused as a tool error, not a transport error")
  func gatedCallIsToolError() async throws {
    let response = await server().respond(
      to: request("tools/call", params: ["name": "write_thing", "arguments": [:]]),
      allowWrites: false)
    #expect(response.httpStatus == 200)
    // A JSON-RPC error would tell the model the transport failed; this tells it why.
    #expect(response.body?["error"] == nil)
    let result = try #require(response.body?["result"])
    #expect(result["isError"] == .bool(true))
  }

  @Test("A successful call returns structured content")
  func callReturnsStructured() async throws {
    let response = await server().respond(
      to: request("tools/call", params: ["name": "read_thing", "arguments": [:]]),
      allowWrites: false)
    let result = try #require(response.body?["result"])
    #expect(result["structuredContent"]?["rows"] == .int(1))
    #expect(result["isError"] == .bool(false))
  }

  /// `structuredContent` arrived in 2025-06-18, alongside `outputSchema`. A client on any
  /// supported revision that sees an `outputSchema` in `tools/list` requires it on the call:
  /// the TypeScript SDK 1.30.0 throws "has an output schema but did not return structured
  /// content" when it is missing.
  @Test("Every supported version gets structured content", arguments: MCPVersion.allCases)
  func everyVersionGetsStructured(_ version: MCPVersion) async throws {
    let response = await server().respond(
      to: request(
        "tools/call", version: version, params: ["name": "read_thing", "arguments": [:]]),
      allowWrites: false)
    let result = try #require(response.body?["result"])
    #expect(result["structuredContent"]?["rows"] == .int(1))
  }

  /// 2025-06-18 says a tool returning structured content SHOULD also return it serialized
  /// in a text block, for clients that predate the field. The later revisions drop that.
  @Test("2025-06-18 also gets the payload serialized as text")
  func oldestEraGetsTextBlockToo() async throws {
    let response = await server().respond(
      to: request(
        "tools/call", version: .v20250618, params: ["name": "read_thing", "arguments": [:]]),
      allowWrites: false)
    let result = try #require(response.body?["result"])
    let blocks = try #require(result["content"]?.arrayValue)
    #expect(blocks.count == 2)
    #expect(blocks.last?["text"]?.stringValue?.contains("\"rows\":1") == true)
  }

  // MARK: - Everything else

  @Test("A notification is accepted with no body")
  func notificationAccepted() async {
    let request = MCPRequest(
      id: nil, method: "notifications/initialized", params: .object([:]),
      version: .v20251125, clientInfo: nil, clientCapabilities: .object([:]))
    let response = await server().respond(to: request, allowWrites: false)
    #expect(response.httpStatus == 202)
    #expect(response.body == nil)
  }

  @Test("An unknown method is 404 with a method-not-found error")
  func unknownMethod() async throws {
    let response = await server().respond(to: request("tools/frobnicate"), allowWrites: false)
    #expect(response.httpStatus == 404)
    #expect(response.body?["error"]?["code"] == .int(-32601))
  }
}
