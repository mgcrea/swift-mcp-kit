import Foundation
import ImageIO
import MCPKit
import Observation

/// How a tool's pictures reach the model.
public enum ImageTransport: Sendable {
  /// Base64 in the request, as always: the relay's 2 MB request limit bounds them.
  case inline
  /// Stored on the relay (`PUT /v1/images`) and sent by address, so a conversation can hold
  /// many. The kit never resizes a picture: one over the model's limits is a tool error.
  case upload
}

/// What an app tells its assistant.
public struct AssistantConfiguration: Sendable {
  /// The app as the relay knows it (`filiation`).
  public var app: String
  /// The app's name as the person reads it (`Filiation`).
  public var appName: String
  /// What the model should know about the app and its tools: usually the MCP server's
  /// instructions, which already say how the tools fit together.
  public var instructions: String
  /// Questions offered before the first one, in the person's language.
  public var suggestions: [String]
  /// Tools the assistant is not given, though the MCP server offers them: one that reports to
  /// the activity card, say, which means nothing to the window's own assistant.
  public var withheldTools: Set<String>
  /// Model turns one question may take before the assistant stops and says so.
  public var maxTurns: Int
  /// A tool's text beyond this many characters is cut before the model reads it, and the
  /// model is told so. Every later turn of the question sends it again.
  public var maxToolResultCharacters: Int
  /// Operations of the app's tools a skill may require (`calque_edit.add_wall`), beyond the
  /// tools themselves: a skill is offered once all it requires is.
  public var capabilities: Set<String>
  /// How pictures reach the model. `.inline` unless the app opts in.
  public var imageTransport: ImageTransport

  public init(
    app: String, appName: String, instructions: String, suggestions: [String] = [],
    withheldTools: Set<String> = [], maxTurns: Int = 20, maxToolResultCharacters: Int = 60_000,
    capabilities: Set<String> = [], imageTransport: ImageTransport = .inline
  ) {
    self.app = app
    self.appName = appName
    self.instructions = instructions
    self.suggestions = suggestions
    self.withheldTools = withheldTools
    self.maxTurns = maxTurns
    self.maxToolResultCharacters = maxToolResultCharacters
    self.capabilities = capabilities
    self.imageTransport = imageTransport
  }

  /// The system prompt: the kit's words on who the assistant talks to, then the app's.
  public var systemPrompt: String { systemPrompt(skills: []) }

  /// Where a change shows and how it is taken back, in the system prompt. The Mac's words name
  /// its window and its Edit menu; iOS has no menu bar, so the model would otherwise send the
  /// person to a menu that is not there.
  private static var undoSentence: String {
    #if os(macOS)
      "the change is made at once in the window, and the person can take it back with Edit › Undo"
    #else
      "the change is made at once on screen, and the person can take it back with Undo"
    #endif
  }

  /// The system prompt, listing the skills offered: with none, `systemPrompt` exactly.
  public func systemPrompt(skills: [AssistantSkill]) -> String {
    let base = """
      You are the assistant built into \(appName). The person asking uses \(appName) and is \
      usually not technical. Help with what is open in the app, using the tools: look before \
      you answer, and never guess a name, a date or a number a tool can give you. When a tool \
      changes something, \(Self.undoSentence): say plainly what you changed. Ask before a \
      change the person did not clearly ask for. Answer in the person's language, briefly, \
      without jargon, and without naming the tools.

      \(instructions)
      """
    guard !skills.isEmpty else { return base }
    let list = skills.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
    return base + """


      Skills: before doing what one of these covers, load it with load_skill and follow it.
      \(list)
      """
  }
}

/// One line of the conversation as the panel shows it.
public struct AssistantItem: Identifiable, Sendable, Equatable {
  public enum Kind: Sendable, Equatable {
    case question(String)
    /// The reply's text so far; it grows while the turn streams.
    case reply(String)
    case tool(AssistantToolCall)
    /// Something the kit says, not the model: the turn limit, a stop.
    case notice(String)
  }

  public let id: UUID
  public var kind: Kind

  init(_ kind: Kind) {
    id = UUID()
    self.kind = kind
  }
}

public struct AssistantToolCall: Sendable, Equatable {
  public enum State: Sendable, Equatable { case running, done, failed }

