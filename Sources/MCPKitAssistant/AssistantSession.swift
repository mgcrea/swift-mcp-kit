import Foundation
import MCPKit
import Observation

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

  public init(
    app: String, appName: String, instructions: String, suggestions: [String] = [],
    withheldTools: Set<String> = [], maxTurns: Int = 20, maxToolResultCharacters: Int = 60_000
  ) {
    self.app = app
    self.appName = appName
    self.instructions = instructions
    self.suggestions = suggestions
    self.withheldTools = withheldTools
    self.maxTurns = maxTurns
    self.maxToolResultCharacters = maxToolResultCharacters
  }

  /// The system prompt: the kit's words on who the assistant talks to, then the app's.
  public var systemPrompt: String {
    """
    You are the assistant built into \(appName). The person asking uses \(appName) and is \
    usually not technical. Help with what is open in the app, using the tools: look before \
    you answer, and never guess a name, a date or a number a tool can give you. When a tool \
    changes something, the change is made at once in the window, and the person can take it \
    back with Edit › Undo: say plainly what you changed. Ask before a change the person did \
    not clearly ask for. Answer in the person's language, briefly, without jargon, and \
    without naming the tools.

    \(instructions)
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
  }

  // MARK: - The loop

  private func run(_ run: Int) async {
    let writes = allowWrites()
    let offered = tools.listing(allowWrites: writes)
      .filter { !configuration.withheldTools.contains($0.name) }
    for _ in 0..<configuration.maxTurns {
      guard !Task.isCancelled else { return notice(stopped) }
      let request = RelayTurnRequest(
        app: configuration.app, system: configuration.systemPrompt,
        tools: offered.map(RelayTool.init), messages: messages, effort: effort)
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
      if error?.code == .harderExhausted, effort == .harder {
        error = nil
        effort = .standard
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
        let results = await runTools(in: finished.content, allowWrites: writes, run: run)
        guard generation == run else { return }
        appendUserContent(results)
      case "refusal":
        error = RelayError(code: .refused, message: "")
        return
      default:
        return
      }
    }
    let steps = configuration.maxTurns
    notice(
      localized(
        "Stopped after \(steps) steps without finishing. Ask to go on, or ask something narrower."))
  }

  /// Runs each tool the reply asked for, in order, and answers every one of them: a reply
  /// whose calls are not all answered cannot be followed.
  private func runTools(
    in content: [JSONValue], allowWrites: Bool, run: Int
  ) async -> [JSONValue] {
    var results: [JSONValue] = []
    for block in content where block["type"]?.stringValue == "tool_use" {
      guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else {
        continue
      }
      let input = block["input"] ?? .object([:])
      let tool = tools.tool(named: name)
      let index = items.count
      items.append(
        AssistantItem(
          .tool(
            AssistantToolCall(
              name: name, title: tool?.title ?? name, summary: Self.summary(of: input),
              mutates: tool?.mutates ?? false, state: .running, result: ""))))

      let result: ToolResult
      if Task.isCancelled {
        result = .failure("The person stopped the assistant before this ran.")
      } else if configuration.withheldTools.contains(name) {
        result = .failure("No tool named '\(name)'.")
      } else {
        result = await tools.call(name: name, arguments: input, allowWrites: allowWrites)
      }
      // Cleared while the tool ran: the transcript it would write into is gone.
      guard generation == run else { return results }
      if case .tool(var call) = items[index].kind {
        call.state = result.isError ? .failed : .done
        call.result = String(result.text.prefix(2_000))
        items[index].kind = .tool(call)
      }
      results.append(
        .object([
          "type": "tool_result", "tool_use_id": .string(id),
          "content": .array(blocks(of: result)), "is_error": .bool(result.isError),
        ]))
    }
    return results
  }

  private func blocks(of result: ToolResult) -> [JSONValue] {
    var blocks: [JSONValue] = []
    for item in result.content {
      switch item {
      case .text(let text):
        blocks.append(.object(["type": "text", "text": .string(trimmed(text))]))
      case .image(let data, let mimeType):
        blocks.append(
          .object([
            "type": "image",
            "source": .object([
              "type": "base64", "media_type": .string(mimeType),
              "data": .string(data.base64EncodedString()),
            ]),
          ]))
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
    return blocks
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
