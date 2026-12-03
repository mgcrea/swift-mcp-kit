import Foundation

/// Where a task stands, as the agent says it.
public enum AgentTaskState: String, Sendable, Hashable, CaseIterable {
  case working
  case done
  case failed
}

/// One report from an agent about a task it is doing: what it is doing now, and how far along.
///
/// The agent sends these through an app's `<prefix>_report_progress` tool
/// (`ToolTable.addProgressTool`), because MCP gives a client no way to push its progress to a
/// server: progress notifications run the other way, and the stateless revision has no stream
/// for one to ride on. A value, so the store that shows them does not care where they came
/// from (`source`).
public struct AgentReport: Sendable, Hashable {

  /// How a report reached the app.
  public enum Source: String, Sendable, Hashable {
    /// The loopback MCP server's progress tool.
    case loopback
    /// A job run somewhere else, an agent in the cloud say, relayed by the app.
    case remote
  }

  public var task: String
  public var title: String?
  public var message: String
  public var step: Int?
  public var total: Int?
  public var state: AgentTaskState
  /// What the task is about, in the app's terms (Filiation: a tree's id). The app's sink sets
  /// it from the argument it named in `AgentTarget`, resolved.
  public var target: String?
  public var source: Source
  public var date: Date

  public init(
    task: String, title: String? = nil, message: String, step: Int? = nil, total: Int? = nil,
    state: AgentTaskState = .working, target: String? = nil, source: Source = .loopback,
    date: Date = .now
  ) {
    self.task = task
    self.title = title
    self.message = message
    self.step = step
    self.total = total
    self.state = state
    self.target = target
    self.source = source
    self.date = date
  }

  // MARK: Limits

  public static let longestMessage = 500
  public static let longestTitle = 120
  public static let longestTaskID = 64
  public static let longestTarget = 200

  /// A task id an agent may pass: 1 to 64 letters, digits, `-` or `_`. Narrow on purpose: it
  /// is drawn nowhere, but it keys the store, and nothing gains from an id holding a newline.
  public static func isValidTaskID(_ id: String) -> Bool {
    !id.isEmpty && id.count <= longestTaskID
      && id.unicodeScalars.allSatisfy {
        ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "_"
      }
  }

  /// A new task's id: eight hex characters, short enough for an agent to carry cheaply.
  public static func mintTaskID() -> String {
    String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
  }

  // MARK: Parsing

  /// What a bad call is told. The sentence names the field, so a model can correct the call.
  public struct Refusal: Error, LocalizedError, Sendable, Hashable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
  }

  /// The report a call's arguments make, with its target's raw text left for the app's sink to
  /// resolve. A pure function: a `task` absent is minted here, an unknown one simply starts a
  /// task under that id.
  public static func parse(
    arguments: JSONValue, target: AgentTarget?, now: Date = .now,
    mint: () -> String = mintTaskID
  ) throws(Refusal) -> AgentReport {
    let task: String
    switch arguments["task"] {
    case nil, .null?: task = mint()
    case .string(let value)? where isValidTaskID(value): task = value
    default:
      throw Refusal(
        "'task' must be the id a previous report answered with: 1 to \(longestTaskID) "
          + "letters, digits, '-' or '_'. Leave it out to start a new task.")
    }

    let title = try text(arguments, "title", longest: longestTitle)
    guard let message = try text(arguments, "message", longest: longestMessage) else {
      throw Refusal("'message' is required: one or two sentences on what is happening now.")
    }

    let step = try integer(arguments, "step", minimum: 0)
    let total = try integer(arguments, "total", minimum: 1)
    if let step, let total, step > total {
      throw Refusal("'step' (\(step)) is past 'total' (\(total)).")
    }

    let state: AgentTaskState
    switch arguments["state"] {
    case nil, .null?: state = .working
    case .string(let value)? where AgentTaskState(rawValue: value) != nil:
      state = AgentTaskState(rawValue: value)!
    default:
      throw Refusal("'state' must be one of working, done, failed.")
    }

    var targetText: String?
    if let target { targetText = try text(arguments, target.name, longest: longestTarget) }

    return AgentReport(
      task: task, title: title, message: message, step: step, total: total, state: state,
      target: targetText, source: .loopback, date: now)
  }

  /// A string field, trimmed; nil when absent, null or blank.
  private static func text(
    _ arguments: JSONValue, _ name: String, longest: Int
  ) throws(Refusal) -> String? {
    switch arguments[name] {
    case nil, .null?: return nil
    case .string(let raw)?:
      let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !value.isEmpty else { return nil }
      guard value.count <= longest else {
        throw Refusal("'\(name)' is \(value.count) characters; at most \(longest).")
      }
      return value
    default:
      throw Refusal("'\(name)' must be a string.")
    }
  }

  private static func integer(
    _ arguments: JSONValue, _ name: String, minimum: Int
  ) throws(Refusal) -> Int? {
    switch arguments[name] {
    case nil, .null?: return nil
    case .int(let value)? where value >= minimum: return value
    case .double(let value)?
    where value.rounded() == value && value >= Double(minimum)
      && value < 1e9:
      return Int(value)
    default:
      throw Refusal("'\(name)' must be a whole number, \(minimum) or more.")
    }
  }

  // MARK: Instructions

  /// The paragraph an app appends to its server instructions, said once to every client.
  public static func instructions(toolName: String) -> String {
    """
    While working on a task that takes more than a few calls (research, a batch of changes), \
    tell the person what you are doing with \(toolName): its title once, then what is \
    happening at each milestone (not at every call), with step and total when you know them, \
    and state done or failed at the end. The first report answers with a task id; pass it to \
    every later report of that task. In a message, link each thing of the app you name, as \
    the tool's description says, and an https page you cite. If a report answers shown: \
    false, the person has turned reports off: do not report again.
    """
  }
}