  public var name: String
  /// The tool's title, or its name.
  public var title: String
  /// One line on what the call is about: its first string argument.
  public var summary: String
  public var mutates: Bool
  public var state: State
  /// The start of what the tool answered, for the row's disclosure.
  public var result: String
}

/// A conversation with the app's assistant: the person's questions, the model's turns through
/// the relay, and the app's tools run in-process, as an MCP client would call them.
///
/// The messages sent to the relay are appended to, never edited, so every turn's prefix is
/// the last one's and stays cached.
@MainActor @Observable
public final class AssistantSession {
  public private(set) var items: [AssistantItem] = []
  public private(set) var isWorking = false
  /// The allowance after the last turn, as the relay reported it.
  public private(set) var usage: (used: Int, allowance: Int)?
  /// Why the last question stopped short, when it did.
  public private(set) var error: RelayError?
  /// Whether the next questions use the stronger model.
  public var effort: RelayEffort = .standard

  public let configuration: AssistantConfiguration
  @ObservationIgnored private let transport: any RelayTransport
  @ObservationIgnored private let tools: ToolTable
  @ObservationIgnored private let allowWrites: @MainActor () -> Bool
  @ObservationIgnored private var messages: [JSONValue] = []
  @ObservationIgnored private var task: Task<Void, Never>?
  /// Which question's run may change the transcript. `clear()` moves it on, so a run it
  /// cancelled, still waiting on the relay or a tool, changes nothing when it wakes.
  @ObservationIgnored private var generation = 0
  /// The app's skills, fetched at the conversation's first question and kept for all of it,
  /// so the system prompt only changes when which of them are offered does. Nil until a
  /// fetch succeeds: a failed one (no subscription yet, no network, a Stop) is tried again
  /// at the next question, which until then has no skills.
  @ObservationIgnored private var catalog: AssistantSkillCatalog?
  /// What a loaded skill set for the rest of the question.
  @ObservationIgnored private var questionEffort: RelayEffort?
  @ObservationIgnored private var questionMaxTurns: Int?
  /// The turns this question has taken.
  @ObservationIgnored private var questionTurns = 0
  /// The relay refused Try Harder during this question: a skill does not ask for it again.
  @ObservationIgnored private var harderRefused = false
  /// The pictures stored on the relay, by address, to store again before their day is out.
  @ObservationIgnored private var uploads: [URL: Upload] = [:]
  /// The clock, which tests set.
  @ObservationIgnored var now: @MainActor () -> Date = { Date() }

  private struct Upload {
    var data: Data
    var mimeType: String
    var at: Date
  }

  /// - Parameters:
  ///   - tools: the app's MCP tool table, called in-process.
  ///   - allowWrites: whether the tools that change things are offered, asked at each
  ///     question. The window's own assistant normally may write: its changes are undoable.
  public init(
    configuration: AssistantConfiguration, transport: any RelayTransport, tools: ToolTable,
    allowWrites: @escaping @MainActor () -> Bool = { true }
  ) {
    self.configuration = configuration
    self.transport = transport
    self.tools = tools
    self.allowWrites = allowWrites
  }

  /// Asks a question, and answers it with as many model turns and tool calls as it takes.
  public func send(_ question: String) {
    let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !question.isEmpty, !isWorking else { return }
    error = nil
    items.append(AssistantItem(.question(question)))
    appendUserContent([.object(["type": "text", "text": .string(question)])])
    isWorking = true
    generation += 1
    let run = generation
    task = Task { [weak self] in
      await self?.run(run)
      guard let self, self.generation == run else { return }
      self.isWorking = false
      self.task = nil
    }
  }

  /// Stops the question being answered. A tool already running finishes; nothing after it runs.
  public func stop() {
    task?.cancel()
  }

  /// Drops the last question's error, once its cause is gone: after a subscription is bought
  /// from the panel's banner, say, so the banner does not ask for one that exists.
  public func clearError() {
    error = nil
  }

  /// Forgets the conversation.
  public func clear() {
    stop()
    generation += 1
    task = nil
    isWorking = false
    items = []
    messages = []
    error = nil
    catalog = nil
    uploads = [:]
  }

  // MARK: - The loop

