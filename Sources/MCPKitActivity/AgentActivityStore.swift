import Foundation
import MCPKit
import Observation

/// One task an agent reports on: everything its reports said, newest last.
public struct AgentTask: Identifiable, Hashable, Sendable {

  /// One report's worth of what the card shows.
  public struct Entry: Hashable, Sendable {
    public var message: String
    public var step: Int?
    public var total: Int?
    public var state: AgentTaskState
    public var date: Date
  }

  /// Where the task stands for the person: the agent's own state, or quiet when a working
  /// task stopped reporting.
  public enum Phase: Hashable, Sendable {
    case working
    /// Working, by its last report, and silent for `AgentTask.quietAfter` since: an agent that
    /// stopped, crashed or was interrupted never says done.
    case quiet(since: Date)
    case done
    case failed
  }

  /// Five minutes: longer than an agent reading a long page or thinking between two reports.
  public static let quietAfter: TimeInterval = 300

  public let id: String
  public var title: String?
  public var target: String?
  public var source: AgentReport.Source
  public var started: Date
  public var entries: [Entry]

  public var latest: Entry { entries[entries.count - 1] }
  public var updated: Date { latest.date }
  public var state: AgentTaskState { latest.state }
  public var message: String { latest.message }

  /// The latest step and the latest total, each from the newest report that gave it: an agent
  /// may say the total once and then only the step, and a report without numbers between two
  /// with them should not make the bar disappear. A step past the total is drawn at the total.
  public var progress: (step: Int, total: Int)? {
    guard let total = entries.last(where: { $0.total != nil })?.total else { return nil }
    let step = entries.last(where: { $0.step != nil })?.step ?? 0
    return (min(step, total), total)
  }

  public func phase(now: Date) -> Phase {
    switch state {
    case .done: .done
    case .failed: .failed
    case .working:
      now.timeIntervalSince(updated) >= Self.quietAfter ? .quiet(since: updated) : .working
    }
  }

  public var isFinished: Bool { state != .working }

  init(report: AgentReport) {
    id = report.task
    title = report.title
    target = report.target
    source = report.source
    started = report.date
    entries = [Entry(report)]
  }

  mutating func apply(_ report: AgentReport, keeping limit: Int) {
    if let title = report.title { self.title = title }
    if let target = report.target { self.target = target }
    source = report.source
    entries.append(Entry(report))
    if entries.count > limit { entries.removeFirst(entries.count - limit) }
  }
}

extension AgentTask.Entry {
  init(_ report: AgentReport) {
    self.init(
      message: report.message, step: report.step, total: report.total, state: report.state,
      date: report.date)
  }
}

/// The tasks agents have reported on since launch, for the app's windows to show (agent
/// activity spec §3).
///
/// Memory only: nothing survives a quit. One store for the app, fed by the progress tool's
/// sink (`receiver(isShown:)`) and, later, by whatever relays reports from elsewhere.
@MainActor
@Observable
public final class AgentActivityStore {

  /// Every task kept, the one updated last first.
  public private(set) var tasks: [AgentTask] = []
  private var dismissed: Set<String> = []
  /// Opened by the person, so a finished task stays a card rather than fold to a pill.
  private var expanded: Set<String> = []
  /// Folded to a pill by the person, or by opening another task in its place.
  private var collapsed: Set<String> = []

  public let capacity: Int
  public let messagesPerTask: Int

  /// Whether the person sees what agents report: the app's preference, set by the app. While it
  /// is off no window draws a card, the toolbar lists nothing, and the progress tool tells the
  /// agent so it stops reporting. Reports are still taken, so turning it on shows the tasks
  /// under way.
  public var isShown = true

  /// The app's side of the links in messages, for every view that draws one: the card and the
  /// toolbar's list both resolve through it, so a living person a tree withholds is never named
  /// in either.
  @ObservationIgnored public var resolver: any AgentMentionResolver = NoAgentMentions()

  /// How long a finished task stays a card before it folds to a pill.
  public static let collapseAfterDone: TimeInterval = 5

  public init(capacity: Int = 20, messagesPerTask: Int = 50) {
    precondition(capacity > 0 && messagesPerTask > 0)
    self.capacity = capacity
    self.messagesPerTask = messagesPerTask
  }

  public func task(_ id: String) -> AgentTask? {
    tasks.first { $0.id == id }
  }

  // MARK: Reports

  public func receive(_ report: AgentReport) {
    if let index = tasks.firstIndex(where: { $0.id == report.task }) {
      var task = tasks.remove(at: index)
      task.apply(report, keeping: messagesPerTask)
      tasks.insert(task, at: 0)
    } else {
      tasks.insert(AgentTask(report: report), at: 0)
    }
    // A task working again unfolds: the person folded what it said then, not what it says now.
    if report.state == .working { collapsed.remove(report.task) }
    evict()
  }

  /// Past capacity, the finished task updated longest ago goes first, then the oldest; never
  /// the task just reported on, which is first, even when it finished in its only report.
  private func evict() {
    while tasks.count > capacity {
      let index =
        tasks.indices.dropFirst().last(where: { tasks[$0].isFinished }) ?? tasks.count - 1
      let id = tasks.remove(at: index).id
      dismissed.remove(id)
      expanded.remove(id)
      collapsed.remove(id)
    }
  }

  /// Takes a report and says whether the person sees it (`isShown`).
  public func deliver(_ report: AgentReport) -> AgentReportDelivery {
    receive(report)
    return isShown ? .shown : .hidden
  }

  /// The sink `ToolTable.addProgressTool` takes, once the app has resolved the report's target:
  /// hands each report to the store on the main actor (`deliver`).
  public nonisolated var receiver: AgentReportSink {
    { [weak self] report in
      await self?.deliver(report) ?? .hidden
    }
  }

  // MARK: What the person did

  /// Hides a task from every window until it is restored. A new task still shows.
  public func dismiss(_ id: String) {
    dismissed.insert(id)
    expanded.remove(id)
  }

  /// Shows a dismissed or folded task again as its window's card, folding the others: a card is
  /// the newest task not folded, so the task restored would otherwise stay a pill, or past the
  /// pills drawn.
  public func restore(_ id: String) {
    dismissed.remove(id)
    focus(id, among: tasks)
  }

  public func isDismissed(_ id: String) -> Bool { dismissed.contains(id) }

  public func expand(_ id: String) {
    collapsed.remove(id)
    expanded.insert(id)
  }

  public func collapse(_ id: String) {
    expanded.remove(id)
    collapsed.insert(id)
  }

  /// Whether a task is drawn as a pill: folded by the person, or finished well since and not
  /// opened again. A failure stays open until the person folds or closes it.
  public func isCollapsed(_ task: AgentTask, now: Date) -> Bool {
    if collapsed.contains(task.id) { return true }
    if expanded.contains(task.id) { return false }
    return task.state == .done && now.timeIntervalSince(task.updated) >= Self.collapseAfterDone
  }

  /// The tasks a window draws, the one updated last first: those `matches` accepts that the
  /// person has not dismissed. None while reports are not shown.
  public func visibleTasks(matching matches: (AgentTask) -> Bool) -> [AgentTask] {
    guard isShown else { return [] }
    return tasks.filter { !dismissed.contains($0.id) && matches($0) }
  }

  /// Opens `id` as the window's card and folds the others it draws.
  public func focus(_ id: String, among shown: [AgentTask]) {
    for task in shown where task.id != id { collapse(task.id) }
    expand(id)
  }
}
