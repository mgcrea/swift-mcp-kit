import Foundation

/// One objective the app measures across model turns (the relay's tasks, `TASKS.md` in the
/// mgcrea-assistant repo): drawing a plan from a picture, say. A task opts the question into
/// the relay's per-type policy (its models, attempts and budget), and the app reports how it
/// ended once it checked the result itself.
///
/// Make a fresh one for each new objective, and keep it across tool calls and corrections.
public struct AssistantTask: Sendable, Hashable {
  public let id: UUID
  /// The type as the relay's console configures it, `calque.draw-from-plan`.
  public var type: String
  /// The vendors the app explicitly approves this task's turns to be sent to.
  public var vendors: [AssistantVendor]

  public init(type: String, vendors: [AssistantVendor] = [.anthropic], id: UUID = UUID()) {
    self.id = id
    self.type = type
    var seen = Set<AssistantVendor>()
    self.vendors = vendors.filter { seen.insert($0).inserted }
  }

  func ref(retryOf: UUID? = nil) -> RelayTaskRef {
    RelayTaskRef(id: id, type: type, retryOf: retryOf, vendors: vendors)
  }
}

/// Where a task stands, as the session knows it.
public struct AssistantTaskStatus: Sendable, Equatable {
  /// Whether the relay accounts for the task.
  public enum Tracking: Sendable, Equatable {
    /// No turn of the task was admitted yet.
    case pending
    /// The relay took its turns as the task's (`x-task-attempt`): retries and outcomes count.
    case tracked
    /// The relay has no policy for the type (`task_unconfigured`, refused before any model
    /// ran): the question went on as an ordinary conversation, and so do later ones.
    case unconfigured
    /// The relay answered without naming an attempt: one that predates tasks and ignored the
    /// field. Nothing is accounted, so there is nothing to retry or report.
    case untracked
  }

  public enum Phase: Sendable, Equatable {
    /// A question of the task is being answered.
    case running
    /// The model gave its final answer: the app checks the result now, then calls
    /// `retryTask(feedback:)` or `reportTaskOutcome(_:)`.
    case answered
    /// A skill asked the person something; their answer continues the task.
    case awaitingPerson
    /// The question stopped short: the person stopped it, the turn limit, the answer cut off
    /// or the relay unavailable. The document may hold some of the changes: read it before
    /// another change.
    case interrupted
    /// The relay refused a turn of the task (`task_refused`, `task_conflict`,
    /// `task_exhausted`, `task_harder_exhausted`). It is never asked again as an ordinary turn.
    /// Also `trial_ended`, for a task the relay took on the trial, and `no_subscription`
    /// when the credential the task started under is gone: a task never moves to another
    /// account, which would not know it. Such a task is closed for the next ordinary
    /// question, and `send(_:task:)` begins it afresh under the credential of that moment.
    case refused(RelayError)
    /// The app reported how it ended: the task is closed.
    case reported(AssistantTaskOutcome)
  }

  public var task: AssistantTask
  public var tracking: Tracking
  public var phase: Phase
  /// The last turn of the task that settled, as the relay named it (`x-turn-id`): what a
  /// retry or an outcome names. A refused turn never replaces it.
  public var lastTurnID: UUID?
  /// The attempt of the last settled turn, as the relay counted it.
  public var attempt: Int?

  /// Whether `retryTask(feedback:)` may send now.
  public var canRetry: Bool { tracking == .tracked && phase == .answered && lastTurnID != nil }

  /// Whether an outcome would reach the relay.
  public var canReport: Bool {
    guard tracking == .tracked, lastTurnID != nil else { return false }
    switch phase {
    case .running, .reported: return false
    default: return true
    }
  }

  var isOpen: Bool {
    if case .reported = phase { return false }
    return true
  }
}
