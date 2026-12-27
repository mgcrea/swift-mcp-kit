import Foundation
import MCPKit
import Testing

@testable import MCPKitAssistant

private func end(_ reply: String) -> [RelayEvent] {
  [
    .message(
      content: [.object(["type": "text", "text": .string(reply)])], stopReason: "end_turn")
  ]
}

private func calls(_ name: String, _ input: JSONValue, saying: String? = nil) -> [RelayEvent] {
  var content: [JSONValue] = []
  if let saying { content.append(.object(["type": "text", "text": .string(saying)])) }
  content.append(
    .object(["type": "tool_use", "id": "1", "name": .string(name), "input": input]))
  return [.message(content: content, stopReason: "tool_use")]
}

private func ask(_ input: JSONValue, saying: String? = nil) -> [RelayEvent] {
  calls("ask_skill_question", input, saying: saying)
}

@MainActor
private func answered(_ session: AssistantSession) async {
  while session.isWorking { await Task.yield() }
}

/// A session on a relay with one skill, which asks for Try Harder so that its turns show.
@MainActor
private func stage(_ script: [[RelayEvent]], skills: Bool = true) -> (
  session: AssistantSession, relay: ScriptedRelay
) {
  let relay = ScriptedRelay(script)
  if skills {
    relay.catalog = AssistantSkillCatalog(
      setHash: "h",
      skills: [
        AssistantSkill(
          name: "fill", title: "Fill", description: "Fills.", effort: .harder, body: "Steps.")
      ], image: AssistantSkillCatalog.empty.image)
  }
  let session = AssistantSession(
    configuration: AssistantConfiguration(app: "test", appName: "Test", instructions: ""),
    transport: relay, tools: ToolTable())
  return (session, relay)
}

private let father: JSONValue = [
  "question": "Who is the father?",
  "options": [["label": "Jean", "detail": "born 1820"], ["label": "Paul"]],
]

private let children: JSONValue = [
  "question": "Which children?", "multiple": true,
  "options": [
    ["label": "Marie", "selected": true], ["label": "Louis", "detail": "1852"],
    ["label": "Pierre", "selected": true],
  ],
]

/// The text of a request's message at `index`.
private func said(_ request: RelayTurnRequest?, _ index: Int) -> String? {
  request?.messages[index]["content"]?.arrayValue?.last?["text"]?.stringValue
}

@Suite("The options of a question, as a model gives them")
struct AssistantQuestionOptionsTests {
  private func labels(_ input: JSONValue) -> [String]? {
    guard case .buttons(let question) = AssistantQuestion.offer(from: input) else { return nil }
    return question.options.map(\.label)
  }