  private func run(_ run: Int) async {
    let writes = allowWrites()
    let listed = tools.listing(allowWrites: writes)
      .filter { !configuration.withheldTools.contains($0.name) }
    if catalog == nil {
      // No skills is what a failed fetch amounts to: the question is still answered.
      let fetched = try? await transport.skills()
      guard generation == run else { return }
      catalog = fetched
    }
    // Which skills are offered is worked out at every question: switching writes off takes
    // away the ones that draw.
    let skills = offeredSkills(offered: listed)
    var offered = listed.map(RelayTool.init)
    if !skills.isEmpty { offered.append(RelayTool(Self.loadSkillTool)) }
    let system = configuration.systemPrompt(skills: skills)
    questionEffort = nil
    questionMaxTurns = nil
    questionTurns = 0
    harderRefused = false
    while questionTurns < turnLimit {
      questionTurns += 1
      guard !Task.isCancelled else { return notice(stopped) }
      await refreshUploads(run)
      guard generation == run else { return }
      let request = RelayTurnRequest(
        app: configuration.app, system: system, tools: offered, messages: messages,
        effort: currentEffort)
      let replyIndex = items.count
      items.append(AssistantItem(.reply("")))
      var reply = ""
      var finished: (content: [JSONValue], stopReason: String)?
      do {
        for try await event in transport.turn(request) {
          guard generation == run else { return }
          switch event {
          case .text(let delta):
            reply += delta
            items[replyIndex].kind = .reply(reply)
          case .message(let content, let stopReason):
            finished = (content, stopReason)
          case .usage(let used, let allowance):
            usage = (used, allowance)
          case .error(let relayError):
            error = relayError
          }
        }
      } catch {
        guard generation == run else { return }
        if Task.isCancelled {
          dropEmptyReply(at: replyIndex)
          return notice(stopped)
        }
        // A credential that cannot be had (no subscription) throws the relay's own error.
        self.error =
          error as? RelayError
          ?? RelayError(code: .unavailable, message: error.localizedDescription)
      }
      guard generation == run else { return }
      // The relay refuses a Try Harder turn once its share of the allowance is spent, before
      // the model runs, so asking again with the standard model loses nothing. The toggle
      // goes off, and the transcript says why.
      if error?.code == .harderExhausted, currentEffort == .harder {
        error = nil
        effort = .standard
        harderRefused = true
        dropEmptyReply(at: replyIndex)
        notice(harderSpent)
        continue
      }
      guard let finished, error == nil else {
        dropEmptyReply(at: replyIndex)
        if error == nil {
          error = RelayError(code: .unavailable, message: localized("The answer was cut off."))
        }
        return
      }

      // The reply's own text, whatever streamed: the message is what was really written.
      let text = Self.text(of: finished.content)
      if text.isEmpty {
        dropEmptyReply(at: replyIndex)
      } else {
        items[replyIndex].kind = .reply(text)
      }
      messages.append(.object(["role": "assistant", "content": .array(finished.content)]))

      switch finished.stopReason {
      case "tool_use":
        let results = await runTools(
          in: finished.content, allowWrites: writes, skills: skills, system: system,
          tools: offered, run: run)
        guard generation == run else { return }
        appendUserContent(results)
      case "refusal":
        error = RelayError(code: .refused, message: "")
        return
      default:
        return
      }
    }
    let steps = questionTurns
    notice(
      localized(
        "Stopped after \(steps) steps without finishing. Ask to go on, or ask something narrower."))
  }

  /// The turns this question may take: the app's, or those a loaded skill allows after it.
  private var turnLimit: Int { questionMaxTurns ?? configuration.maxTurns }

  /// Try Harder, asked by the person or by a loaded skill, until the relay refuses it. A skill
  /// never lowers it.
  private var currentEffort: RelayEffort {
    guard !harderRefused else { return .standard }
    return effort == .harder || questionEffort == .harder ? .harder : .standard
  }

  /// The skills known so far: none until a fetch succeeded.
  private var skillCatalog: AssistantSkillCatalog { catalog ?? .empty }

  // MARK: - Skills

  static let loadSkillName = "load_skill"

  static let loadSkillTool = MCPTool(
    name: loadSkillName,
    description:
      "Loads the steps of a skill listed in the system prompt, before doing what it covers, or one of the references its steps name.",
    properties: [
      "name": ["type": "string", "description": "The skill's name."],
      "reference": [
        "type": "string",
        "description": "One of the skill's references, as its steps name it, instead of the steps.",
      ],
    ], required: ["name"], annotations: .readOnly)

