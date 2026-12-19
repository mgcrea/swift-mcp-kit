import CoreGraphics
import Foundation
import ImageIO
import MCPKit
import Testing
import UniformTypeIdentifiers

@testable import MCPKitAssistant

private func text(_ value: String) -> JSONValue {
  .object(["type": "text", "text": .string(value)])
}

private func toolUse(_ id: String, _ name: String, _ input: JSONValue) -> JSONValue {
  .object(["type": "tool_use", "id": .string(id), "name": .string(name), "input": input])
}

private func end(_ reply: String) -> [RelayEvent] {
  [.message(content: [text(reply)], stopReason: "end_turn")]
}

private func calls(_ id: String, _ name: String, _ input: JSONValue = [:]) -> [RelayEvent] {
  [.message(content: [toolUse(id, name, input)], stopReason: "tool_use")]
}

@MainActor
private func answered(_ session: AssistantSession) async {
  while session.isWorking { await Task.yield() }
}

/// A PNG of `width`×`height`, with `padding` bytes after its end to make it heavy.
private func png(width: Int, height: Int, padding: Int = 0) -> Data {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let image = context.makeImage()!
  let data = NSMutableData()
  let destination = CGImageDestinationCreateWithData(
    data, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(destination, image, nil)
  CGImageDestinationFinalize(destination)
  return data as Data + Data(count: padding)
}

private func skill(
  _ name: String, requires: [String] = [], effort: RelayEffort? = nil, maxTurns: Int? = nil,
  references: [String: String] = [:]
) -> AssistantSkill {
  AssistantSkill(
    name: name, title: "Title of \(name)", description: "When \(name).", requires: requires,
    effort: effort, maxTurns: maxTurns, body: "Steps of \(name).", references: references)
}

private func catalog(_ skills: [AssistantSkill]) -> AssistantSkillCatalog {
  AssistantSkillCatalog(
    setHash: "h", skills: skills, image: AssistantImageLimits(maxEdgePx: 2576, maxBytes: 5_000_000))
}

private func table(picture: Data = png(width: 4, height: 4)) -> ToolTable {
  var table = ToolTable()
  table.add(
    MCPTool(name: "look", description: "Looks.", annotations: .readOnly)
  ) { _ in .text("Seen.") }
  table.add(
    MCPTool(
      name: "edit", description: "Edits.", gate: .requiresWrites,
      annotations: .mutating(destructive: false))
  ) { _ in .text("Edited.") }
  table.add(
    MCPTool(name: "render", description: "Draws.", annotations: .readOnly)
  ) { _ in .image("A drawing.", data: picture, mimeType: "image/png") }
  return table
}

private let base = AssistantConfiguration(
  app: "test", appName: "Test", instructions: "Test instructions.",
  capabilities: ["edit.add_wall"])

private var uploading: AssistantConfiguration {
  var configuration = base
  configuration.imageTransport = .upload
  return configuration
}

/// The first tool result's blocks in a request's last message.
private func resultBlocks(_ request: RelayTurnRequest) -> [JSONValue] {
  request.messages.last?["content"]?[0]?["content"]?.arrayValue ?? []
}

private func isError(_ request: RelayTurnRequest) -> Bool {
  request.messages.last?["content"]?[0]?["is_error"] == true
}

@MainActor
@Suite("The assistant's skills")
struct AssistantSkillsTests {

  @Test func withoutSkillsThePromptIsTodays() {
    let today = """
      You are the assistant built into Test. The person asking uses Test and is \
      usually not technical. Help with what is open in the app, using the tools: look before \
      you answer, and never guess a name, a date or a number a tool can give you. When a tool \
      changes something, the change is made at once in the window, and the person can take it \
      back with Edit › Undo: say plainly what you changed. Ask before a change the person did \
      not clearly ask for. Answer in the person's language, briefly, without jargon, and \
      without naming the tools.

      Test instructions.
      """
    #expect(base.systemPrompt == today)
    #expect(base.systemPrompt(skills: []) == today)
  }

  @Test func anEmptyCatalogAddsNoToolAndNoPromptText() async {
    let relay = ScriptedRelay([end("Hi.")])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Hi")
    await answered(session)

    #expect(relay.requests[0].system == base.systemPrompt)
    #expect(relay.requests[0].tools.map(\.name) == ["look", "edit", "render"])
  }

  @Test func thePromptListsOnlyTheSkillsWhoseRequirementsAreMet() async {
    let relay = ScriptedRelay([end("Hi.")])
    relay.catalog = catalog([
      skill("reads", requires: ["look"]),
      skill("draws", requires: ["edit.add_wall"]),
      skill("needs-an-operation", requires: ["edit.add_roof"]),
      skill("needs-a-tool", requires: ["paint"]),
    ])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Hi")
    await answered(session)

    let request = relay.requests[0]
    #expect(request.tools.map(\.name).last == "load_skill")
    #expect(request.system.hasPrefix(base.systemPrompt + "\n\nSkills: before doing"))
    #expect(request.system.hasSuffix("\n- reads: When reads.\n- draws: When draws."))
  }

  @Test func switchingWritesOffDropsTheSkillsThatDrawAndRefusesThem() async {
    let relay = ScriptedRelay([
      end("Hi."),
      calls("t1", "load_skill", ["name": "draws"]),
      end("Cannot."),
    ])
    relay.catalog = catalog([
      skill("reads", requires: ["look"]), skill("draws", requires: ["edit"]),
    ])
    var writes = true
    let session = AssistantSession(
      configuration: base, transport: relay, tools: table(), allowWrites: { writes })
    session.send("Hi")
    await answered(session)
    writes = false
    session.send("Draw")
    await answered(session)

    #expect(relay.requests[0].system.contains("- draws:"))
    #expect(!relay.requests[1].system.contains("- draws:"))
    #expect(relay.requests[1].system.contains("- reads:"))
    #expect(isError(relay.requests[2]))
    #expect(
      resultBlocks(relay.requests[2])[0]["text"]?.stringValue?.contains("writes may be off") == true
    )
    #expect(relay.catalogFetches == 1)
  }

  @Test func loadSkillAnswersTheStepsAReferenceAndRefusesAnUnknownName() async {
    let relay = ScriptedRelay([
      calls("t1", "load_skill", ["name": "reads"]),
      calls("t2", "load_skill", ["name": "reads", "reference": "scales"]),
      calls("t3", "load_skill", ["name": "writes"]),
      end("Done."),
    ])
    relay.catalog = catalog([
      skill("reads", references: ["references/scales.md": "1:50 is 20 mm per metre."])
    ])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Read")
    await answered(session)

    #expect(resultBlocks(relay.requests[1]) == [text("Steps of reads.")])
    #expect(resultBlocks(relay.requests[2]) == [text("1:50 is 20 mm per metre.")])
    #expect(isError(relay.requests[3]))
    #expect(
      resultBlocks(relay.requests[3])[0]["text"]?.stringValue
        == "No skill named 'writes'. The skills offered: reads.")
    guard case .tool(let call) = session.items[1].kind else {
      Issue.record("No tool row")
      return
    }
    #expect(call.title == "Title of reads")
  }

  @Test func aLoadedSkillSetsTheEffortAndTheTurnsForTheRestOfTheQuestion() async {
    let loop = calls("t", "look")
    let relay = ScriptedRelay(
      [calls("t0", "load_skill", ["name": "hard"])] + Array(repeating: loop, count: 8)
        + [end("Next.")])
    relay.catalog = catalog([skill("hard", effort: .harder, maxTurns: 5)])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Go")
    await answered(session)

    #expect(relay.requests.count == 6)
    #expect(relay.requests.map(\.effort) == [.standard] + Array(repeating: .harder, count: 5))
    #expect(
      session.items.last?.kind
        == .notice(
          "Stopped after 6 steps without finishing. Ask to go on, or ask something narrower."))
    // The next question starts at the app's effort again.
    session.send("Again")
    await answered(session)
    #expect(relay.requests.last?.effort == .standard)
    #expect(session.effort == .standard)
  }

  @Test func aSkillsTurnsCountFromWhereItIsLoaded() async {
    let relay = ScriptedRelay(
      [calls("a", "look"), calls("b", "look"), calls("c", "load_skill", ["name": "short"])]
        + Array(repeating: calls("t", "look"), count: 6) + [end("Done.")])
    relay.catalog = catalog([skill("short", maxTurns: 2)])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Go")
    await answered(session)

    #expect(relay.requests.count == 5)
    #expect(
      session.items.last?.kind
        == .notice(
          "Stopped after 5 steps without finishing. Ask to go on, or ask something narrower."))
  }

  @Test func aFailedFetchIsTriedAgainAtTheNextQuestion() async {
    let relay = ScriptedRelay([end("One."), end("Two.")])
    relay.catalog = nil
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Hi")
    await answered(session)
    relay.catalog = catalog([skill("reads", requires: ["look"])])
    session.send("Again")
    await answered(session)

    #expect(relay.catalogFetches == 2)
    #expect(!relay.requests[0].system.contains("Skills:"))
    #expect(relay.requests[1].system.contains("- reads:"))
  }

  @Test func clearingFetchesTheSkillsAgain() async {
    let relay = ScriptedRelay([end("One."), end("Two.")])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Hi")
    await answered(session)
    session.clear()
    session.send("Hi")
    await answered(session)
    #expect(relay.catalogFetches == 2)
  }

  @Test func aFailedFetchStillAnswersTheQuestion() async {
    let relay = ScriptedRelay([end("Hi.")])
    relay.catalog = nil
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Hi")
    await answered(session)
    #expect(session.error == nil)
    #expect(session.items.last?.kind == .reply("Hi."))
    #expect(relay.requests[0].system == base.systemPrompt)
  }
}