/// The argument an app's progress tool takes to say which window a task is about: its name in
/// the schema (Filiation `tree`, Carbone `library`) and its description. An app with one
/// window passes none, and the tool has no such field.
public struct AgentTarget: Sendable, Hashable {
  public let name: String
  public let description: String

  public init(name: String, description: String) {
    self.name = name
    self.description = description
  }
}

/// What became of a report: whether the person sees it.
public enum AgentReportDelivery: Sendable, Hashable {
  case shown
  /// The person has turned agent reports off. The agent is told so it stops sending them.
  case hidden
}

/// Where an app's progress tool sends each report: the app resolves its target (throwing a
/// sentence for the agent when it cannot), hands it to its store, and says whether it shows.
public typealias AgentReportSink = @Sendable (AgentReport) async throws -> AgentReportDelivery

extension ToolTable {

  /// Adds `<prefix>_report_progress`, the tool an agent tells the person what it is doing
  /// with (agent activity spec §1).
  ///
  /// Always listed, whatever the write toggle says: it changes what a window shows, never the
  /// person's data, and a research agent working with writes off must still be able to say
  /// what it is doing. Annotated read-only for the same reason, which also spares the person a
  /// permission prompt at every report in a client that asks only for tools that change
  /// things.
  ///
  /// - Parameters:
  ///   - mentionKinds: The kinds of `mcp:<kind>/<id>` link the app resolves, each with what
  ///     its id is, for the tool's description: `["person": "a person's id"]`.
  public mutating func addProgressTool(
    prefix: String, target: AgentTarget? = nil, mentionKinds: [String: String] = [:],
    sink: @escaping AgentReportSink
  ) {
    let name = "\(prefix)_report_progress"
    add(Self.progressTool(name: name, target: target, mentionKinds: mentionKinds)) {
      arguments in
      let report = try AgentReport.parse(arguments: arguments, target: target)
      let delivery = try await sink(report)
      let lede: String
      switch delivery {
      case .shown:
        lede =
          report.state == .working
          ? "Shown in the app." : "Shown in the app as \(report.state.rawValue)."
      case .hidden:
        lede = "The person has turned agent reports off in the app: do not report again."
      }
      return .answer(
        lede,
        ["task": .string(report.task), "shown": .bool(delivery == .shown)])
    }
  }

  static func progressTool(
    name: String, target: AgentTarget?, mentionKinds: [String: String]
  ) -> MCPTool {
    var properties: [String: JSONValue] = [
      "task": [
        "type": "string",
        "description":
          "The task id the first report answered with. Left out, a new task starts.",
      ],
      "title": [
        "type": "string",
        "description": .string(
          "What the task is, in a few words, on the first report: \"Find the parents of "
            + "Jean Durand\". At most \(AgentReport.longestTitle) characters."),
      ],
      "message": [
        "type": "string",
        "description": .string(
          "What is happening now, in one or two sentences. At most "
            + "\(AgentReport.longestMessage) characters. Markdown links only."),
      ],
      "step": ["type": "integer", "minimum": 0, "description": "Steps done so far."],
      "total": [
        "type": "integer", "minimum": 1,
        "description": "Steps in all. Left out, the person sees a spinner.",
      ],
      "state": [
        "type": "string", "enum": ["working", "done", "failed"],
        "description": "working by default; done or failed on the last report.",
      ],
    ]
    if let target {
      properties[target.name] = ["type": "string", "description": .string(target.description)]
    }

    var links = "an https page as [label](https://…)"
    if !mentionKinds.isEmpty {
      let kinds = mentionKinds.sorted { $0.key < $1.key }
        .map { "[label](mcp:\($0.key)/<\($0.value)>)" }
        .joined(separator: ", ")
      links = "\(kinds), which the person can click to see it in the app, and \(links)"
    }

    return MCPTool(
      name: name,
      title: "Report progress",
      description:
        "Tell the person, in the app's window, what you are doing on a task that takes more "
        + "than a few calls. Report at milestones, not at every call. In message, link "
        + "\(links). Answers with the task id to pass to every later report of the task, and "
        + "shown: false when the person has turned reports off.",
      properties: properties,
      required: ["message"],
      gate: .always,
      annotations: .readOnly)
  }
}