  /// The skills whose requirements this question's tools meet: a tool offered, or an
  /// operation the app lists in `capabilities` of a tool offered.
  func offeredSkills(offered: [MCPTool]) -> [AssistantSkill] {
    let names = Set(offered.map(\.name))
    return skillCatalog.skills.filter { skill in
      skill.requires.allSatisfy { requirement in
        guard let dot = requirement.firstIndex(of: ".") else {
          return names.contains(requirement) || configuration.capabilities.contains(requirement)
        }
        return names.contains(String(requirement[..<dot]))
          && configuration.capabilities.contains(requirement)
      }
    }
  }

  private func loadSkill(_ input: JSONValue, offered: [AssistantSkill]) -> ToolResult {
    let wanted = input["name"]?.stringValue ?? ""
    let names = offered.map(\.name).joined(separator: ", ")
    guard let skill = skillCatalog.skills.first(where: { $0.name == wanted }) else {
      return .failure("No skill named '\(wanted)'. The skills offered: \(names).")
    }
    guard offered.contains(where: { $0.name == wanted }) else {
      return .failure(
        "'\(wanted)' needs \(skill.requires.joined(separator: ", ")), not all offered now: "
          + "writes may be off. The skills offered: \(names.isEmpty ? "none" : names).")
    }
    if let reference = input["reference"]?.stringValue, !reference.isEmpty {
      let key = [reference, "references/\(reference)", "references/\(reference).md"]
        .first { skill.references[$0] != nil }
      guard let key, let text = skill.references[key] else {
        let known = skill.references.keys.sorted().joined(separator: ", ")
        return .failure(
          "'\(skill.name)' has no reference '\(reference)'. Its references: \(known.isEmpty ? "none" : known)."
        )
      }
      return .text(text)
    }
    if let effort = skill.effort { questionEffort = effort }
    // Counted from here: the turns already taken are not the skill's.
    if let maxTurns = skill.maxTurns { questionMaxTurns = questionTurns + maxTurns }
    return .text(skill.body)
  }

  /// Runs each tool the reply asked for, in order, and answers every one of them: a reply
  /// whose calls are not all answered cannot be followed.
  private func runTools(
    in content: [JSONValue], allowWrites: Bool, skills: [AssistantSkill], system: String,
    tools offered: [RelayTool], run: Int
  ) async -> [JSONValue] {
    let skillsInPlay = !skillCatalog.skills.isEmpty
    var results: [JSONValue] = []
    // Pictures sent inline after a failed upload, by result and block: dropped at the end if
    // the reply's results together would make the next request too big for the relay.
    var inlined: [(result: Int, block: Int)] = []
    for block in content where block["type"]?.stringValue == "tool_use" {
      guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else {
        continue
      }
      let input = block["input"] ?? .object([:])
      let loadsSkill = skillsInPlay && name == Self.loadSkillName
      let tool = loadsSkill ? nil : tools.tool(named: name)
      let skill =
        loadsSkill ? skillCatalog.skills.first { $0.name == input["name"]?.stringValue } : nil
      let index = items.count
      items.append(
        AssistantItem(
          .tool(
            AssistantToolCall(
              name: name, title: skill?.title ?? tool?.title ?? name,
              summary: loadsSkill
                ? (input["reference"]?.stringValue ?? "") : Self.summary(of: input),
              mutates: tool?.mutates ?? false, state: .running, result: ""))))

      let result: ToolResult
      if Task.isCancelled {
        result = .failure("The person stopped the assistant before this ran.")
      } else if loadsSkill {
        result = loadSkill(input, offered: skills)
      } else if configuration.withheldTools.contains(name) {
        result = .failure("No tool named '\(name)'.")
      } else {
        result = await tools.call(name: name, arguments: input, allowWrites: allowWrites)
      }
      // Cleared while the tool ran: the transcript it would write into is gone.
      guard generation == run else { return results }
      let sent = await blocks(of: result, run: run)
      guard generation == run else { return results }
      if case .tool(var call) = items[index].kind {
        call.state = result.isError ? .failed : .done
        call.result = String(result.text.prefix(2_000))
        items[index].kind = .tool(call)
      }
      inlined += sent.inlined.map { (result: results.count, block: $0) }
      // A picture that could not be sent does not make the call a failure: the tool did its
      // work, and an edit read as failed might be made twice. Its block says what happened.
      results.append(
        .object([
          "type": "tool_result", "tool_use_id": .string(id),
          "content": .array(sent.blocks), "is_error": .bool(result.isError),
        ]))
    }
    if !inlined.isEmpty,
      requestSize(system: system, tools: offered, pending: results) > Self.inlineBudget
    {
      for (result, block) in inlined {
        guard case .object(var object) = results[result],
          case .array(var content)? = object["content"]
        else { continue }
        content[block] = Self.unsentPicture
        object["content"] = .array(content)
        results[result] = .object(object)
      }
    }
    return results
  }

