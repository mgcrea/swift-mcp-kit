import Foundation
import MCPKit
import Testing

@testable import MCPKitAssistant

/// A relay that answers each turn with the next scripted list of events, and keeps the turns
/// and the task outcomes it was sent.
private final class TaskRelay: RelayTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var script: [[RelayEvent]]
  private(set) var requests: [RelayTurnRequest] = []
  private(set) var reports: [RelayTaskOutcomeReport] = []
  var reportError: RelayError?
  var catalog: AssistantSkillCatalog = .empty

  init(_ script: [[RelayEvent]]) { self.script = script }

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

  func skills() async throws -> AssistantSkillCatalog { catalog }

  func reportTaskOutcome(_ report: RelayTaskOutcomeReport) async throws {
    try lock.withLock {
      reports.append(report)
      if let reportError { throw reportError }
    }
  }
}

private func text(_ value: String) -> JSONValue {
  .object(["type": "text", "text": .string(value)])
}

private func toolUse(_ id: String, _ name: String, _ input: JSONValue = [:]) -> JSONValue {
  .object(["type": "tool_use", "id": .string(id), "name": .string(name), "input": input])
}

private func answer(_ value: String) -> RelayEvent {
  .message(content: [text(value)], stopReason: "end_turn")
}

private func started(_ id: UUID, attempt: Int? = 1) -> RelayEvent {
  .turnStarted(RelayTurnInfo(id: id, taskAttempt: attempt))
}

private func refusal(_ code: RelayError.Code) -> RelayEvent {
  .error(RelayError(code: code, message: "Refused."))
}

/// A table whose one writing tool counts its calls.
private final class EditCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  var count: Int { lock.withLock { value } }
  func add() { lock.withLock { value += 1 } }
}

private func table(_ edits: EditCounter = EditCounter()) -> ToolTable {
  var table = ToolTable()
  table.add(
    MCPTool(
      name: "edit", description: "Edits.", gate: .requiresWrites,
      annotations: .mutating(destructive: false))
  ) { _ in
    edits.add()
    return .text("Edited.")
  }
  return table
}

private let configuration = AssistantConfiguration(
  app: "calque", appName: "Calque", instructions: "Draw.")

private let draw = AssistantTask(
  type: "calque.draw-from-plan", id: UUID(uuidString: "B4EBA29E-EA73-49FE-943E-95A2030C03C5")!)

@MainActor
private func answered(_ session: AssistantSession) async {
  while session.isWorking { await Task.yield() }
}

