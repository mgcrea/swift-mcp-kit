import Foundation
import MCPKit
import Testing

@testable import MCPKitAssistant

/// A relay that answers each turn with the next scripted list of events, and keeps what it
/// was sent.
final class ScriptedRelay: RelayTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var script: [[RelayEvent]]
  private(set) var requests: [RelayTurnRequest] = []
  /// What `skills()` answers; nil throws.
  var catalog: AssistantSkillCatalog? = .empty
  private(set) var catalogFetches = 0
  /// What each `upload` answers, by the call's index; the default throws.
  var uploaded: @Sendable (Int) throws -> URL = { _ in throw URLError(.notConnectedToInternet) }
  private(set) var uploads: [Data] = []

  init(_ script: [[RelayEvent]]) { self.script = script }

  func skills() async throws -> AssistantSkillCatalog {
    let catalog = lock.withLock {
      catalogFetches += 1
      return self.catalog
    }
    guard let catalog else { throw URLError(.notConnectedToInternet) }
    return catalog
  }

  func upload(image: Data, mimeType: String) async throws -> URL {
    let index = lock.withLock {
      uploads.append(image)
      return uploads.count - 1
    }
    return try uploaded(index)
  }

  func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
    let events: [RelayEvent] = lock.withLock {
      requests.append(request)
      return script.isEmpty ? [] : script.removeFirst()
    }
    return AsyncThrowingStream { continuation in
      for event in events { continuation.yield(event) }
      continuation.finish()
    }
  }
}

/// A relay whose one turn is fed by the test.
private struct FedRelay: RelayTransport {
  let events: AsyncThrowingStream<RelayEvent, any Error>
  func skills() async throws -> AssistantSkillCatalog { .empty }
  func upload(image: Data, mimeType: String) async throws -> URL { throw URLError(.badURL) }
  func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> { events }
}

private func text(_ value: String) -> JSONValue {
  .object(["type": "text", "text": .string(value)])
}

private func toolUse(_ id: String, _ name: String, _ input: JSONValue) -> JSONValue {
  .object(["type": "tool_use", "id": .string(id), "name": .string(name), "input": input])
}

private func table() -> ToolTable {
  var table = ToolTable()
  table.add(
    MCPTool(
      name: "find_person", title: "Find a person", description: "Finds a person.",
      properties: ["name": ["type": "string"]], annotations: .readOnly)
  ) { arguments in
    .answer("One match.", ["id": "p1", "name": arguments["name"] ?? .null])
  }
  table.add(
    MCPTool(
      name: "edit", description: "Edits.", gate: .requiresWrites,
      annotations: .mutating(destructive: false))
  ) { _ in .text("Edited.") }
  table.add(
    MCPTool(name: "report_progress", description: "Reports.", annotations: .readOnly)
  ) { _ in .text("ok") }
  return table
}

private let configuration = AssistantConfiguration(
  app: "test", appName: "Test", instructions: "Test instructions.",
  withheldTools: ["report_progress"])

@MainActor
private func answered(_ session: AssistantSession) async {
  while session.isWorking { await Task.yield() }
}

@MainActor
@Suite("The assistant's conversation loop")
struct AssistantSessionTests {
  @Test("A stopped reply keeps every word received, though text is shown in batches")
  func stoppedStreamIsWhole() async throws {
    let (events, feed) = AsyncThrowingStream<RelayEvent, any Error>.makeStream()
    let session = AssistantSession(
      configuration: configuration, transport: FedRelay(events: events), tools: table())
    session.send("Who?")
    for word in ["One", " two", " three"] { feed.yield(.text(word)) }
    while session.items.last?.kind == .reply("") || session.items.count < 2 { await Task.yield() }
    // The first words are shown at once; the rest may still be waiting for their batch.
    for _ in 0..<50 { await Task.yield() }
    session.stop()
    await answered(session)
    #expect(session.items.map(\.kind).contains(.reply("One two three")))
  }

  @Test("Clearing mid-reply leaves nothing to come back")
  func clearedStreamStaysCleared() async throws {
    let (events, feed) = AsyncThrowingStream<RelayEvent, any Error>.makeStream()
    let session = AssistantSession(
      configuration: configuration, transport: FedRelay(events: events), tools: table())
    session.send("Who?")
    feed.yield(.text("One"))
    feed.yield(.text(" two"))
    while session.items.count < 2 { await Task.yield() }
    session.clear()
    try await Task.sleep(for: AssistantSession.showInterval * 2)
    #expect(session.items.isEmpty)
  }