  /// A tool's result as the model reads it, and which of its blocks are pictures sent inline
  /// because their upload failed.
  private func blocks(of result: ToolResult, run: Int) async -> (
    blocks: [JSONValue], inlined: [Int]
  ) {
    var blocks: [JSONValue] = []
    var inlined: [Int] = []
    for item in result.content {
      switch item {
      case .text(let text):
        blocks.append(.object(["type": "text", "text": .string(trimmed(text))]))
      case .image(let data, let mimeType):
        let inline = Self.base64Block(data, mimeType)
        guard configuration.imageTransport == .upload else {
          blocks.append(inline)
          continue
        }
        if let problem = imageProblem(data) {
          blocks.append(.object(["type": "text", "text": .string(problem)]))
          continue
        }
        do {
          let url = try await transport.upload(image: data, mimeType: mimeType)
          if generation == run { uploads[url] = Upload(data: data, mimeType: mimeType, at: now()) }
          blocks.append(Self.urlBlock(url))
        } catch {
          if Task.isCancelled {
            blocks.append(Self.stoppedPicture)
            continue
          }
          // Inline instead, while the reply's results leave the request under the relay's
          // limit: `runTools` checks once every call is answered.
          inlined.append(blocks.count)
          blocks.append(inline)
        }
      case .resourceLink(let uri, let name, let description, _):
        blocks.append(
          .object([
            "type": "text",
            "text": .string([name, description, uri].compactMap { $0 }.joined(separator: ": ")),
          ]))
      }
    }
    // Most tools answer with a short lede and put the data in `structuredContent`, which an
    // MCP client hands its model as JSON: so does this.
    if let structured = result.structuredContent {
      blocks.append(
        .object(["type": "text", "text": .string(trimmed(MCPJSON.string(structured)))]))
    }
    if blocks.isEmpty { blocks = [.object(["type": "text", "text": "(no output)"])] }
    return (blocks, inlined)
  }

  // MARK: - Pictures

  /// What the requests may weigh with pictures inline, under the relay's 2,000,000 bytes.
  static let inlineBudget = 1_800_000

  static func base64Block(_ data: Data, _ mimeType: String) -> JSONValue {
    .object([
      "type": "image",
      "source": .object([
        "type": "base64", "media_type": .string(mimeType),
        "data": .string(data.base64EncodedString()),
      ]),
    ])
  }

  static func urlBlock(_ url: URL) -> JSONValue {
    .object([
      "type": "image", "source": .object(["type": "url", "url": .string(url.absoluteString)]),
    ])
  }

  static let unsentPicture: JSONValue = .object([
    "type": "text",
    "text": "[The picture could not be sent: try again, or ask for a smaller region.]",
  ])

  static let stoppedPicture: JSONValue = .object([
    "type": "text", "text": "[The person stopped the assistant before the picture was sent.]",
  ])

  static let expiredPicture: JSONValue = .object([
    "type": "text", "text": "[a picture that expired; render it again if you need it]",
  ])

  /// Why the model could not read a picture, from its header alone, or nil. The kit never
  /// shrinks one: a tool's picture may carry its own scale (millimetres per pixel). With the
  /// relay's limits unknown (no catalog yet), nothing is refused here.
  private func imageProblem(_ data: Data) -> String? {
    guard let limits = catalog?.image else { return nil }
    if data.count > limits.maxBytes {
      return "The picture weighs \(data.count) bytes, over the \(limits.maxBytes) the model reads: "
        + "ask for a smaller width or a region."
    }
    guard let size = Self.pixelSize(of: data), max(size.width, size.height) > limits.maxEdgePx
    else { return nil }
    return "The picture is \(size.width)×\(size.height) px, over the \(limits.maxEdgePx) px the "
      + "model reads: ask for a smaller width or a region."
  }