@MainActor
@Suite("The assistant's pictures")
struct AssistantPictureTests {
  let picture = png(width: 4, height: 4)
  let address = URL(string: "https://relay.test/i/abc.png")!

  private func drawn(
    _ configuration: AssistantConfiguration, _ relay: ScriptedRelay, tools: ToolTable? = nil
  ) async -> AssistantSession {
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: tools ?? table(picture: picture))
    session.send("Draw")
    await answered(session)
    return session
  }

  @Test func inlinePicturesAreTodaysBase64() async {
    let relay = ScriptedRelay([calls("t", "render"), end("Done.")])
    _ = await drawn(base, relay)
    #expect(
      resultBlocks(relay.requests[1])[1]
        == .object([
          "type": "image",
          "source": .object([
            "type": "base64", "media_type": "image/png",
            "data": .string(picture.base64EncodedString()),
          ]),
        ]))
    #expect(relay.uploads.isEmpty)
  }

  @Test func anUploadedPictureIsSentByAddress() async {
    let relay = ScriptedRelay([calls("t", "render"), end("Done.")])
    let address = address
    relay.uploaded = { _ in address }
    _ = await drawn(uploading, relay)
    #expect(
      resultBlocks(relay.requests[1])[1]
        == .object([
          "type": "image",
          "source": .object(["type": "url", "url": .string(address.absoluteString)]),
        ]))
    #expect(relay.uploads == [picture])
  }

  @Test func aFailedUploadGoesInlineWhileItFits() async {
    let relay = ScriptedRelay([calls("t", "render"), end("Done.")])
    _ = await drawn(uploading, relay)
    #expect(resultBlocks(relay.requests[1])[1]["source"]?["type"] == "base64")
    #expect(!isError(relay.requests[1]))
  }

  @Test func aFailedUploadTooHeavyToGoInlineSaysSoWithoutFailingTheCall() async throws {
    let heavy = png(width: 4, height: 4, padding: 1_500_000)
    let relay = ScriptedRelay([calls("t", "render"), end("Done.")])
    _ = await drawn(uploading, relay, tools: table(picture: heavy))
    #expect(!isError(relay.requests[1]))
    #expect(resultBlocks(relay.requests[1])[1] == AssistantSession.unsentPicture)
    #expect(try JSONEncoder().encode(relay.requests[1]).count < AssistantSession.inlineBudget)
  }

  @Test func theInlineBudgetCountsTheReplysLaterResults() async throws {
    // The picture alone fits inline; with the long text another call answers after it, the
    // request would not.
    let heavy = png(width: 4, height: 4, padding: 1_000_000)
    var tools = table(picture: heavy)
    tools.add(MCPTool(name: "long", description: "Long.", annotations: .readOnly)) { _ in
      .text(String(repeating: "a", count: 600_000))
    }
    var configuration = uploading
    configuration.maxToolResultCharacters = 1_000_000
    let relay = ScriptedRelay([
      [
        .message(
          content: [toolUse("t1", "render", [:]), toolUse("t2", "long", [:])],
          stopReason: "tool_use")
      ],
      end("Done."),
    ])
    _ = await drawn(configuration, relay, tools: tools)
    #expect(resultBlocks(relay.requests[1])[1] == AssistantSession.unsentPicture)
    #expect(try JSONEncoder().encode(relay.requests[1]).count < AssistantSession.inlineBudget)
  }

  @Test func aPictureOverTheModelsEdgeIsRefusedAndNotUploaded() async {
    let relay = ScriptedRelay([calls("t", "render"), end("Done.")])
    relay.catalog = AssistantSkillCatalog(
      setHash: "", skills: [], image: AssistantImageLimits(maxEdgePx: 1568, maxBytes: 5_000_000))
    let address = address
    relay.uploaded = { _ in address }
    _ = await drawn(uploading, relay, tools: table(picture: png(width: 1600, height: 10)))
    #expect(relay.uploads.isEmpty)
    #expect(!isError(relay.requests[1]))
    #expect(
      resultBlocks(relay.requests[1])[1]["text"]?.stringValue
        == "The picture is 1600×10 px, over the 1568 px the model reads: ask for a smaller width or a region."
    )
  }

  /// A conversation whose picture was stored at `start`, asked again at `later` hours.
  private func askAgain(
    after hours: Double, uploaded: @escaping @Sendable (Int) throws -> URL
  ) async -> ScriptedRelay {
    let relay = ScriptedRelay([calls("t", "render"), end("Done."), end("Again.")])
    relay.uploaded = uploaded
    let start = Date(timeIntervalSince1970: 1_000_000)
    let session = AssistantSession(
      configuration: uploading, transport: relay, tools: table(picture: picture))
    session.now = { start }
    session.send("Draw")
    await answered(session)
    session.now = { start.addingTimeInterval(hours * 3600) }
    session.send("And?")
    await answered(session)
    return relay
  }

  @Test func aPictureHalfADayOldIsStoredAgainAndTheTranscriptKept() async {
    let address = address
    let relay = await askAgain(after: 13) { _ in address }
    #expect(relay.uploads.count == 2)
    #expect(Array(relay.requests[2].messages.prefix(3)) == relay.requests[1].messages)
  }

  @Test func aNewAddressRewritesThePicture() async {
    let address = address
    let moved = URL(string: "https://relay.test/i/def.png")!
    let relay = await askAgain(after: 13) { $0 == 0 ? address : moved }
    #expect(
      resultBlocks1(relay.requests[2])[1]["source"]?["url"]?.stringValue == moved.absoluteString)
  }

  @Test func aFailedStoreKeepsTheAddressUntilTheDayIsNearlyOut() async {
    let address = address
    let failing: @Sendable (Int) throws -> URL = {
      if $0 == 0 { return address }
      throw URLError(.notConnectedToInternet)
    }
    let kept = await askAgain(after: 20, uploaded: failing)
    #expect(
      resultBlocks1(kept.requests[2])[1]["source"]?["url"]?.stringValue == address.absoluteString)
    let expired = await askAgain(after: 23, uploaded: failing)
    #expect(resultBlocks1(expired.requests[2])[1] == AssistantSession.expiredPicture)
  }
}