  @Test func areReadWithTheirDetailsAndTicks() {
    #expect(
      AssistantQuestion.offer(from: children)
        == .buttons(
          AssistantQuestion(
            options: [
              .init(label: "Marie", detail: nil, isSelected: true),
              .init(label: "Louis", detail: "1852", isSelected: false),
              .init(label: "Pierre", detail: nil, isSelected: true),
            ], allowsSeveral: true)))
  }

  @Test func areNotTickedWhereOneIsChosen() {
    let input: JSONValue = ["options": [["label": "A", "selected": true], ["label": "B"]]]
    guard case .buttons(let question) = AssistantQuestion.offer(from: input) else {
      Issue.record("No buttons")
      return
    }
    #expect(!question.allowsSeveral)
    #expect(question.options.allSatisfy { !$0.isSelected })
  }

  @Test func areDroppedOneByOneWhenMalformedEmptyOrRepeated() {
    #expect(
      labels([
        "multiple": "yes",
        "options": [
          "Bare", ["label": ""], ["label": " \n"], ["label": 3], ["detail": "No label"], .null,
          ["label": " A\nlong  one ", "detail": 4, "selected": "true"], ["label": "A long one"],
          ["label": "B", "detail": " "],
        ],
      ]) == ["A long one", "B"])
  }

  @Test(
    arguments: [
      [:], ["options": "A, B"], ["options": ["A", "B"]], ["options": []],
      ["multiple": true, "options": [["label": ""]]],
    ] as [JSONValue])
  func areNoneWithoutAGoodOne(_ input: JSONValue) {
    #expect(AssistantQuestion.offer(from: input) == .none)
  }

  /// Dropped, the question would ask about something the person cannot see.
  @Test func oneAloneIsABoxToTickOrIsWrittenOut() {
    let one: JSONValue = [["label": "A", "detail": "d", "selected": true]]
    #expect(
      AssistantQuestion.offer(from: ["multiple": true, "options": one])
        == .buttons(
          AssistantQuestion(
            options: [.init(label: "A", detail: "d", isSelected: true)], allowsSeveral: true)))
    #expect(AssistantQuestion.offer(from: ["options": one]) == .text("- A: d"))
    #expect(
      AssistantQuestion.offer(from: ["options": [["label": "A"], ["label": "A"]]])
        == .text("- A"))
  }

  @Test func areWrittenOutBeyondTwelve() {
    func input(_ count: Int) -> JSONValue {
      ["options": .array((1...count).map { ["label": .string("Option \($0)"), "detail": "d"] })]
    }
    #expect(labels(input(12))?.count == 12)
    let list = (1...13).map { "- Option \($0): d" }.joined(separator: "\n")
    #expect(AssistantQuestion.offer(from: input(13)) == .text(list))
  }

  @Test func areWrittenOutWhenTwoShareALabelButAreNotTheSame() {
    let input: JSONValue = [
      "options": [
        ["label": "Jean", "detail": "born 1820"], ["label": "Jean", "detail": "born 1850"],
      ]
    ]
    #expect(AssistantQuestion.offer(from: input) == .text("- Jean: born 1820\n- Jean: born 1850"))
  }

  @MainActor @Test func areDescribedInTheToolsSchema() {
    let schema = AssistantSession.askSkillTool.json["inputSchema"]
    #expect(schema?["required"] == ["question"])
    #expect(schema?["properties"]?["question"]?["type"] == "string")
    #expect(schema?["properties"]?["multiple"]?["type"] == "boolean")
    let options = schema?["properties"]?["options"]
    #expect(options?["minItems"] == 1)
    #expect(options?["maxItems"] == 12)
    #expect(options?["items"]?["required"] == ["label"])
    #expect(
      options?["items"]?["properties"]?.objectValue?.keys.sorted() == [
        "detail", "label", "selected",
      ])
  }
}