  static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return (width, height)
  }

  /// The next request's size with `pending` as the person's last content, encoded as the
  /// transport encodes it.
  private func requestSize(system: String, tools: [RelayTool], pending: [JSONValue]) -> Int {
    let request = RelayTurnRequest(
      app: configuration.app, system: system, tools: tools,
      messages: messages + [.object(["role": "user", "content": .array(pending)])],
      effort: currentEffort)
    return (try? JSONEncoder().encode(request).count) ?? .max
  }

  /// Stores again each picture half a day old, so its address outlives the relay's day. One
  /// that cannot be stored again in time is taken out of the transcript: a request that
  /// names a dead address would fail at every later turn.
  private func refreshUploads(_ run: Int) async {
    let halfDay: TimeInterval = 12 * 3600
    let deadline: TimeInterval = 23 * 3600
    for (url, upload) in uploads where now().timeIntervalSince(upload.at) >= halfDay {
      do {
        let fresh = try await transport.upload(image: upload.data, mimeType: upload.mimeType)
        guard generation == run else { return }
        uploads[url] = nil
        uploads[fresh] = Upload(data: upload.data, mimeType: upload.mimeType, at: now())
        if fresh != url { replaceImages(at: url, with: Self.urlBlock(fresh)) }
      } catch {
        // A Stop is not the relay failing: the address may well be alive.
        guard generation == run, !Task.isCancelled else { return }
        if now().timeIntervalSince(upload.at) >= deadline {
          uploads[url] = nil
          replaceImages(at: url, with: Self.expiredPicture)
        }
      }
    }
  }

  /// Rewrites every image block of the transcript at `url`. It breaks the cached prefix from
  /// there, which happens only after a failure or a change of the relay's key.
  private func replaceImages(at url: URL, with replacement: JSONValue) {
    func replaced(_ value: JSONValue) -> JSONValue {
      switch value {
      case .object(let object):
        if object["type"]?.stringValue == "image",
          object["source"]?["url"]?.stringValue == url.absoluteString
        {
          return replacement
        }
        return .object(object.mapValues(replaced))
      case .array(let array):
        return .array(array.map(replaced))
      default:
        return value
      }
    }
    messages = messages.map(replaced)
  }

  private func trimmed(_ text: String) -> String {
    let limit = configuration.maxToolResultCharacters
    guard text.count > limit else { return text }
    return String(text.prefix(limit))
      + "\n\n[Cut at \(limit) of \(text.count) characters. Ask the tool for less: a narrower range, a page, a filter.]"
  }

  /// Adds content to the conversation as the person's. Two user messages in a row (a question
  /// after one that was stopped mid-turn) become one, as the API expects turns to alternate.
  private func appendUserContent(_ content: [JSONValue]) {
    if let last = messages.last, last["role"]?.stringValue == "user",
      let earlier = last["content"]?.arrayValue
    {
      messages[messages.count - 1] = .object(["role": "user", "content": .array(earlier + content)])
    } else {
      messages.append(.object(["role": "user", "content": .array(content)]))
    }
  }

  private func dropEmptyReply(at index: Int) {
    guard index < items.count, items[index].kind == .reply("") else { return }
    items.remove(at: index)
  }

  private var stopped: String { localized("Stopped.") }
  private var harderSpent: String {
    localized(
      "Try Harder's share of this month's allowance is used up, so this answer uses the standard model."
    )
  }

  private func notice(_ text: String) {
    items.append(AssistantItem(.notice(text)))
  }

  static func text(of content: [JSONValue]) -> String {
    content.filter { $0["type"]?.stringValue == "text" }
      .compactMap { $0["text"]?.stringValue }
      .joined(separator: "\n\n")
  }

  /// A call's first string argument, by key order, so one call always reads the same.
  static func summary(of input: JSONValue) -> String {
    guard let object = input.objectValue else { return "" }
    for key in object.keys.sorted() {
      if let value = object[key]?.stringValue { return value }
    }
    return ""
  }
}