/// The tool result's blocks in a request's third message (the first question's answer).
private func resultBlocks1(_ request: RelayTurnRequest) -> [JSONValue] {
  request.messages[2]["content"]?[0]?["content"]?.arrayValue ?? []
}

@Suite("The relay's answers to skills and pictures")
struct RelayAnswerTests {
  private func response(_ status: Int) -> HTTPURLResponse? {
    HTTPURLResponse(
      url: URL(string: "https://relay.test")!, statusCode: status, httpVersion: nil,
      headerFields: nil)
  }

  @Test func aRefusalIsReadFromItsEvent() throws {
    let body = Data(
      (#"data: {"type":"error","code":"no_subscription","message":"Subscribe."}"# + "\n\n").utf8)
    #expect(throws: RelayError(code: .noSubscription, message: "Subscribe.")) {
      try HTTPRelayTransport.check(response(401), body)
    }
    #expect(throws: RelayError(code: .unavailable, message: "The assistant answered 502.")) {
      try HTTPRelayTransport.check(response(502), Data("Bad gateway".utf8))
    }
    try HTTPRelayTransport.check(response(200), Data())
  }

  @Test func theCatalogDecodesFromTheRelaysJSON() throws {
    let json = """
      {"set_hash":"h","image":{"max_edge_px":2576,"max_bytes":5000000},"skills":[
        {"name":"trace-plan","title":"Trace","description":"When tracing.","requires":["calque_edit"],
         "effort":"harder","max_turns":60,"body":"Steps.","references":{"references/a.md":"A"},
         "hash":"x"}]}
      """
    let catalog = try JSONDecoder().decode(AssistantSkillCatalog.self, from: Data(json.utf8))
    #expect(catalog.image == AssistantImageLimits(maxEdgePx: 2576, maxBytes: 5_000_000))
    #expect(catalog.skills.first?.maxTurns == 60)
    #expect(catalog.skills.first?.effort == .harder)
    #expect(catalog.skills.first?.references == ["references/a.md": "A"])
  }
}