  @Test("The app hears of a question before any tool of it runs, and not of an empty one")
  func onQuestion() async {
    let relay = ScriptedRelay([[.message(content: [text("Yes.")], stopReason: "end_turn")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    var heard: [Int] = []
    session.onQuestion = { heard.append(relay.requests.count) }
    session.send("  ")
    session.send("Who?")
    await answered(session)
    #expect(heard == [0])
  }

  private func suggesting() -> AssistantSession {
    var configuration = configuration
    configuration.suggestions = ["Who is Marie?", "Who is Paul?"]
    return AssistantSession(
      configuration: configuration, transport: ScriptedRelay([]), tools: table())
  }

  @Test("A suggestion waits for consent in the composer, and what was written there comes back")
  func proposedSuggestion() {
    let session = suggesting()
    session.draft = "And her brother"
    let refused = session.propose("Who is Marie?")
    #expect(session.draft == "Who is Marie?")
    session.withdraw(refused)
    #expect(session.draft == "And her brother")

    _ = session.propose("Who is Marie?")
    session.takeDraft()
    #expect(session.draft == "And her brother")
    session.takeDraft()
    #expect(session.draft.isEmpty)
  }

  @Test("With nothing written, a suggestion turned down stays, and the next one replaces it")
  func suggestionTurnedDown() {
    let session = suggesting()
    session.withdraw(session.propose("Who is Marie?"))
    #expect(session.draft == "Who is Marie?")
    session.withdraw(session.propose("Who is Paul?"))
    #expect(session.draft == "Who is Paul?")
    session.takeDraft()
    #expect(session.draft.isEmpty)
  }

  @Test("A suggestion the person typed themselves is their writing")
  func typedSuggestion() {
    let session = suggesting()
    session.draft = "Who is Marie?"
    session.withdraw(session.propose("Who is Paul?"))
    #expect(session.draft == "Who is Marie?")
  }

  @Test("A suggestion turned down in one panel leaves what another panel wrote or took since")
  func suggestionsOfTwoPanels() {
    let session = suggesting()
    session.draft = "And her brother"
    let first = session.propose("Who is Marie?")
    let second = session.propose("Who is Paul?")
    session.withdraw(first)
    #expect(session.draft == "Who is Paul?")
    session.withdraw(second)
    #expect(session.draft == "And her brother")

    let third = session.propose("Who is Marie?")
    session.draft = "Who is Marie's aunt?"
    session.withdraw(third)
    #expect(session.draft == "Who is Marie's aunt?")
    // Asked, it gives way to what the suggestion had displaced.
    session.takeDraft()
    #expect(session.draft == "And her brother")
  }

  @Test func aReplyWithoutToolsEndsTheQuestion() async {
    let relay = ScriptedRelay([
      [
        .text("Hel"), .text("lo."),
        .message(content: [text("Hello.")], stopReason: "end_turn"),
        .usage(used: 3, allowance: 100),
      ]
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("  Hi  ")
    await answered(session)

    #expect(session.items.map(\.kind) == [.question("Hi"), .reply("Hello.")])
    #expect(session.usage?.used == 3)
    #expect(session.error == nil)
    #expect(relay.requests.count == 1)
    #expect(relay.requests[0].system.contains("Test instructions."))
    #expect(relay.requests[0].messages == [["role": "user", "content": [text("Hi")]]])
  }

  @Test func toolCallsRunInProcessAndTheirResultsGoBack() async throws {
    let relay = ScriptedRelay([
      [
        .message(
          content: [text("Let me look."), toolUse("t1", "find_person", ["name": "Ada"])],
          stopReason: "tool_use")
      ],
      [.message(content: [text("Ada is p1.")], stopReason: "end_turn")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Who is Ada?")
    await answered(session)

    #expect(relay.requests.count == 2)
    let second = relay.requests[1].messages
    #expect(second.count == 3)
    #expect(second[1]["role"] == "assistant")
    let result = try #require(second[2]["content"]?[0])
    #expect(result["type"] == "tool_result")
    #expect(result["tool_use_id"] == "t1")
    #expect(result["is_error"] == false)
    // The lede and the structured data both reach the model.
    let blocks = try #require(result["content"]?.arrayValue)
    #expect(blocks.count == 2)
    #expect(blocks[1]["text"]?.stringValue?.contains("\"p1\"") == true)

    guard case .tool(let call) = session.items[2].kind else {
      Issue.record("No tool row")
      return
    }
    #expect(call.title == "Find a person")
    #expect(call.summary == "Ada")
    #expect(call.state == .done)
    #expect(session.items.last?.kind == .reply("Ada is p1."))
  }

  @Test("The app words what a call is about, and the kit's line stands in where it does not")
  func theAppWordsASummary() async throws {
    var configuration = configuration
    configuration.callSummary = { tool, input in
      guard tool == "find_person", let name = input["name"]?.stringValue else { return nil }
      return name.isEmpty ? "" : "\(name) Lovelace"
    }
    let relay = ScriptedRelay([
      [
        .message(
          content: [
            toolUse("t1", "find_person", ["name": "Ada"]),
            toolUse("t2", "find_person", ["name": "", "tree": "x"]),
            toolUse("t3", "nothing_known", ["name": "Ada"]),
          ],
          stopReason: "tool_use")
      ],
      [.message(content: [text("Done.")], stopReason: "end_turn")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Who is Ada?")
    await answered(session)

    func summaries() -> [String] {
      session.items.compactMap { item in
        if case .tool(let call) = item.kind { call.summary } else { nil }
      }
    }
    // Worded beside the tools, so it may land after the answer.
    for _ in 0..<200 where summaries().last?.isEmpty != false {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(summaries() == ["Ada Lovelace", "", "Ada"])
  }

  @Test("An answer does not wait for a call to be worded, and one cleared then stays empty")
  func clearedWhileWordingASummary() async throws {
    let (asked, ask) = AsyncStream<Void>.makeStream()
    let (answer, give) = AsyncStream<Void>.makeStream()
    var configuration = configuration
    configuration.callSummary = { _, _ in
      ask.yield()
      for await _ in answer { break }
      return "Late"
    }
    let relay = ScriptedRelay([
      [.message(content: [toolUse("t1", "find_person", ["name": "x"])], stopReason: "tool_use")],
      [.message(content: [text("Done.")], stopReason: "end_turn")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Look")
    for await _ in asked { break }
    await answered(session)
    #expect(session.items.last?.kind == .reply("Done."))
    // The row shows meanwhile, with no id in it.
    guard case .tool(let call) = session.items[1].kind else {
      Issue.record("No tool row")
      return
    }
    #expect(call.summary.isEmpty)
    #expect(call.state == .done)
    session.clear()
    give.yield()
    try await Task.sleep(for: .milliseconds(20))
    #expect(session.items.isEmpty)
  }

  @Test func withheldAndGatedToolsAreNotOfferedAndRefused() async throws {
    let relay = ScriptedRelay([
      [
        .message(
          content: [toolUse("t1", "report_progress", [:]), toolUse("t2", "edit", [:])],
          stopReason: "tool_use")
      ],
      [.message(content: [text("Done.")], stopReason: "end_turn")],
    ])
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: table(), allowWrites: { false })
    session.send("Change it.")
    await answered(session)

    #expect(relay.requests[0].tools.map(\.name) == ["find_person"])
    let results = try #require(relay.requests[1].messages[2]["content"]?.arrayValue)
    #expect(results.count == 2)
    #expect(results.allSatisfy { $0["is_error"] == true })
  }

  @Test func aRelayErrorStopsTheQuestionAndIsKept() async {
    let relay = ScriptedRelay([
      [
        .error(
          RelayError(code: .allowanceExhausted, message: "This month's questions are used up."))
      ]
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Hi")
    await answered(session)

    #expect(session.error?.code == .allowanceExhausted)
    #expect(session.items.map(\.kind) == [.question("Hi")])
  }

  @Test func tryHarderAppliesToOneFollowUpOnly() async {
    let relay = ScriptedRelay(
      Array(
        repeating: [
          .text("Hello."), .message(content: [text("Hello.")], stopReason: "end_turn"),
        ], count: 3))
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Hi")
    await answered(session)
    session.send("Check again", stronger: true)
    await answered(session)
    session.send("Thanks")
    await answered(session)
    #expect(relay.requests.map(\.effort) == [.standard, .harder, .standard])
  }

  @Test func tryHarderSpentAsksAgainWithTheStandardModel() async {
    let relay = ScriptedRelay([
      [.error(RelayError(code: .harderExhausted, message: "Try Harder is used up."))],
      [.text("Hello."), .message(content: [text("Hello.")], stopReason: "end_turn")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.effort = .harder
    session.send("Hi")
    await answered(session)

    #expect(relay.requests.map(\.effort) == [.harder, .standard])
    #expect(relay.requests[1].messages == relay.requests[0].messages)
    #expect(session.effort == .standard)
    #expect(session.error == nil)
    #expect(session.items.count == 3)
    guard case .notice = session.items[1].kind else {
      Issue.record("Expected a notice saying why the answer uses the standard model")
      return
    }
    #expect(session.items[2].kind == .reply("Hello."))
  }

  @Test func aRelayErrorThrownBeforeTheTurnIsKeptAsItself() async {
    struct NoCredential: RelayTransport {
      func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
        AsyncThrowingStream {
          $0.finish(throwing: RelayError(code: .noSubscription, message: "No subscription."))
        }
      }
    }
    let session = AssistantSession(
      configuration: configuration, transport: NoCredential(), tools: table())
    session.send("Hi")
    await answered(session)

    #expect(session.error?.code == .noSubscription)
  }

  @Test func clearingWhileAToolRunsLeavesTheNewTranscriptAlone() async throws {
    let relay = ScriptedRelay([
      [
        .message(content: [toolUse("t1", "slow", .object([:]))], stopReason: "tool_use")
      ],
      [.message(content: [text("Late.")], stopReason: "end_turn")],
      [.message(content: [text("Fresh.")], stopReason: "end_turn")],
    ])
    var tools = ToolTable()
    tools.add(MCPTool(name: "slow", description: "Takes a while.", annotations: .readOnly)) {
      _ in
      try? await Task.sleep(for: .milliseconds(200))
      return .text("Done.")
    }
    let session = AssistantSession(configuration: configuration, transport: relay, tools: tools)
    session.send("Hi")
    while !session.items.contains(where: { if case .tool = $0.kind { true } else { false } }) {
      await Task.yield()
    }
    session.clear()
    #expect(!session.isWorking)
    try await Task.sleep(for: .milliseconds(400))
    #expect(session.items.isEmpty)
    #expect(session.error == nil)
    #expect(relay.requests.count == 1)
  }

  @Test func aQuestionAfterAnUnansweredOneJoinsIt() async {
    let relay = ScriptedRelay([
      [.error(RelayError(code: .unavailable, message: "Down."))],
      [.message(content: [text("Yes.")], stopReason: "end_turn")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("First")
    await answered(session)
    session.send("Second")
    await answered(session)

    #expect(
      relay.requests[1].messages == [["role": "user", "content": [text("First"), text("Second")]]])
    #expect(session.error == nil)
  }

  @Test func theTurnLimitStopsALoopingModel() async {
    let loop: [RelayEvent] = [
      .message(content: [toolUse("t", "find_person", ["name": "x"])], stopReason: "tool_use")
    ]
    let relay = ScriptedRelay(Array(repeating: loop, count: 5))
    var limited = configuration
    limited.maxTurns = 3
    let session = AssistantSession(configuration: limited, transport: relay, tools: table())
    session.send("Loop")
    await answered(session)

    #expect(relay.requests.count == 3)
    guard case .notice = session.items.last?.kind else {
      Issue.record("No notice at the limit")
      return
    }
  }

  @Test func longToolTextIsCutAndSaysSo() async throws {
    var tools = ToolTable()
    tools.add(MCPTool(name: "big", description: "Big.", annotations: .readOnly)) { _ in
      .text(String(repeating: "a", count: 500))
    }
    let relay = ScriptedRelay([
      [.message(content: [toolUse("t", "big", [:])], stopReason: "tool_use")],
      [.message(content: [text("ok")], stopReason: "end_turn")],
    ])
    var small = configuration
    small.maxToolResultCharacters = 100
    let session = AssistantSession(configuration: small, transport: relay, tools: tools)
    session.send("Big")
    await answered(session)

    let block = try #require(relay.requests[1].messages[2]["content"]?[0]?["content"]?[0])
    let sent = try #require(block["text"]?.stringValue)
    #expect(sent.hasPrefix(String(repeating: "a", count: 100) + "\n\n[Cut at 100 of 500"))
  }

  @Test func relayEventsDecodeFromTheirJSON() {
    #expect(RelayEvent(json: ["type": "text", "text": "Hi"]) == .text("Hi"))
    #expect(
      RelayEvent(json: ["type": "error", "code": "no_subscription", "message": "Subscribe."])
        == .error(RelayError(code: .noSubscription, message: "Subscribe.")))
    #expect(RelayEvent(json: ["type": "ping"]) == nil)
    #expect(
      HTTPRelayTransport.event(#"{"type":"usage","used":1,"allowance":2}"#)
        == .usage(used: 1, allowance: 2))
  }
}
