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
  /// What a tool's row says its call is about, beside the tool's title: the app names what the
  /// input gives by id. Empty for a row with its title alone, nil for the kit's own line, the
  /// input's first string argument. Asked as the tool starts and never waited for, so a slow
  /// one reaches the row after the tool's own answer. Not asked for a call the person stopped
  /// before it ran.
  public var callSummary: (@Sendable (_ tool: String, _ input: JSONValue) async -> String?)?

  public init(
    app: String, appName: String, instructions: String, suggestions: [String] = [],
    withheldTools: Set<String> = [], maxTurns: Int = 20, maxToolResultCharacters: Int = 60_000,
    capabilities: Set<String> = [], imageTransport: ImageTransport = .inline,
    callSummary: (@Sendable (_ tool: String, _ input: JSONValue) async -> String?)? = nil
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
    self.callSummary = callSummary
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

  var isQuestion: Bool {
    if case .question = kind { true } else { false }
  }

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
  /// One line on what the call is about: the app's (`AssistantConfiguration.callSummary`),
  /// else its first string argument.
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
  /// The task the conversation works toward, once the app started one with
  /// `send(_:task:)`, until `clear()`.
  public private(set) var task: AssistantTaskStatus?
  /// The answers offered to the question the assistant is waiting on, when it offered any: nil
  /// as soon as anything is sent, or the conversation is cleared. The question is the last
  /// reply's text, and can be answered in the person's own words all the same.
  public private(set) var openQuestion: AssistantQuestion?
  /// The labels ticked so far, in a question that takes several. The conversation's rather than
  /// the panel's for the reason `draft` is: a column taken away and put back keeps them.
  var ticked: Set<String> = []
  /// Called when the model gave a task's final answer (phase `.answered`): the app checks
  /// the result on a copy of the document, then calls `retryTask(feedback:)` or
  /// `reportTaskOutcome(_:)`. Called whatever the task's tracking, since an untracked or
  /// unconfigured task's drawing still wants checking.
  @ObservationIgnored public var onTaskAnswered: (@MainActor (AssistantTaskStatus) -> Void)?

  /// What is written in the composer and not asked yet. The conversation's rather than the
  /// panel's, so it survives a panel an app takes away and puts back (a column that switches
  /// between two things), and a second panel on the same conversation shows it too.
  public var draft = ""

  /// A suggestion that waits in the composer for the person's consent.
  struct Proposal: Identifiable {
    let id = UUID()
    let suggestion: String
    /// What the person was writing in the composer, to put back after.
    let displaced: String
  }

  /// The last suggestion that waited. The conversation's, like the draft it stands in: with one
  /// in each panel, a consent sheet put away in one window wrote over what was typed in another.
  @ObservationIgnored private var proposal: Proposal?

  /// Writes a suggestion into the composer, and answers what `withdraw(_:)` takes it back by.
  func propose(_ suggestion: String) -> Proposal.ID {
    // Taken in place of one that still waits: what that one displaced is what the person wrote.
    let isWaiting = proposal.map { $0.suggestion == draft } ?? false
    let next = Proposal(
      suggestion: suggestion, displaced: isWaiting ? proposal?.displaced ?? "" : draft)
    proposal = next
    draft = suggestion
    return next.id
  }

  /// Puts back what a suggestion turned down had displaced. Nothing where another suggestion
  /// took its place, or where the person wrote over it since; with nothing displaced, the
  /// suggestion stays, for them to ask or to change.
  func withdraw(_ id: Proposal.ID) {
    guard let proposal, proposal.id == id, draft == proposal.suggestion,
      !proposal.displaced.isEmpty
    else { return }
    draft = proposal.displaced
    self.proposal = nil
  }

  /// Empties the composer, whose question is asked, or puts back what a suggestion displaced.
  func takeDraft() {
    draft = proposal?.displaced ?? ""
    proposal = nil
  }

  /// Called as each question is asked, before any turn or tool of it runs: where an app settles
  /// what the question is about (the document in front, say), so that the person moving to
  /// another window while it is answered does not change it.
  @ObservationIgnored public var onQuestion: (@MainActor () -> Void)?

  public let configuration: AssistantConfiguration
  @ObservationIgnored private let transport: any RelayTransport
  @ObservationIgnored private let tools: ToolTable
  @ObservationIgnored private let allowWrites: @MainActor () -> Bool
  @ObservationIgnored private var messages: [JSONValue] = []
  @ObservationIgnored private var runTask: Task<Void, Never>?
  /// Which question's run may change the transcript. `clear()` moves it on, so a run it
  /// cancelled, still waiting on the relay or a tool, changes nothing when it wakes.
  @ObservationIgnored private var generation = 0
  /// The app's skills, fetched at the conversation's first question and kept for all of it,
  /// so the system prompt only changes when which of them are offered does. Nil until a
  /// fetch succeeds: a failed one (no subscription yet, no network, a Stop) is tried again
  /// at the next question, which until then has no skills.
  @ObservationIgnored private var catalog: AssistantSkillCatalog?
  // Only a pause for input carries a skill across sends. Recheck eligibility on resume.
  @ObservationIgnored private var pendingSkill: String?
  /// The reply that asks `openQuestion`.
  @ObservationIgnored private var openQuestionItem: AssistantItem.ID?
  @ObservationIgnored private var activeSkill: String?
  /// What a loaded skill set for the rest of the question.
  @ObservationIgnored private var questionEffort: RelayEffort?
  @ObservationIgnored private var questionMaxTurns: Int?
  /// The turns this question has taken.
  @ObservationIgnored private var questionTurns = 0
  /// The relay refused Try Harder during this question: a skill does not ask for it again.
  @ObservationIgnored private var harderRefused = false
  /// The pictures stored on the relay, by address, to store again before their day is out.
  @ObservationIgnored private var uploads: [URL: Upload] = [:]
  /// The `retryOf` the next run's first turn carries: set by `retryTask(feedback:)` only.
  @ObservationIgnored private var pendingRetryOf: UUID?
  /// The tier the open task's requests keep (`AssistantSubscription.credential()`), for that
  /// task only: a new task, or `clear()`, starts another.
  @ObservationIgnored private var pin: (task: UUID, pin: CredentialPin)?
  /// How this question's run ended, for the task's phase.
  @ObservationIgnored private var runAnswered = false
  @ObservationIgnored private var runPaused = false
  /// The reply being streamed, as far as it was received, and the item it is shown in.
  @ObservationIgnored private var streamed: (index: Int, text: String)?
  /// The next time `streamed` is shown, while one is due.
  @ObservationIgnored private var showing: Task<Void, Never>?
  /// How long a reply's text gathers before it is shown. A relay sends a few characters at a
  /// time, 80 times a second or more, and each showing lays the reply out again.
  static let showInterval = Duration.milliseconds(50)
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
  /// While a task is open (started with `send(_:task:)`, not yet reported), the question
  /// continues it: a correction, or the answer to a skill's question.
  public func send(_ question: String) {
    send(question, stronger: false)
  }

  func send(_ question: String, stronger: Bool) {
    let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !question.isEmpty, !isWorking else { return }
    if task?.isOpen == false { task = nil }
    // A task that lost its account cannot go on: the question is an ordinary one, under
    // whatever credential applies now.
    if let status = task, Self.lostItsAccount(status) {
      task = nil
      pin = nil
    }
    onQuestion?()
    items.append(AssistantItem(.question(question)))
    begin([.object(["type": "text", "text": .string(question)])], stronger: stronger)
  }

  /// Answers the open question with the labels of the options chosen, as the person's ordinary
  /// message: the label itself, several as a list, or "None of these" when nothing is ticked
  /// where several could be. Does nothing with no question open, while the assistant works, or
  /// with labels that do not answer the question.
  public func answer(_ labels: [String]) {
    guard let message = openQuestion?.answer(labels) else { return }
    send(message)
  }

  /// Asks a question that works toward `task`: its turns carry the task to the relay, which
  /// runs them on the type's policy. The same task again continues it; another one starts it,
  /// leaving the one before unreported.
  ///
  /// A relay with no policy for the type answers `task_unconfigured` before any model runs:
  /// the question is then asked again as an ordinary one, the only refusal the kit falls back
  /// from. Every other task refusal stops the question.
  public func send(_ question: String, task: AssistantTask) {
    let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !isWorking else { return }
    if self.task?.task.id != task.id || self.task?.isOpen == false
      || self.task.map(Self.lostItsAccount) == true
    {
      self.task = AssistantTaskStatus(task: task, tracking: .pending, phase: .running)
      // A task begun again starts on the credential of this moment.
      pin = nil
    }
    send(trimmed)
  }

  /// Asks the model to try a task again once the app found its answer invalid: `feedback`,
  /// what the app's checks found, goes to the model as the next turn, naming the last
  /// settled turn as the one retried (`retryOf`), which starts the task's next attempt.
  ///
  /// Nothing is replayed: no tool call of the earlier attempt runs again, and the model is
  /// told to read the document before changing it. Answers false, sending nothing, unless the
  /// task is tracked and answered (`canRetry`).
  @discardableResult
  public func retryTask(feedback: String) -> Bool {
    let feedback = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isWorking, let status = task, status.canRetry, let last = status.lastTurnID,
      !feedback.isEmpty
    else { return false }
    pendingRetryOf = last
    notice(localized("The result did not pass the app's checks. Trying again."))
    begin([
      .object([
        "type": "text",
        "text": .string(
          "[App validation: the app checked the result of your last answer and it does not pass. "
            + "Changes already made stay made: never repeat one. Read the current document "
            + "first, then fix only what the checks name.]\n\n" + feedback),
      ])
    ])
    return true
  }

  /// Tells the relay how the task ended, as the app judged it, and closes it: `.succeeded`
  /// only once the app verified the requested result, `.rejected` when the person declined
  /// the proposal, `.cancelled` when they stopped it. Saying the same again is safe.
  ///
  /// Answers whether the relay was told: false, sending nothing, when it does not account for
  /// the task (`canReport` is false: untracked, unconfigured, or no turn settled). Throws the
  /// relay's error, or `task_conflict` while a question of the task is still running; the
  /// task stays open when it throws.
  @discardableResult
  public func reportTaskOutcome(_ outcome: AssistantTaskOutcome) async throws -> Bool {
    guard var status = task else { return false }
    if case .running = status.phase {
      throw RelayError(
        code: .taskConflict, message: localized("The task is still running. Stop it first."))
    }
    guard status.canReport, let turn = status.lastTurnID else {
      if status.isOpen {
        status.phase = .reported(outcome)
        task = status
      }
      return false
    }
    let report = RelayTaskOutcomeReport(
      app: configuration.app, id: status.task.id, turnId: turn, outcome: outcome)
    let transport = transport
    try await CredentialScope.$pin.withValue(credentialPin(for: status.task.id)) {
      try await transport.reportTaskOutcome(report)
    }
    // A clear() or another task while the report was out: that status is no longer this one.
    guard task?.task.id == status.task.id else { return true }
    status = task ?? status
    status.phase = .reported(outcome)
    task = status
    return true
  }

  @ObservationIgnored private var strongerTurn = false

  /// Starts a run with the requested effort for this message only.
  private func begin(_ content: [JSONValue], stronger: Bool = false) {
    strongerTurn = stronger
    error = nil
    closeQuestion()
    appendUserContent(content)
    if var status = task {
      status.phase = .running
      task = status
    }
    isWorking = true
    generation += 1
    let run = generation
    self.runTask = Task { [weak self] in
      await self?.run(run)
      guard let self, self.generation == run else { return }
      self.isWorking = false
      self.runTask = nil
      self.finishTask()
    }
  }

  /// Waits for an answer among `question`'s options, asked by the reply `item`.
  private func open(_ question: AssistantQuestion, askedBy item: AssistantItem.ID) {
    openQuestion = question
    openQuestionItem = item
    ticked = Set(question.options.filter(\.isSelected).map(\.label))
  }

  /// Puts the buttons away, and writes what they offered under the question, so that the answer
  /// can still be read against it.
  private func closeQuestion() {
    if let openQuestion, let index = items.firstIndex(where: { $0.id == openQuestionItem }),
      case .reply(let text) = items[index].kind
    {
      items[index].kind = .reply(text + "\n\n" + openQuestion.list)
    }
    forgetQuestion()
  }

  private func forgetQuestion() {
    openQuestion = nil
    openQuestionItem = nil
    ticked = []
  }

  /// The task's phase once a run ended, and the app told of an answer.
  private func finishTask() {
    pendingRetryOf = nil
    guard var status = task, case .running = status.phase else { return }
    if let error, Self.ends(status, error, pinned: pin?.pin.tier) {
      status.phase = .refused(error)
    } else if runAnswered {
      status.phase = .answered
    } else if runPaused {
      status.phase = .awaitingPerson
    } else {
      status.phase = .interrupted
    }
    task = status
    if status.phase == .answered { onTaskAnswered?(status) }
  }

  /// The refusals that end a task's question as the task's own: `task_unconfigured` too,
  /// once the relay admitted a turn of the task and so no longer falls back from it.
  static let taskRefusals: Set<RelayError.Code> = [
    .taskUnconfigured, .taskRefused, .taskConflict, .taskExhausted, .taskHarderExhausted,
  ]

  /// Whether `error` refused the task itself: one of `taskRefusals`, or the task losing the
  /// account the relay took it under, whose credential it keeps to the end
  /// (`CredentialPin`): the trial ended, or that tier's credential is gone (`no_subscription`
  /// with a tier `pinned`). Before any turn of it settled, or asked as ordinary turns
  /// (`unconfigured`), the task takes the credential of the moment, like any question.
  static func ends(_ status: AssistantTaskStatus, _ error: RelayError, pinned: AssistantTier?)
    -> Bool
  {
    if taskRefusals.contains(error.code) { return true }
    guard status.tracking != .unconfigured, status.lastTurnID != nil else { return false }
    return error.code == .trialEnded || (error.code == .noSubscription && pinned != nil)
  }

  /// A task refused because it lost its account (`ends`): closed for the next ordinary
  /// question, and begun afresh, under a new pin, by `send(_:task:)`. Until then its outcome
  /// can still be reported, under its own account while that credential is there.
  static func lostItsAccount(_ status: AssistantTaskStatus) -> Bool {
    guard case .refused(let error) = status.phase else { return false }
    return error.code == .trialEnded || error.code == .noSubscription
  }

  /// The pin of `task`: the open task's own, or a fresh one when another task begins.
  private func credentialPin(for task: UUID) -> CredentialPin {
    if let pin, pin.task == task { return pin.pin }
    let fresh = CredentialPin()
    pin = (task, fresh)
    return fresh
  }

  /// The pin of the task the run's requests work toward, nil for an ordinary question.
  private var runPin: CredentialPin? {
    guard let task, task.isOpen, task.tracking != .unconfigured else { return nil }
    return credentialPin(for: task.task.id)
  }

  /// Stops the question being answered. A tool already running finishes; nothing after it runs.
  public func stop() {
    runTask?.cancel()
  }

  /// Drops the last question's error, once its cause is gone: after a subscription is bought
  /// from the panel's banner, say, so the banner does not ask for one that exists.
  public func clearError() {
    error = nil
  }

  /// Forgets the conversation. An open task the relay tracks is reported `.cancelled`, best
  /// effort and without waiting: the person dropped it. One whose question is still running
  /// is not, as the relay would refuse it until the stopped turn settles; nor is `stop()`
  /// ever a report, since the person may go on with the task after it.
  public func clear() {
    if let status = task, status.canReport, let turn = status.lastTurnID {
      let report = RelayTaskOutcomeReport(
        app: configuration.app, id: status.task.id, turnId: turn, outcome: .cancelled)
      let transport = transport
      let pin = credentialPin(for: status.task.id)
      Task {
        await CredentialScope.$pin.withValue(pin) { try? await transport.reportTaskOutcome(report) }
      }
    }
    stop()
    generation += 1
    dropStream()
    runTask = nil
    task = nil
    pin = nil
    pendingRetryOf = nil
    isWorking = false
    items = []
    messages = []
    error = nil
    forgetQuestion()
    pendingSkill = nil
    activeSkill = nil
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
    if !skills.isEmpty {
      offered.append(RelayTool(Self.askSkillTool))
      offered.append(RelayTool(Self.loadSkillTool))
    }
    let system = configuration.systemPrompt(skills: skills)
    let resumed = skills.first { $0.name == pendingSkill }
    pendingSkill = nil
    activeSkill = resumed?.name
    questionEffort = resumed?.effort
    questionMaxTurns = resumed?.maxTurns
    var retried = false
    questionTurns = 0
    harderRefused = false
    runAnswered = false
    runPaused = false
    var retryOf = pendingRetryOf
    pendingRetryOf = nil
    while questionTurns < turnLimit {
      questionTurns += 1
      guard !Task.isCancelled else { return notice(stopped) }
      await refreshUploads(run)
      guard generation == run else { return }
      // The task rides on every turn of the question, tool results included; `retryOf` only
      // on the first turn of a retry, which starts the next attempt.
      let taskRef =
        task.flatMap { $0.tracking == .unconfigured ? nil : $0.task.ref(retryOf: retryOf) }
      retryOf = nil
      let request = RelayTurnRequest(
        app: configuration.app, system: system, tools: offered, messages: messages,
        effort: currentEffort, task: taskRef)
      let replyIndex = items.count
      items.append(AssistantItem(.reply("")))
      var reply = ""
      var finished: (content: [JSONValue], stopReason: String)?
      var admitted: RelayTurnInfo?
      // The task's pin rides with the turn's credential: the stream's own task inherits it.
      let turnPin = taskRef.map { credentialPin(for: $0.id) }
      let stream = CredentialScope.$pin.withValue(turnPin) { transport.turn(request) }
      do {
        for try await event in stream {
          guard generation == run else { return }
          switch event {
          case .turnStarted(let info):
            admitted = info
          case .text(let delta):
            reply += delta
            show(reply, at: replyIndex)
          case .message(let content, let stopReason):
            finished = (content, stopReason)
          case .usage(let used, let allowance):
            usage = (used, allowance)
          case .error(let relayError):
            error = relayError
          }
        }
        guard generation == run else { return }
        endStream()
      } catch {
        guard generation == run else { return }
        endStream()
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
      // A task type with no policy is refused before any model runs: the same request goes
      // again without the task, as an ordinary turn, and so does the rest of the conversation.
      // Only before the relay admitted any turn of the task, and never for a retry: a task
      // it already accounts for is never moved off its policy.
      if error?.code == .taskUnconfigured, taskRef != nil, taskRef?.retryOf == nil,
        var status = task, status.tracking == .pending
      {
        error = nil
        status.tracking = .unconfigured
        task = status
        dropEmptyReply(at: replyIndex)
        questionTurns -= 1
        continue
      }
      // The relay refuses a Try Harder turn once its share of the allowance is spent, before
      // the model runs, so asking again with the standard model loses nothing. The toggle
      // goes off, and the transcript says why. Never for a task's turn: its model is the
      // policy's, and a refused escalation is the task's own refusal.
      if error?.code == .harderExhausted, currentEffort == .harder, taskRef == nil {
        error = nil
        effort = .standard
        harderRefused = true
        dropEmptyReply(at: replyIndex)
        notice(harderSpent)
        continue
      }
      guard let finished, error == nil else {
        // Refused before the relay accounted for any turn of the task: the task holds no
        // account yet, so its next question takes the credential of that moment.
        if let turnPin, admitted == nil, task?.lastTurnID == nil { turnPin.release() }
        dropEmptyReply(at: replyIndex)
        if error == nil {
          error = RelayError(code: .unavailable, message: localized("The answer was cut off."))
        }
        return
      }
      if taskRef != nil { settle(admitted) }

      // Never retain an incomplete tool_use block or execute any of its siblings.
      // Retry once from the last complete exchange. Prior tool results remain in history.
      if finished.stopReason == "max_tokens" {
        items.remove(at: replyIndex)
        guard !retried, questionTurns < turnLimit, !Task.isCancelled else {
          pendingSkill = activeSkill
          error = RelayError(code: .unavailable, message: localized("The answer was cut off."))
          return
        }
        retried = true
        notice(localized("The answer was cut off. Retrying in smaller steps."))
        appendUserContent([
          [
            "type": "text",
            "text":
              "[Client recovery: output limit reached. No calls from the interrupted response ran. Keep the same scope and permissions. Do not repeat completed edits. Check current state first and use a much smaller batch or a shorter answer.]",
          ]
        ])
        continue
      }
      // A pause is a single question, not a document operation. Store it as ordinary
      // assistant text so the next user response cannot leave an unanswered tool call.
      // With no skill loaded, the pause resumes none. With none offered, neither is the tool.
      if finished.stopReason == "tool_use", !skills.isEmpty,
        finished.content.filter({ $0["type"] == "tool_use" }).count == 1,
        let ask = finished.content.first(where: {
          $0["type"] == "tool_use" && $0["name"]?.stringValue == Self.askSkillName
        }),
        let prompt = ask["input"]?["question"]?.stringValue?.trimmingCharacters(
          in: .whitespacesAndNewlines),
        !prompt.isEmpty
      {
        // What the person reads and what the model does part only over the buttons, which say
        // to the one what the other needs in words.
        var shown = [Self.text(of: finished.content), prompt].filter { !$0.isEmpty }.joined(
          separator: "\n\n")
        var stored = shown
        switch AssistantQuestion.offer(from: ask["input"] ?? [:]) {
        case .none:
          break
        case .text(let list):
          shown += "\n\n" + list
          stored = shown
        case .buttons(let question):
          stored += "\n\n" + question.record
          open(question, askedBy: items[replyIndex].id)
        }
        items[replyIndex].kind = .reply(shown)
        messages.append([
          "role": "assistant", "content": [["type": "text", "text": .string(stored)]],
        ])
        pendingSkill = activeSkill
        runPaused = true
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
        runAnswered = true
        return
      }
    }
    let steps = questionTurns
    notice(
      localized(
        "Stopped after \(steps) steps without finishing. Ask to go on, or ask something narrower."))
  }

  /// A task's turn settled: the relay's id for it becomes the one a retry or an outcome
  /// names. A relay that named no attempt does not account for the task.
  private func settle(_ admitted: RelayTurnInfo?) {
    guard var status = task else { return }
    if let admitted {
      status.lastTurnID = admitted.id
      if let attempt = admitted.taskAttempt {
        status.attempt = attempt
        status.tracking = .tracked
      }
    }
    if status.tracking == .pending { status.tracking = .untracked }
    task = status
  }

  /// The turns this question may take: the app's, or those a loaded skill allows after it.
  private var turnLimit: Int { questionMaxTurns ?? configuration.maxTurns }

  /// Try Harder, asked by the person or by a loaded skill, until the relay refuses it. A skill
  /// never lowers it.
  private var currentEffort: RelayEffort {
    guard !harderRefused else { return .standard }
    return strongerTurn || effort == .harder || questionEffort == .harder ? .harder : .standard
  }

  /// The skills known so far: none until a fetch succeeded.
  private var skillCatalog: AssistantSkillCatalog { catalog ?? .empty }

  // MARK: - Skills

  /// Named for its first use. The skills published name it, so it keeps the name now that it
  /// asks outside of them too.
  nonisolated static let askSkillName = "ask_skill_question"

  static let askSkillTool = MCPTool(
    name: askSkillName,
    description:
      "Asks the person for a clarification, a choice or a confirmation, with a skill loaded or not. Call it alone, with the full question and proposal in the person's language. This pauses until the person answers, and resumes the loaded skill if there is one. When the answers can be named, give them as options, which the person sees as buttons: a yes or no, one of a few, or several to tick (multiple). Do not repeat the options in the question. The person can always type another answer instead, so never add an option such as Other. Never use for a final report.",
    properties: [
      "question": ["type": "string"],
      "options": [
        "type": "array", "minItems": 1, "maxItems": .int(AssistantQuestion.mostOptions),
        "description":
          "The answers offered: two or more, or a single one with multiple. Leave out for an open question.",
        "items": [
          "type": "object",
          "properties": [
            "label": [
              "type": "string",
              "description":
                "The answer in a few words, in the person's language, different from every other label. Plain text, no Markdown or link.",
            ],
            "detail": [
              "type": "string",
              "description":
                "What helps to choose, shown smaller under the label: dates, a place, a consequence. Plain text.",
            ],
            "selected": [
              "type": "boolean",
              "description": "Ticked to begin with. Only with multiple.",
            ],
          ],
          "required": ["label"],
        ],
      ],
      "multiple": [
        "type": "boolean",
        "description": "Whether the person may tick several options, or none. False by default.",
      ],
    ], required: ["question"], annotations: .readOnly)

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
    guard activeSkill != skill.name else { return .text(skill.body) }
    activeSkill = skill.name
    questionEffort = skill.effort
    questionMaxTurns = nil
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
      // The app's line can take a moment: the row shows without one until then, rather than
      // with an id that turns into a name.
      let wordSummary = loadsSkill ? nil : configuration.callSummary
      let summary =
        loadsSkill
        ? (input["reference"]?.stringValue ?? "")
        : wordSummary == nil ? Self.summary(of: input) : ""
      items.append(
        AssistantItem(
          .tool(
            AssistantToolCall(
              name: name, title: skill?.title ?? tool?.title ?? name, summary: summary,
              mutates: tool?.mutates ?? false, state: .running, result: ""))))
      // Beside the tool, and not waited for: naming somebody can cost the app a read as long as
      // the tool's own, and a stop or an answer should not hang on it.
      if let wordSummary, !Task.isCancelled {
        let row = items[index].id
        Task {
          let worded = await wordSummary(name, input) ?? Self.summary(of: input)
          // By its id: the row's place can have moved by then, and a cleared one is gone.
          guard let index = items.firstIndex(where: { $0.id == row }),
            case .tool(var call) = items[index].kind
          else { return }
          call.summary = worded
          items[index].kind = .tool(call)
        }
      }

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
          let transport = transport
          let url = try await CredentialScope.$pin.withValue(runPin) {
            try await transport.upload(image: data, mimeType: mimeType)
          }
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
    return (try? request.body().count) ?? .max
  }

  /// Stores again each picture half a day old, so its address outlives the relay's day. One
  /// that cannot be stored again in time is taken out of the transcript: a request that
  /// names a dead address would fail at every later turn.
  private func refreshUploads(_ run: Int) async {
    let halfDay: TimeInterval = 12 * 3600
    let deadline: TimeInterval = 23 * 3600
    for (url, upload) in uploads where now().timeIntervalSince(upload.at) >= halfDay {
      do {
        let transport = transport
        let fresh = try await CredentialScope.$pin.withValue(runPin) {
          try await transport.upload(image: upload.data, mimeType: upload.mimeType)
        }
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

  /// Shows a reply's text as it grows: its first words at once, then every `showInterval`.
  private func show(_ text: String, at index: Int) {
    let isFirst = streamed == nil
    streamed = (index, text)
    if isFirst { showStreamed() }
    guard showing == nil else { return }
    showing = Task { [weak self] in
      try? await Task.sleep(for: Self.showInterval)
      guard !Task.isCancelled, let self else { return }
      self.showing = nil
      self.showStreamed()
    }
  }

  private func showStreamed() {
    guard let streamed, items.indices.contains(streamed.index) else { return }
    let kind = AssistantItem.Kind.reply(streamed.text)
    if items[streamed.index].kind != kind { items[streamed.index].kind = kind }
  }

  /// The stream ended, however it did: what is left of its text is shown now.
  private func endStream() {
    showStreamed()
    dropStream()
  }

  private func dropStream() {
    showing?.cancel()
    showing = nil
    streamed = nil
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