extension AssistantSkillsTests {
  @Test func aConfirmationKeepsTheSkillUntilTheFinalAnswer() async {
    let relay = ScriptedRelay([
      calls("1", "load_skill", ["name": "draw"]),
      calls("2", "ask_skill_question", ["question": "Use 4 m?"]),
      calls("3", "look"), end("Done"), end("Other"),
    ])
    relay.catalog = catalog([skill("draw", requires: ["edit"], effort: .harder, maxTurns: 8)])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Draw")
    await answered(session)
    #expect(session.items.last?.kind == .reply("Use 4 m?"))
    session.send("Yes")
    await answered(session)
    session.send("Other")
    await answered(session)
    #expect(relay.requests.map(\.effort) == [.standard, .harder, .harder, .harder, .standard])
    #expect(session.effort == .standard)
  }

  @Test func aCutOffWriteIsDiscardedWithOneRetry() async {
    let cut: [RelayEvent] = [
      .message(content: [toolUse("partial", "edit", [:])], stopReason: "max_tokens")
    ]
    let relay = ScriptedRelay([cut, cut, end("Recovered")])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Draw")
    await answered(session)
    #expect(session.error != nil)
    #expect(relay.requests.count == 2)
    #expect(!session.items.contains { if case .tool = $0.kind { true } else { false } })
    session.send("Retry")
    await answered(session)
    #expect(session.items.last?.kind == .reply("Recovered"))
    let history = String(describing: relay.requests.last?.messages)
    #expect(!history.contains("partial"))
  }
}

