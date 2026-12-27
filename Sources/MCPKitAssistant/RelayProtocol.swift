import Foundation
import MCPKit

/// What the app sends the relay for one model turn.
///
/// The messages are the Messages API's own, kept as JSON the app never interprets beyond the
/// blocks it needs (text, `tool_use`): a reply's thinking blocks must go back exactly as they
/// came, and the app has no reason to know their shape. The relay, not the app, picks the
/// model, so nothing here names one: `effort` says only whether the person asked to try
/// harder.
public struct RelayTurnRequest: Codable, Sendable, Equatable {
  /// The app, as the relay knows it (`filiation`), for its allowance and its logs.
  public var app: String
  public var system: String
  public var tools: [RelayTool]
  public var messages: [JSONValue]
  public var effort: RelayEffort
  /// The task the turn works toward, when the app opted in: left out of the JSON otherwise,
  /// so an ordinary turn is the same request as before tasks existed.
  public var task: RelayTaskRef?

  public init(
    app: String, system: String, tools: [RelayTool], messages: [JSONValue],
    effort: RelayEffort, task: RelayTaskRef? = nil
  ) {
    self.app = app
    self.system = system
    self.tools = tools
    self.messages = messages
    self.effort = effort
    self.task = task
  }

  /// The JSON sent, its keys sorted: the model's prompt cache holds only up to the first byte
  /// that changed, and a tool call's arguments, a dictionary, would come out in another order at
  /// each turn.
  func body() throws -> Data { try MCPJSON.encoder.encode(self) }
}

/// A model vendor the app explicitly approves a task's turns to be sent to. The relay runs a
/// task only on a policy whose models come from one of them.
public struct AssistantVendor: RawRepresentable, Hashable, Codable, Sendable,
  ExpressibleByStringLiteral, CustomStringConvertible
{
  public var rawValue: String

  public init(rawValue: String) { self.rawValue = rawValue }
  public init(stringLiteral value: String) { rawValue = value }

  public init(from decoder: any Decoder) throws {
    rawValue = try decoder.singleValueContainer().decode(String.self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }

  public var description: String { rawValue }

  public static let anthropic: AssistantVendor = "anthropic"
  public static let gemini: AssistantVendor = "gemini"
  public static let openai: AssistantVendor = "openai"
}

/// What a turn says of its task, as `POST /v1/turn` takes it (`task: {id, type, retryOf?,
/// vendors}`). Ids go out lowercased, as the relay keeps them.
public struct RelayTaskRef: Codable, Sendable, Equatable {
  public var id: UUID
  public var type: String
  /// The last settled turn, when the app found its answer invalid and tries again.
  public var retryOf: UUID?
  public var vendors: [AssistantVendor]

  public init(id: UUID, type: String, retryOf: UUID? = nil, vendors: [AssistantVendor]) {
    self.id = id
    self.type = type
    self.retryOf = retryOf
    self.vendors = vendors
  }

  enum CodingKeys: String, CodingKey { case id, type, retryOf, vendors }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let id = try container.decode(String.self, forKey: .id)
    guard let parsed = UUID(uuidString: id) else {
      throw DecodingError.dataCorruptedError(
        forKey: .id, in: container, debugDescription: "Not a UUID")
    }
    self.id = parsed
    type = try container.decode(String.self, forKey: .type)
    retryOf = try container.decodeIfPresent(String.self, forKey: .retryOf).flatMap(
      UUID.init(uuidString:))
    let vendors = try container.decodeIfPresent([AssistantVendor].self, forKey: .vendors)
    self.vendors = vendors ?? [.anthropic]
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id.uuidString.lowercased(), forKey: .id)
    try container.encode(type, forKey: .type)
    try container.encodeIfPresent(retryOf?.uuidString.lowercased(), forKey: .retryOf)
    try container.encode(vendors, forKey: .vendors)
  }
}

/// How the app judged a task's result, as `POST /v1/tasks/outcome` takes it.
public enum AssistantTaskOutcome: String, Codable, Sendable, Equatable {
  /// The app verified the requested result.
  case succeeded
  /// The person declined the proposal.
  case rejected
  /// The result could not be made valid.
  case failed
  /// The person stopped the task.
  case cancelled
}