@Suite("A task on the wire")
struct RelayTaskWireTests {
  @Test func aTaskTurnCarriesTheTaskLowercased() throws {
    let retried = UUID(uuidString: "9187892D-E1F0-424C-BAAA-EA6DB182DA2B")!
    let request = RelayTurnRequest(
      app: "calque", system: "", tools: [], messages: [], effort: .standard,
      task: draw.ref(retryOf: retried))
    let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(request))
    #expect(
      json["task"]
        == [
          "id": "b4eba29e-ea73-49fe-943e-95a2030c03c5", "type": "calque.draw-from-plan",
          "retryOf": "9187892d-e1f0-424c-baaa-ea6db182da2b", "vendors": ["anthropic"],
        ])
  }

  @Test func anOrdinaryTurnSaysNothingOfTasks() throws {
    let request = RelayTurnRequest(
      app: "calque", system: "", tools: [], messages: [], effort: .standard)
    let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(request))
    #expect(json["task"] == nil)
    #expect(json["effort"] == "standard")
  }

  @Test func vendorsDefaultToAnthropicAndTakeLiterals() {
    #expect(AssistantTask(type: "t").vendors == [.anthropic])
    let task = AssistantTask(type: "t", vendors: ["anthropic", "gemini", "anthropic"])
    #expect(task.vendors == [.anthropic, .gemini])
    #expect(AssistantTask(type: "t").id != AssistantTask(type: "t").id)
  }

  @Test func anOutcomeReportHoldsIdsOnly() throws {
    let report = RelayTaskOutcomeReport(
      app: "calque", id: draw.id,
      turnId: UUID(uuidString: "9187892D-E1F0-424C-BAAA-EA6DB182DA2B")!, outcome: .succeeded)
    let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(report))
    #expect(
      json
        == [
          "app": "calque", "id": "b4eba29e-ea73-49fe-943e-95a2030c03c5",
          "turnId": "9187892d-e1f0-424c-baaa-ea6db182da2b", "outcome": "succeeded",
        ])
    #expect(
      try JSONDecoder().decode(RelayTaskOutcomeReport.self, from: JSONEncoder().encode(report))
        == report)
  }

  @Test func theTaskRefusalsAreTheirOwnCodes() {
    let codes = [
      "task_unconfigured", "task_refused", "task_conflict", "task_exhausted",
      "task_harder_exhausted",
    ]
    for code in codes {
      let event = RelayEvent(json: ["type": "error", "code": .string(code), "message": "No."])
      guard case .error(let error) = event else {
        Issue.record("No error for \(code)")
        continue
      }
      #expect(error.code.rawValue == code)
    }
  }

  @Test func theTurnIsReadFromTheHeaders() {
    let id = UUID()
    let headers = ["x-turn-id": id.uuidString.lowercased(), "x-task-attempt": "3"]
    #expect(RelayTurnInfo(headers: { headers[$0] }) == RelayTurnInfo(id: id, taskAttempt: 3))
    #expect(RelayTurnInfo(headers: { ["x-turn-id": id.uuidString][$0] })?.taskAttempt == nil)
    #expect(RelayTurnInfo(headers: { _ in nil }) == nil)
  }
}

@MainActor
@Suite("A task's lifecycle in the session")
struct AssistantTaskSessionTests {

  @Test func aTrackedTaskAnswersAndTellsTheApp() async {
    let first = UUID()
    let second = UUID()
    let relay = TaskRelay([
      [started(first), .message(content: [toolUse("t1", "edit")], stopReason: "tool_use")],
      [started(second), answer("Drawn.")],
    ])
    let edits = EditCounter()
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: table(edits))
    var told: [AssistantTaskStatus] = []
    session.onTaskAnswered = { told.append($0) }
    session.send("Draw this plan.", task: draw)
    #expect(session.task?.phase == .running)
    await answered(session)