extension AssistantSkillsTests {
  @Test func aCutAfterAnEditDoesNotReplayIt() async {
    let relay = ScriptedRelay([
      calls("1", "edit"),
      [
        .text("partial"),
        .message(content: [text("partial"), toolUse("2", "edit", [:])], stopReason: "max_tokens"),
      ],
      end("Done"),
    ])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Draw")
    await answered(session)
    #expect(session.error == nil)
    #expect(session.items.last?.kind == .reply("Done"))
    let edits = session.items.filter {
      if case .tool(let call) = $0.kind { call.name == "edit" } else { false }
    }
    #expect(edits.count == 1)
    let blocks = relay.requests.last?.messages.last?["content"]?.arrayValue
    #expect(blocks?.first?["tool_use_id"] == "1")
    #expect(blocks?.last?["text"]?.stringValue?.contains("Client recovery") == true)
  }

  @Test func clearingTheConversationDropsThePendingConfirmation() async {
    let relay = ScriptedRelay([
      calls("1", "load_skill", ["name": "draw"]),
      calls("2", "ask_skill_question", ["question": "Continue?"]),
      end("New chat"),
    ])
    relay.catalog = catalog([skill("draw", requires: ["edit"], effort: .harder)])
    let session = AssistantSession(configuration: base, transport: relay, tools: table())
    session.send("Draw")
    await answered(session)
    session.clear()
    session.send("Hi")
    await answered(session)
    #expect(relay.requests.last?.effort == .standard)
    #expect(relay.requests.last?.messages.count == 1)
  }
}