@MainActor
@Suite("A question with answers to choose from")
struct AssistantQuestionTests {
  @Test func waitsWithButtonsAndStoresWhatTheyOffer() async {
    let (session, relay) = stage([ask(father, saying: "I found two."), end("Done")])
    session.send("Fill in")
    await answered(session)
    #expect(session.openQuestion?.options.map(\.label) == ["Jean", "Paul"])
    #expect(session.error == nil)
    let asked = session.items.last
    #expect(asked?.kind == .reply("I found two.\n\nWho is the father?"))
    let count = session.items.count

    session.answer(["Jean"])
    #expect(session.openQuestion == nil)
    #expect(session.items.count == count + 1)
    #expect(session.items.last?.kind == .question("Jean"))
    await answered(session)
    // The same item, which now says in words what the buttons did.
    let read = session.items.first { $0.id == asked?.id }
    #expect(
      read?.kind == .reply("I found two.\n\nWho is the father?\n\n- Jean: born 1820\n- Paul"))
    #expect(
      said(relay.requests.last, 1)
        == "I found two.\n\nWho is the father?\n\n"
        + "[Asked with ask_skill_question, these options shown to choose one:]\n"
        + "- Jean: born 1820\n- Paul")
    #expect(said(relay.requests.last, 2) == "Jean")
    let history = String(describing: relay.requests.last?.messages)
    #expect(!history.contains("tool_use"))
    // No skill was loaded, and none is resumed.
    #expect(relay.requests.map(\.effort) == [.standard, .standard])
  }

  @Test func resumesTheLoadedSkillOnceAnswered() async {
    let (session, relay) = stage([
      calls("load_skill", ["name": "fill"]), ask(father), end("Done"), end("Other"),
    ])
    session.send("Fill in")
    await answered(session)
    session.answer(["Paul"])
    await answered(session)
    session.send("Other")
    await answered(session)
    #expect(relay.requests.map(\.effort) == [.standard, .harder, .harder, .standard])
  }

  @Test func aPlainQuestionPausesWithoutASkillToo() async {
    let (session, relay) = stage([ask(["question": "Which Marie?"]), end("Done")])
    session.send("Fill in")
    await answered(session)
    #expect(session.openQuestion == nil)
    #expect(session.items.last?.kind == .reply("Which Marie?"))
    session.send("The eldest")
    await answered(session)
    #expect(said(relay.requests.last, 1) == "Which Marie?")
    #expect(session.items.contains { $0.kind == .reply("Which Marie?") })
  }

  @Test func isNotOfferedWithoutSkills() async {
    let (session, relay) = stage([ask(father), end("Done")], skills: false)
    session.send("Fill in")
    await answered(session)
    #expect(relay.requests.first?.tools.isEmpty == true)
    #expect(relay.requests.count == 2)
    #expect(session.openQuestion == nil)
  }

  @Test func tooManyOptionsAreReadInTheReply() async {
    let options = (1...13).map { JSONValue.object(["label": .string("Option \($0)")]) }
    let (session, relay) = stage([
      ask(["question": "Which?", "options": .array(options)]), end("Done"),
    ])
    session.send("Fill in")
    await answered(session)
    let shown = "Which?\n\n" + (1...13).map { "- Option \($0)" }.joined(separator: "\n")
    #expect(session.openQuestion == nil)
    #expect(session.items.last?.kind == .reply(shown))
    session.send("Option 13")
    await answered(session)
    #expect(said(relay.requests.last, 1) == shown)
  }

  @Test(arguments: [
    (["Louis"], "Louis"), (["Pierre", "Marie"], "- Marie\n- Pierre"),
    ([], localized("None of these")),
  ])
  func severalAreAnsweredTogether(_ labels: [String], _ message: String) async {
    let (session, relay) = stage([ask(children), end("Done")])
    session.send("Fill in")
    await answered(session)
    #expect(session.ticked == ["Marie", "Pierre"])
    session.answer(labels)
    #expect(session.ticked.isEmpty)
    await answered(session)
    #expect(session.items.contains { $0.kind == .question(message) })
    #expect(said(relay.requests.last, 2) == message)
    #expect(said(relay.requests.last, 1)?.contains("to tick, any number of them") == true)
  }

  @Test func whatIsNoAnswerIsIgnored() async {
    let (session, relay) = stage([ask(father), end("Done")])
    session.answer(["Jean"])
    #expect(session.items.isEmpty)
    session.send("Fill in")
    session.answer(["Jean"])
    await answered(session)
    let items = session.items
    session.answer([])
    session.answer(["Jean", "Paul"])
    session.answer(["Louis"])
    session.answer(["Jean", "Louis"])
    #expect(session.items == items)
    #expect(session.openQuestion != nil)
    #expect(relay.requests.count == 1)
  }

  @Test func anAnswerIsToldToTheAppAsATypedOneIs() async {
    let (session, _) = stage([ask(father), end("Done")])
    var questions = 0
    session.onQuestion = { questions += 1 }
    session.send("Fill in")
    await answered(session)
    session.answer(["Jean"])
    #expect(questions == 2)
    await answered(session)
  }

  @Test func aTypedAnswerPutsTheButtonsAwayToo() async {
    let (session, relay) = stage([ask(father), end("Done")])
    session.send("Fill in")
    await answered(session)
    session.send("Neither, it is Jacques")
    #expect(session.openQuestion == nil)
    #expect(
      session.items.contains {
        $0.kind == .reply("Who is the father?\n\n- Jean: born 1820\n- Paul")
      })
    await answered(session)
    #expect(said(relay.requests.last, 2) == "Neither, it is Jacques")
  }

  @Test func clearingTheConversationPutsItAway() async {
    let (session, _) = stage([ask(children)])
    session.send("Fill in")
    await answered(session)
    #expect(session.openQuestion != nil)
    session.clear()
    #expect(session.openQuestion == nil)
    #expect(session.ticked.isEmpty)
    #expect(session.items.isEmpty)
  }
}