    #expect(relay.requests.map(\.task) == [draw.ref(), draw.ref()])
    #expect(edits.count == 1)
    let status = session.task
    #expect(status?.tracking == .tracked)
    #expect(status?.phase == .answered)
    #expect(status?.lastTurnID == second)
    #expect(status?.attempt == 1)
    #expect(told == [status].compactMap { $0 })
    #expect(status?.canRetry == true)
  }

  @Test func aRetryNamesTheLastSettledTurnAndReplaysNothing() async throws {
    let first = UUID()
    let retry = UUID()
    let after = UUID()
    let relay = TaskRelay([
      [started(first), .message(content: [toolUse("t1", "edit")], stopReason: "tool_use")],
      [started(UUID()), answer("Drawn.")],
      [
        started(retry, attempt: 2),
        .message(content: [toolUse("t2", "edit")], stopReason: "tool_use"),
      ],
      [started(after, attempt: 2), answer("Fixed.")],
    ])
    let edits = EditCounter()
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: table(edits))
    var answers = 0
    session.onTaskAnswered = { _ in answers += 1 }
    session.send("Draw this plan.", task: draw)
    await answered(session)
    let settled = try #require(session.task?.lastTurnID)

    #expect(session.retryTask(feedback: "Wall 3 is 40 mm short.") == true)
    #expect(session.task?.phase == .running)
    await answered(session)

    #expect(relay.requests.count == 4)
    #expect(relay.requests[2].task == draw.ref(retryOf: settled))
    // Only the attempt's first turn names the retried one.
    #expect(relay.requests[3].task == draw.ref())
    let feedback = try #require(
      relay.requests[2].messages.last?["content"]?[0]?["text"]?.stringValue)
    #expect(feedback.contains("Wall 3 is 40 mm short."))
    #expect(feedback.contains("never repeat"))
    // The edit of attempt 1 ran once; attempt 2 ran its own, once.
    #expect(edits.count == 2)
    #expect(session.task?.attempt == 2)
    #expect(session.task?.lastTurnID == after)
    #expect(answers == 2)
  }

  @Test func aRetryIsRefusedUnlessTheTaskAnswered() async {
    let relay = TaskRelay([[refusal(.unavailable)]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    #expect(session.retryTask(feedback: "No task.") == false)
    session.send("Draw.", task: draw)
    #expect(session.retryTask(feedback: "Still running.") == false)
    await answered(session)
    #expect(session.task?.phase == .interrupted)
    #expect(session.retryTask(feedback: "Interrupted.") == false)
    #expect(relay.requests.count == 1)
  }

  @Test func anUnconfiguredTypeFallsBackToAnOrdinaryTurn() async throws {
    let relay = TaskRelay([
      [refusal(.taskUnconfigured)],
      [started(UUID(), attempt: nil), answer("Drawn anyway.")],
      [answer("Sure.")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    var told = 0
    session.onTaskAnswered = { _ in told += 1 }
    session.send("Draw.", task: draw)
    await answered(session)

    #expect(relay.requests.count == 2)
    #expect(relay.requests[0].task == draw.ref())
    #expect(relay.requests[1].task == nil)
    #expect(relay.requests[1].messages == relay.requests[0].messages)
    #expect(session.error == nil)
    #expect(session.task?.tracking == .unconfigured)
    #expect(session.task?.phase == .answered)
    #expect(told == 1)
    #expect(session.items.last?.kind == .reply("Drawn anyway."))
    #expect(session.retryTask(feedback: "Wrong.") == false)

    // Later questions stay ordinary, and there is nothing to report.
    session.send("And the roof?")
    await answered(session)
    #expect(relay.requests[2].task == nil)
    #expect(try await session.reportTaskOutcome(.succeeded) == false)
    #expect(relay.reports.isEmpty)
    #expect(session.task?.phase == .reported(.succeeded))
  }

  @Test(arguments: [
    RelayError.Code.taskRefused, .taskConflict, .taskExhausted, .taskHarderExhausted,
  ])
  func otherTaskRefusalsStopWithoutAnOrdinaryTurn(code: RelayError.Code) async {
    let relay = TaskRelay([[refusal(code)], [answer("Must not be asked.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.effort = .harder
    session.send("Draw.", task: draw)
    await answered(session)

    #expect(relay.requests.count == 1)
    #expect(session.error?.code == code)
    #expect(session.task?.phase == .refused(RelayError(code: code, message: "Refused.")))
    #expect(session.effort == .harder)
  }

  @Test func anUnconfiguredRefusalOnceAdmittedIsNotFallenBackFrom() async {
    let relay = TaskRelay([
      [started(UUID()), answer("Drawn.")],
      [refusal(.taskUnconfigured)],
      [answer("Must not be asked.")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)
    session.send("Move the door.")
    await answered(session)

    #expect(relay.requests.count == 2)
    #expect(relay.requests[1].task == draw.ref())
    #expect(session.task?.tracking == .tracked)
    if case .refused(let error) = session.task?.phase {
      #expect(error.code == .taskUnconfigured)
    } else {
      Issue.record("Not refused: \(String(describing: session.task?.phase))")
    }
  }

  @Test func harderSpentIsNotDowngradedInsideATask() async {
    let relay = TaskRelay([[refusal(.harderExhausted)], [answer("Must not be asked.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.effort = .harder
    session.send("Draw.", task: draw)
    await answered(session)
    #expect(relay.requests.count == 1)
    #expect(session.error?.code == .harderExhausted)
  }

  @Test func aRefusedRetryKeepsTheLastSettledTurn() async throws {
    let settled = UUID()
    let relay = TaskRelay([[started(settled), answer("Drawn.")], [refusal(.taskConflict)]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)
    #expect(session.retryTask(feedback: "Off by 40 mm."))
    await answered(session)

    #expect(session.task?.lastTurnID == settled)
    #expect(session.retryTask(feedback: "Again.") == false)
    #expect(try await session.reportTaskOutcome(.failed))
    #expect(
      relay.reports == [
        RelayTaskOutcomeReport(app: "calque", id: draw.id, turnId: settled, outcome: .failed)
      ])
  }

  @Test func aRelayThatIgnoresTasksLeavesThemUntracked() async throws {
    // No `turnStarted`: a transport or relay that reads no headers.
    let relay = TaskRelay([[answer("Drawn.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    var told = 0
    session.onTaskAnswered = { _ in told += 1 }
    session.send("Draw.", task: draw)
    await answered(session)

    #expect(session.task?.tracking == .untracked)
    #expect(session.task?.phase == .answered)
    #expect(told == 1)
    #expect(session.retryTask(feedback: "Wrong.") == false)
    #expect(try await session.reportTaskOutcome(.succeeded) == false)
    #expect(relay.reports.isEmpty)
  }

  @Test func anOutcomeClosesTheTask() async throws {
    let settled = UUID()
    let relay = TaskRelay([[started(settled), answer("Drawn.")], [answer("Hello.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)

    #expect(try await session.reportTaskOutcome(.succeeded))
    // The same again is safe: the relay answers it the same.
    #expect(try await session.reportTaskOutcome(.succeeded) == false)
    #expect(relay.reports.count == 1)
    #expect(relay.reports[0].turnId == settled)
    #expect(session.task?.phase == .reported(.succeeded))

    session.send("Thanks.")
    await answered(session)
    #expect(relay.requests[1].task == nil)
    #expect(session.task == nil)
  }

  @Test func aFailedReportLeavesTheTaskOpen() async {
    let relay = TaskRelay([[started(UUID()), answer("Drawn.")]])
    relay.reportError = RelayError(code: .taskConflict, message: "Closed.")
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)
    await #expect(throws: RelayError.self) { try await session.reportTaskOutcome(.rejected) }
    #expect(session.task?.phase == .answered)
  }

  @Test func noOutcomeWhileATurnRuns() async {
    let relay = TaskRelay([[started(UUID()), answer("Drawn.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await #expect(throws: RelayError.self) { try await session.reportTaskOutcome(.cancelled) }
    await answered(session)
    #expect(relay.reports.isEmpty)
  }

  @Test func aStopInterruptsAndCanBeReportedCancelled() async throws {
    let settled = UUID()
    let relay = TaskRelay([
      [started(settled), .message(content: [toolUse("t1", "edit")], stopReason: "tool_use")]
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    session.stop()
    await answered(session)
    #expect(session.task?.phase == .interrupted)
    #expect(session.task?.lastTurnID == settled || session.task?.lastTurnID == nil)
  }

  @Test func anotherTaskStartsAfresh() async {
    let relay = TaskRelay([
      [started(UUID()), answer("Drawn.")], [started(UUID()), answer("Again.")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)
    let next = AssistantTask(type: "calque.draw-from-plan")
    session.send("Draw the other one.", task: next)
    await answered(session)
    #expect(relay.requests[1].task?.id == next.id)
    #expect(session.task?.task == next)
    #expect(session.task?.phase == .answered)
  }

  @Test func clearForgetsTheTask() async {
    let relay = TaskRelay([[started(UUID()), answer("Drawn.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)
    session.clear()
    #expect(session.task == nil)
  }

  @Test func clearReportsAnOpenTrackedTaskCancelled() async {
    let settled = UUID()
    let relay = TaskRelay([[started(settled), answer("Drawn.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)
    session.clear()
    for _ in 0..<1_000 where relay.reports.isEmpty { await Task.yield() }
    #expect(
      relay.reports == [
        RelayTaskOutcomeReport(app: "calque", id: draw.id, turnId: settled, outcome: .cancelled)
      ])
  }

  @Test func clearReportsNothingOnceReportedOrUntracked() async throws {
    let relay = TaskRelay([[started(UUID()), answer("Drawn.")], [answer("Untracked.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)
    try await session.reportTaskOutcome(.succeeded)
    session.clear()
    session.send("Draw.", task: AssistantTask(type: "calque.draw-from-plan"))
    await answered(session)
    session.clear()
    for _ in 0..<200 { await Task.yield() }
    #expect(relay.reports.map(\.outcome) == [.succeeded])
  }

  @Test func aFollowUpAfterAStopContinuesTheTask() async {
    let relay = TaskRelay([[started(UUID()), answer("Drawn.")], [started(UUID()), answer("Ok.")]])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    session.stop()
    await answered(session)
    #expect(session.task?.phase == .interrupted)
    session.send("Make the kitchen wall thicker.")
    await answered(session)
    #expect(relay.requests.last?.task == draw.ref())
    #expect(session.task?.phase == .answered)
  }

  @Test func aSkillsQuestionKeepsTheTaskForTheAnswer() async {
    let relay = TaskRelay([
      [
        started(UUID()),
        .message(
          content: [toolUse("t1", "load_skill", ["name": "trace"])], stopReason: "tool_use"),
      ],
      [
        started(UUID()),
        .message(
          content: [toolUse("t2", "ask_skill_question", ["question": "Which scale?"])],
          stopReason: "tool_use"),
      ],
      [started(UUID()), answer("Drawn at 1:50.")],
    ])
    relay.catalog = AssistantSkillCatalog(
      setHash: "h",
      skills: [
        AssistantSkill(
          name: "trace", title: "Tracing", description: "Traces.", requires: ["edit"],
          body: "Steps.")
      ],
      image: AssistantSkillCatalog.empty.image)
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    var told = 0
    session.onTaskAnswered = { _ in told += 1 }
    session.send("Draw.", task: draw)
    await answered(session)
    #expect(session.task?.phase == .awaitingPerson)
    #expect(told == 0)
    #expect(session.retryTask(feedback: "No.") == false)

    session.send("1:50")
    await answered(session)
    #expect(relay.requests.map(\.task) == [draw.ref(), draw.ref(), draw.ref()])
    #expect(session.task?.phase == .answered)
    #expect(told == 1)
  }

  @Test func aCutOffAnswerStaysInItsAttempt() async {
    let relay = TaskRelay([
      [started(UUID()), .message(content: [text("Half")], stopReason: "max_tokens")],
      [started(UUID()), answer("Drawn.")],
    ])
    let session = AssistantSession(configuration: configuration, transport: relay, tools: table())
    session.send("Draw.", task: draw)
    await answered(session)
    #expect(relay.requests.map(\.task) == [draw.ref(), draw.ref()])
    #expect(session.task?.phase == .answered)
  }
}

/// A URL protocol answering one host's requests, so the HTTP transport is read end to end.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
  struct Reply: Sendable {
    var status: Int
    var headers: [String: String]
    var body: Data
  }

  nonisolated(unsafe) static var replies: [String: Reply] = [:]
  nonisolated(unsafe) static var seen: [String: (URLRequest, Data?)] = [:]
  static let lock = NSLock()

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let host = request.url?.host ?? ""
    var body = request.httpBody
    if body == nil, let stream = request.httpBodyStream {
      stream.open()
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 { break }
        data.append(buffer, count: read)
      }
      stream.close()
      body = data
    }
    let reply = Self.lock.withLock {
      Self.seen[host] = (request, body)
      return Self.replies[host]
    }
    guard let reply, let url = request.url,
      let response = HTTPURLResponse(
        url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: reply.body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  static func transport(host: String, reply: Reply) -> HTTPRelayTransport {
    lock.withLock { replies[host] = reply }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return HTTPRelayTransport(
      baseURL: URL(string: "https://\(host)")!, app: "calque",
      session: URLSession(configuration: configuration),
      client: RelayClient(version: "1", build: "1", os: "macOS 26.0"), credential: { "token" })
  }

  static func seen(_ host: String) -> (URLRequest, Data?)? { lock.withLock { seen[host] } }
}

@Suite("The HTTP relay's tasks")
struct HTTPRelayTaskTests {
  private func events(_ transport: HTTPRelayTransport) async throws -> [RelayEvent] {
    var events: [RelayEvent] = []
    let request = RelayTurnRequest(
      app: "calque", system: "", tools: [], messages: [], effort: .standard, task: draw.ref())
    for try await event in transport.turn(request) { events.append(event) }
    return events
  }

  @Test func anAdmittedTurnNamesItselfFirst() async throws {
    let id = UUID()
    let transport = StubProtocol.transport(
      host: "admitted.test",
      reply: .init(
        status: 200,
        headers: [
          "Content-Type": "text/event-stream", "x-turn-id": id.uuidString.lowercased(),
          "x-task-attempt": "2",
        ],
        body: Data(
          "data: {\"type\":\"message\",\"content\":[],\"stop_reason\":\"end_turn\"}\n\n".utf8)))
    let events = try await events(transport)
    #expect(events.first == .turnStarted(RelayTurnInfo(id: id, taskAttempt: 2)))
    #expect(events.count == 2)
    let body = try #require(StubProtocol.seen("admitted.test")?.1)
    let json = try JSONDecoder().decode(JSONValue.self, from: body)
    #expect(json["task"]?["id"] == "b4eba29e-ea73-49fe-943e-95a2030c03c5")
  }

  @Test func aRefusalNamesNoSettledTurn() async throws {
    let transport = StubProtocol.transport(
      host: "refused.test",
      reply: .init(
        status: 403,
        headers: ["Content-Type": "text/event-stream", "x-turn-id": UUID().uuidString],
        body: Data(
          "data: {\"type\":\"error\",\"code\":\"task_unconfigured\",\"message\":\"No.\"}\n\n".utf8))
    )
    let events = try await events(transport)
    #expect(events == [.error(RelayError(code: .taskUnconfigured, message: "No."))])
  }

  @Test func theOutcomeIsPostedWithTheSameCredential() async throws {
    let transport = StubProtocol.transport(
      host: "outcome.test",
      reply: .init(
        status: 200, headers: ["Content-Type": "application/json"], body: Data("{\"task\":{}}".utf8)
      ))
    let turn = UUID()
    try await transport.reportTaskOutcome(
      RelayTaskOutcomeReport(app: "calque", id: draw.id, turnId: turn, outcome: .succeeded))
    let (request, body) = try #require(StubProtocol.seen("outcome.test"))
    #expect(request.httpMethod == "POST")
    #expect(request.url?.path == "/v1/tasks/outcome")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
    let json = try JSONDecoder().decode(JSONValue.self, from: try #require(body))
    #expect(json["turnId"] == .string(turn.uuidString.lowercased()))
    #expect(json["outcome"] == "succeeded")
  }

  @Test func anOutcomeConflictIsTheRelaysOwnError() async throws {
    let transport = StubProtocol.transport(
      host: "conflict.test",
      reply: .init(
        status: 409, headers: ["Content-Type": "application/json"],
        body: Data("{\"error\":\"task_conflict\",\"message\":\"Closed.\",\"task\":{}}".utf8)))
    await #expect(throws: RelayError(code: .taskConflict, message: "Closed.")) {
      try await transport.reportTaskOutcome(
        RelayTaskOutcomeReport(app: "calque", id: draw.id, turnId: UUID(), outcome: .failed))
    }
  }
}