/// The body of `POST /v1/tasks/outcome`. It carries ids only: never page data, filenames,
/// customer identifiers, error text or messages.
public struct RelayTaskOutcomeReport: Codable, Sendable, Equatable {
  public var app: String
  public var id: UUID
  /// The task's last settled turn.
  public var turnId: UUID
  public var outcome: AssistantTaskOutcome

  public init(app: String, id: UUID, turnId: UUID, outcome: AssistantTaskOutcome) {
    self.app = app
    self.id = id
    self.turnId = turnId
    self.outcome = outcome
  }

  enum CodingKeys: String, CodingKey { case app, id, turnId, outcome }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    app = try container.decode(String.self, forKey: .app)
    guard let id = UUID(uuidString: try container.decode(String.self, forKey: .id)),
      let turnId = UUID(uuidString: try container.decode(String.self, forKey: .turnId))
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .id, in: container, debugDescription: "Not a UUID")
    }
    self.id = id
    self.turnId = turnId
    outcome = try container.decode(AssistantTaskOutcome.self, forKey: .outcome)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(app, forKey: .app)
    try container.encode(id.uuidString.lowercased(), forKey: .id)
    try container.encode(turnId.uuidString.lowercased(), forKey: .turnId)
    try container.encode(outcome, forKey: .outcome)
  }
}

/// What the relay's response headers say of an admitted turn: `x-turn-id`, and for a task
/// turn `x-task-attempt`. A relay that predates tasks sends neither.
public struct RelayTurnInfo: Sendable, Equatable {
  public var id: UUID
  /// The attempt the turn belongs to; nil when the relay did not take the turn as a task's.
  public var taskAttempt: Int?

  public init(id: UUID, taskAttempt: Int? = nil) {
    self.id = id
    self.taskAttempt = taskAttempt
  }

  /// From a response's headers, or nil when it names no turn.
  public init?(headers: (String) -> String?) {
    guard let id = headers("x-turn-id").flatMap(UUID.init(uuidString:)) else { return nil }
    self.id = id
    taskAttempt = headers("x-task-attempt").flatMap { Int($0) }
  }
}

public enum RelayEffort: String, Codable, Sendable {
  /// The relay's default model.
  case standard
  /// A stronger model, costing more of the allowance.
  case harder
}

/// A tool as the Messages API takes it.
public struct RelayTool: Codable, Sendable, Equatable {
  public var name: String
  public var description: String
  public var inputSchema: JSONValue

  public init(_ tool: MCPTool) {
    name = tool.name
    description = tool.description
    inputSchema = tool.json["inputSchema"] ?? .object(["type": "object"])
  }

  enum CodingKeys: String, CodingKey {
    case name, description
    case inputSchema = "input_schema"
  }
}

/// One event of the relay's answer, a server-sent event whose data is this JSON.
public enum RelayEvent: Sendable, Equatable {
  /// The relay admitted the turn, as its response headers say: sent first, before any text.
  /// A transport that cannot read headers never sends it, and the session then treats a task
  /// as one the relay does not track.
  case turnStarted(RelayTurnInfo)
  /// Text of the reply as it is written.
  case text(String)
  /// The whole reply, once written: its content blocks, to append to the conversation as
  /// they are, and why the model stopped.
  case message(content: [JSONValue], stopReason: String)
  /// The allowance after this turn, in the relay's units.
  case usage(used: Int, allowance: Int)
  case error(RelayError)
}

public struct RelayError: Error, Sendable, Equatable, LocalizedError {
  public enum Code: String, Sendable, Codable {
    /// No subscription, or it lapsed.
    case noSubscription = "no_subscription"
    /// This period's allowance is spent.
    case allowanceExhausted = "allowance_exhausted"
    /// Try Harder's share of this period's allowance is spent; the standard model still answers.
    case harderExhausted = "harder_exhausted"
    /// The trial a one-time purchase opened is over, its week or its units spent: only a
    /// subscription answers now. Never asked again, with any model.
    case trialEnded = "trial_ended"
    /// The model declined to answer.
    case refused
    /// Anything else: the relay or the model's API failed.
    case unavailable
    /// A task's type has no policy on the relay. Refused before any model runs, so the kit
    /// asks again as an ordinary turn, which is the only refusal it ever falls back from.
    case taskUnconfigured = "task_unconfigured"
    /// The relay cannot run this kind of task now: disabled, or no model of the approved
    /// vendors. Never asked again as an ordinary turn.
    case taskRefused = "task_refused"
    /// Another turn holds the task, a stale retry, or a closed task.
    case taskConflict = "task_conflict"
    /// The task used up its attempts or units.
    case taskExhausted = "task_exhausted"
    /// The task's escalation needs Try Harder's share, which is spent. Never asked again with
    /// the standard model.
    case taskHarderExhausted = "task_harder_exhausted"
  }

