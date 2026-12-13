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

  public init(
    app: String, system: String, tools: [RelayTool], messages: [JSONValue],
    effort: RelayEffort
  ) {
    self.app = app
    self.system = system
    self.tools = tools
    self.messages = messages
    self.effort = effort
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
    /// The model declined to answer.
    case refused
    /// Anything else: the relay or the model's API failed.
    case unavailable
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