  public var code: Code
  public var message: String

  public init(code: Code, message: String) {
    self.code = code
    self.message = message
  }

  public var errorDescription: String? { message }
}

extension RelayEvent {
  /// The event a server-sent event's data holds, or nil for one this version does not know.
  public init?(json: JSONValue) {
    switch json["type"]?.stringValue {
    case "text":
      guard let text = json["text"]?.stringValue else { return nil }
      self = .text(text)
    case "message":
      guard let content = json["content"]?.arrayValue else { return nil }
      self = .message(content: content, stopReason: json["stop_reason"]?.stringValue ?? "end_turn")
    case "usage":
      guard let used = json["used"]?.intValue, let allowance = json["allowance"]?.intValue
      else { return nil }
      self = .usage(used: used, allowance: allowance)
    case "error":
      let code = json["code"]?.stringValue.flatMap(RelayError.Code.init(rawValue:)) ?? .unavailable
      self = .error(RelayError(code: code, message: json["message"]?.stringValue ?? ""))
    default:
      return nil
    }
  }
}

/// A skill the relay serves for an app: steps the assistant loads with `load_skill` before
/// a task it covers, kept in the app's repository and published to the relay by its CI.
public struct AssistantSkill: Codable, Sendable, Equatable {
  /// A lowercase name, `trace-plan`.
  public var name: String
  /// What the panel's row says while it loads.
  public var title: String
  /// When to load it: listed in the system prompt.
  public var description: String
  /// What must be offered for the skill to be: a tool's name (`calque_edit`), or one of its
  /// operations (`calque_edit.add_wall`), which the app lists in its `capabilities`.
  public var requires: [String]
  /// The effort the rest of the question takes once loaded. `harder` raises it; it never
  /// lowers a Try Harder the person asked for.
  public var effort: RelayEffort?
  /// The model turns the rest of the question may take once loaded.
  public var maxTurns: Int?
  public var body: String
  /// Further text the body names, by path (`references/calibration.md`).
  public var references: [String: String]
  /// The relay's hash of the skill's contents.
  public var hash: String

  public init(
    name: String, title: String, description: String, requires: [String] = [],
    effort: RelayEffort? = nil, maxTurns: Int? = nil, body: String,
    references: [String: String] = [:], hash: String = ""
  ) {
    self.name = name
    self.title = title
    self.description = description
    self.requires = requires
    self.effort = effort
    self.maxTurns = maxTurns
    self.body = body
    self.references = references
    self.hash = hash
  }

  enum CodingKeys: String, CodingKey {
    case name, title, description, requires, effort, body, references, hash
    case maxTurns = "max_turns"
  }
}

/// The largest picture the relay's models read, as `GET /v1/skills` reports it.
public struct AssistantImageLimits: Codable, Sendable, Equatable {
  /// The longest edge, in pixels.
  public var maxEdgePx: Int
  public var maxBytes: Int

  public init(maxEdgePx: Int, maxBytes: Int) {
    self.maxEdgePx = maxEdgePx
    self.maxBytes = maxBytes
  }

  enum CodingKeys: String, CodingKey {
    case maxEdgePx = "max_edge_px"
    case maxBytes = "max_bytes"
  }
}

/// An app's skills on the relay, and the picture limits of the models it runs.
public struct AssistantSkillCatalog: Codable, Sendable, Equatable {
  /// The hash of the set's contents, empty when the app has none.
  public var setHash: String
  public var skills: [AssistantSkill]
  public var image: AssistantImageLimits

  public init(setHash: String, skills: [AssistantSkill], image: AssistantImageLimits) {
    self.setHash = setHash
    self.skills = skills
    self.image = image
  }

  /// No skills: what a relay without them, or one that could not be reached, amounts to. Its
  /// picture limits are the most conservative of the models the relay has run.
  public static let empty = AssistantSkillCatalog(
    setHash: "", skills: [], image: AssistantImageLimits(maxEdgePx: 1568, maxBytes: 5_000_000))

  enum CodingKeys: String, CodingKey {
    case skills, image
    case setHash = "set_hash"
  }
}
