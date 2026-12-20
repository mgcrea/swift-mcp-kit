import Foundation
import MCPKit
import Testing

@testable import MCPKitAssistant

private typealias Entitlement = AssistantSubscription.Entitlement
private typealias TrialPurchase = AssistantSubscription.TrialPurchase

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func subscription(_ jws: String, in seconds: TimeInterval) -> Entitlement {
  Entitlement(jws: jws, expires: now.addingTimeInterval(seconds))
}

private func pro(_ jws: String = "pro", purchased: Bool = true, revoked: Bool = false)
  -> TrialPurchase
{
  TrialPurchase(jws: jws, purchased: purchased, revoked: revoked)
}

@Suite("The assistant's trial credential")
struct AssistantTrialCredentialTests {
  private func select(
    _ subscriptions: [Entitlement], trials: [TrialPurchase], pinned: AssistantTier? = nil
  ) -> AssistantSubscription.Credential? {
    AssistantSubscription.select(
      subscriptions, justBought: nil, trials: trials, pinned: pinned, now: now)
  }

  @Test("a running subscription always wins over the trial")
  func subscriptionWins() {
    let chosen = select([subscription("sub", in: 60)], trials: [pro()])
    #expect(chosen == .init(jws: "sub", tier: .subscription))
  }

  @Test("with no subscription running, the buyer's own purchase opens the trial")
  func trialFallback() {
    #expect(select([], trials: [pro()]) == .init(jws: "pro", tier: .trial))
    #expect(
      select([subscription("lapsed", in: -1)], trials: [pro()]) == .init(jws: "pro", tier: .trial))
  }

  @Test("a Family Sharing copy never opens the trial")
  func familyShared() {
    #expect(select([], trials: [pro("family", purchased: false)]) == nil)
    #expect(
      select([], trials: [pro("family", purchased: false), pro("own")])
        == .init(jws: "own", tier: .trial))
  }

  @Test("a refunded purchase never opens the trial")
  func revoked() {
    #expect(select([], trials: [pro("refunded", revoked: true)]) == nil)
  }

  @Test("without a trial product, the choice is the subscription's alone, as before")
  func noTrialProduct() {
    let plain = AssistantSubscription(productID: "io.test.assistant", app: "sample")
    #expect(plain.trialProductID == nil)
    #expect(plain.tier == nil)
    let cases: [([Entitlement], Entitlement?)] = [
      ([], nil), ([subscription("a", in: 60)], nil), ([subscription("a", in: -1)], nil),
      ([], subscription("bought", in: 60)),
      ([subscription("a", in: 60)], subscription("b", in: 600)),
    ]
    for (listed, bought) in cases {
      let chosen = AssistantSubscription.select(
        listed, justBought: bought, trials: [], pinned: nil, now: now)
      #expect(chosen?.jws == AssistantSubscription.current(listed, justBought: bought, now: now))
      #expect(chosen.map { $0.tier == .subscription } ?? true)
    }
    let trial = AssistantSubscription(
      productID: "io.test.assistant", app: "sample", trialProductID: "io.test.pro")
    #expect(trial.trialProductID == "io.test.pro")
  }

  @Test("a task begun on the trial keeps it after a subscription is bought")
  func pinnedTask() {
    let assistant = AssistantSubscription(
      productID: "io.test.assistant", app: "sample", trialProductID: "io.test.pro")
    let task = CredentialPin()
    let first = assistant.resolve([], justBought: nil, trials: [pro()], pin: task, now: now)
    #expect(first?.tier == .trial)
    #expect(task.tier == .trial)
    #expect(assistant.tier == .trial)

    let running = [subscription("sub", in: 600)]
    #expect(
      assistant.resolve(running, justBought: nil, trials: [pro()], pin: task, now: now)?.tier
        == .trial)
    #expect(assistant.tier == .trial)
    // A question outside the task, and a new task, take the subscription.
    #expect(
      assistant.resolve(running, justBought: nil, trials: [pro()], pin: nil, now: now)?.tier
        == .subscription)
    #expect(assistant.tier == .subscription)
    let next = CredentialPin()
    #expect(
      assistant.resolve(running, justBought: nil, trials: [pro()], pin: next, now: now)?.tier
        == .subscription)
    #expect(next.tier == .subscription)
    // The trial's purchase gone (refunded): the task never moves to the subscription.
    #expect(
      assistant.resolve(
        running, justBought: nil, trials: [pro(revoked: true)], pin: task, now: now) == nil)
    #expect(task.tier == .trial)
  }

  @Test("a task pinned to a tier whose credential is gone gets none")
  func pinnedTierGone() {
    // The subscription lapsed under its task: the trial is there, and is not used.
    #expect(
      AssistantSubscription.select(
        [subscription("lapsed", in: -1)], justBought: nil, trials: [pro()],
        pinned: .subscription, now: now) == nil)
    #expect(
      AssistantSubscription.select(
        [subscription("sub", in: 60)], justBought: nil, trials: [], pinned: .trial, now: now)
        == nil)
    #expect(
      AssistantSubscription.select(
        [subscription("sub", in: 60)], justBought: nil, trials: [pro()], pinned: .subscription,
        now: now) == .init(jws: "sub", tier: .subscription))
  }

  @Test("a purchase just made stands in until StoreKit lists its product, a few minutes at most")
  func purchaseLag() {
    typealias Bought = AssistantSubscription.JustBought<TrialPurchase>
    let bought = Bought(value: pro("fresh"), at: now)
    let lag = AssistantSubscription.purchaseLag
    #expect(AssistantSubscription.standIn(bought, listed: false, now: now) == bought)
    #expect(
      AssistantSubscription.standIn(bought, listed: false, now: now.addingTimeInterval(lag - 1))
        == bought)
    // Too old: refunded, or another Apple Account, and StoreKit never listed it.
    #expect(
      AssistantSubscription.standIn(bought, listed: false, now: now.addingTimeInterval(lag))
        == nil)
    // Listed once, StoreKit alone answers from then, revoked or gone included.
    #expect(AssistantSubscription.standIn(bought, listed: true, now: now) == nil)
    #expect(AssistantSubscription.standIn(Bought?.none, listed: false, now: now) == nil)
    // A clock set back is not a fresh purchase.
    #expect(
      AssistantSubscription.standIn(bought, listed: false, now: now.addingTimeInterval(-1))
        == nil)
    let subscribed = AssistantSubscription.JustBought(
      value: subscription("sub", in: 3600), at: now)
    #expect(
      AssistantSubscription.standIn(subscribed, listed: false, now: now.addingTimeInterval(lag))
        == nil)
  }

  @Test("the trial line goes once the relay said the trial ended, until a subscription answers")
  func trialLine() {
    let assistant = AssistantSubscription(
      productID: "io.test.assistant", app: "sample", trialProductID: "io.test.pro")
    #expect(assistant.showsTrial == false)
    _ = assistant.resolve([], justBought: nil, trials: [pro()], pin: nil, now: now)
    #expect(assistant.showsTrial)
    assistant.relayEndedTrial()
    #expect(assistant.showsTrial == false)
    // The trial's credential is still what is sent, for the relay to say so again.
    #expect(
      assistant.resolve([], justBought: nil, trials: [pro()], pin: nil, now: now)?.tier == .trial)
    #expect(assistant.showsTrial == false)
    _ = assistant.resolve(
      [subscription("sub", in: 60)], justBought: nil, trials: [pro()], pin: nil, now: now)
    #expect(assistant.showsTrial == false)
    _ = assistant.resolve([], justBought: nil, trials: [pro()], pin: nil, now: now)
    #expect(assistant.showsTrial)
  }

  @Test("nothing to show leaves no tier, and pins nothing")
  func nothing() {
    let assistant = AssistantSubscription(
      productID: "io.test.assistant", app: "sample", trialProductID: "io.test.pro")
    let task = CredentialPin()
    _ = assistant.resolve([], justBought: nil, trials: [pro()], pin: nil, now: now)
    #expect(assistant.tier == .trial)
    #expect(assistant.resolve([], justBought: nil, trials: [], pin: task, now: now) == nil)
    #expect(assistant.tier == nil)
    #expect(task.tier == nil)
  }

  @Test("a released pin is set again by the next credential")
  func released() {
    let pin = CredentialPin()
    pin.hold(.trial)
    pin.hold(.subscription)
    #expect(pin.tier == .trial)
    pin.release()
    #expect(pin.tier == nil)
    pin.hold(.subscription)
    #expect(pin.tier == .subscription)
  }
}

@Suite("trial_ended on the wire")
struct TrialEndedWireTests {
  private func response(_ status: Int) -> HTTPURLResponse? {
    HTTPURLResponse(
      url: URL(string: "https://relay.test")!, statusCode: status, httpVersion: nil,
      headerFields: nil)
  }

  @Test func itIsItsOwnCode() {
    #expect(RelayError.Code(rawValue: "trial_ended") == .trialEnded)
    #expect(
      RelayEvent(json: ["type": "error", "code": "trial_ended", "message": "Over."])
        == .error(RelayError(code: .trialEnded, message: "Over.")))
  }

  @Test func a402IsReadAsTheTrialEnding() {
    let event = Data(
      (#"data: {"type":"error","code":"trial_ended","message":"Over."}"# + "\n\n").utf8)
    #expect(throws: RelayError(code: .trialEnded, message: "Over.")) {
      try HTTPRelayTransport.check(response(402), event)
    }
    let json = Data(#"{"error":"trial_ended","message":"Over."}"#.utf8)
    #expect(throws: RelayError(code: .trialEnded, message: "Over.")) {
      try HTTPRelayTransport.check(response(402), json)
    }
  }

  @Test func a429IsAWaitInTheRelaysWordsWhateverItsCode() {
    let message = "Your trial answers two questions at a time. Wait for one to finish."
    for code in ["allowance_exhausted", "harder_exhausted", "refused", "not_a_code"] {
      let event = Data(
        (#"data: {"type":"error","code":""# + code + #"","message":""# + message + #""}"#
          + "\n\n").utf8)
      #expect(throws: RelayError(code: .unavailable, message: message)) {
        try HTTPRelayTransport.check(response(429), event)
      }
      #expect(
        HTTPRelayTransport.received(
          .error(
            RelayError(code: RelayError.Code(rawValue: code) ?? .unavailable, message: message)),
          429) == .error(RelayError(code: .unavailable, message: message)))
    }
    // Under any other status a code stays its own.
    #expect(
      HTTPRelayTransport.received(.error(RelayError(code: .trialEnded, message: "Over.")), 402)
        == .error(RelayError(code: .trialEnded, message: "Over.")))
  }

  @Test func a429TurnIsAskedOnceAndShowsTheRelaysWords() async {
    let message = "Your trial answers two questions at a time. Wait for one to finish."
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [BusyRelay.self]
    let transport = HTTPRelayTransport(
      baseURL: URL(string: "https://busy.test")!, app: "calque",
      session: URLSession(configuration: configuration), credential: { "jws" })
    let session = await AssistantSession(
      configuration: .init(app: "calque", appName: "Calque", instructions: ""),
      transport: transport, tools: ToolTable())
    await MainActor.run {
      session.effort = .harder
      session.send("Hi")
    }
    await answered(session)
    let error = await session.error
    #expect(error == RelayError(code: .unavailable, message: message))
    #expect(BusyRelay.turns == 1)
  }

  @Test func theTaskPinReachesTheCredentialThroughTheHTTPTransport() async {
    let seen = PinSeen()
    let transport = HTTPRelayTransport(
      baseURL: URL(string: "https://relay.test")!, app: "calque",
      credential: {
        seen.record(CredentialScope.pin)
        throw RelayError(code: .noSubscription, message: "None.")
      })
    let request = RelayTurnRequest(
      app: "calque", system: "", tools: [], messages: [], effort: .standard)
    let turnPin = CredentialPin()
    let stream = CredentialScope.$pin.withValue(turnPin) { transport.turn(request) }
    do {
      for try await _ in stream {}
    } catch {}
    let uploadPin = CredentialPin()
    _ = try? await CredentialScope.$pin.withValue(uploadPin) {
      try await transport.upload(image: Data([0]), mimeType: "image/png")
    }
    _ = try? await transport.upload(image: Data([0]), mimeType: "image/png")
    #expect(
      seen.pins.map { $0.map(ObjectIdentifier.init) } == [
        ObjectIdentifier(turnPin), ObjectIdentifier(uploadPin), nil,
      ])
  }
}

/// A relay with two of the trial's questions in flight: every turn is a 429 naming
/// `harder_exhausted`, the one code the session would otherwise ask again on.
private final class BusyRelay: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) private static var count = 0
  private static let lock = NSLock()
  static var turns: Int { lock.withLock { count } }

  override class func canInit(with request: URLRequest) -> Bool {
    request.url?.host == "busy.test"
  }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    // The conversation's skills fetch is refused too, and is not a turn.
    if request.url?.path.hasSuffix("/v1/turn") == true { Self.lock.withLock { Self.count += 1 } }
    let body =
      #"data: {"type":"error","code":"harder_exhausted","message":"Your trial answers two questions at a time. Wait for one to finish."}"#
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 429, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/event-stream"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data((body + "\n\n").utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class PinSeen: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [CredentialPin?] = []
  var pins: [CredentialPin?] { lock.withLock { seen } }
  func record(_ pin: CredentialPin?) { lock.withLock { seen.append(pin) } }
}

/// A relay that answers each turn with the next scripted events, choosing each request's
/// credential as `AssistantSubscription` would from what StoreKit lists at that moment.
private final class TierRelay: RelayTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var script: [[RelayEvent]]
  let assistant = AssistantSubscription(
    productID: "io.test.assistant", app: "calque", trialProductID: "io.test.pro")
  /// The subscriptions and trial purchases StoreKit lists now.
  var subscriptions: [Entitlement] = []
  var trials: [TrialPurchase] = [pro()]
  private(set) var requests: [RelayTurnRequest] = []
  /// The tier of each request, turns and reports, in order.
  private(set) var tiers: [AssistantTier?] = []
  private(set) var pins: [CredentialPin?] = []
  private(set) var reports: [RelayTaskOutcomeReport] = []

  init(_ script: [[RelayEvent]]) { self.script = script }

  private func credential() -> AssistantTier? {
    let pin = CredentialScope.pin
    let listed = lock.withLock { (subscriptions, trials) }
    let tier = assistant.resolve(
      listed.0, justBought: nil, trials: listed.1, pin: pin, now: now)?.tier
    lock.withLock {
      tiers.append(tier)
      pins.append(pin)
    }
    return tier
  }

  func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
    // No credential: refused before anything is sent, as `HTTPRelayTransport` is.
    guard credential() != nil else {
      return AsyncThrowingStream { $0.finish(throwing: RelayError.none) }
    }
    let events: [RelayEvent] = lock.withLock {
      requests.append(request)
      return script.isEmpty ? [] : script.removeFirst()
    }
    return AsyncThrowingStream { continuation in
      for event in events { continuation.yield(event) }
      continuation.finish()
    }
  }

  func reportTaskOutcome(_ report: RelayTaskOutcomeReport) async throws {
    guard credential() != nil else { throw RelayError.none }
    lock.withLock { reports.append(report) }
  }
}

private func answer(_ value: String) -> RelayEvent {
  .message(content: [.object(["type": "text", "text": .string(value)])], stopReason: "end_turn")
}

private func started(_ id: UUID = UUID()) -> RelayEvent {
  .turnStarted(RelayTurnInfo(id: id, taskAttempt: 1))
}

extension RelayError {
  fileprivate static let none = RelayError(code: .noSubscription, message: "None running.")
}

private func trialEnded() -> RelayEvent {
  .error(RelayError(code: .trialEnded, message: "The trial is over."))
}

private let configuration = AssistantConfiguration(
  app: "calque", appName: "Calque", instructions: "Draw.")

@MainActor
private func answered(_ session: AssistantSession) async {
  while session.isWorking { await Task.yield() }
}

@MainActor
@Suite("A task keeps the tier it started under")
struct AssistantTrialSessionTests {
  @Test func aSubscriptionBoughtMidTaskWaitsForTheNextTask() async throws {
    let relay = TierRelay([
      [started(), answer("Drawn.")], [started(), answer("Moved.")], [answer("Hello.")],
      [started(), answer("Drawn again.")],
    ])
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: ToolTable())
    let draw = AssistantTask(type: "calque.draw-from-plan")
    session.send("Draw.", task: draw)
    await answered(session)
    relay.subscriptions = [subscription("sub", in: 3600)]
    // The same task goes on: its turn and its outcome stay on the trial.
    session.send("Move the door.")
    await answered(session)
    #expect(try await session.reportTaskOutcome(.succeeded))
    // A question once the task is closed, and a new task, take the subscription.
    session.send("Hi.")
    await answered(session)
    session.send("Draw another.", task: AssistantTask(type: "calque.draw-from-plan"))
    await answered(session)

    #expect(relay.tiers == [.trial, .trial, .trial, .subscription, .subscription])
    let pins = relay.pins.map { $0.map(ObjectIdentifier.init) }
    #expect(pins[0] != nil && pins[0] == pins[1] && pins[1] == pins[2])
    #expect(pins[3] == nil)
    #expect(pins[4] != nil && pins[4] != pins[0])
    #expect(relay.reports.count == 1)
  }

  @Test func theTrialEndingUnderATaskItStartedEndsTheTask() async {
    let relay = TierRelay([[started(), answer("Drawn.")], [trialEnded()]])
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: ToolTable())
    session.send("Draw.", task: AssistantTask(type: "calque.draw-from-plan"))
    await answered(session)
    relay.subscriptions = [subscription("sub", in: 3600)]
    #expect(session.retryTask(feedback: "Off by 40 mm."))
    await answered(session)

    #expect(relay.requests.count == 2)
    #expect(relay.tiers == [.trial, .trial])
    #expect(session.error?.code == .trialEnded)
    #expect(
      session.task?.phase == .refused(RelayError(code: .trialEnded, message: "The trial is over.")))
    #expect(session.task?.canReport == true)
  }

  @Test func aTaskTheTrialEndedIsReportedOnTheTrialThenClosedForTheNextQuestion() async throws {
    let relay = TierRelay([[started(), answer("Drawn.")], [trialEnded()], [answer("Hello.")]])
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: ToolTable())
    session.send("Draw.", task: AssistantTask(type: "calque.draw-from-plan"))
    await answered(session)
    #expect(session.retryTask(feedback: "Off by 40 mm."))
    await answered(session)
    relay.subscriptions = [subscription("sub", in: 3600)]
    // The outcome goes under the account the relay knows the task by.
    #expect(try await session.reportTaskOutcome(.failed))
    #expect(relay.tiers == [.trial, .trial, .trial])

    let unreported = TierRelay([[started(), answer("Drawn.")], [trialEnded()], [answer("Hi.")]])
    let other = AssistantSession(
      configuration: configuration, transport: unreported, tools: ToolTable())
    other.send("Draw.", task: AssistantTask(type: "calque.draw-from-plan"))
    await answered(other)
    #expect(other.retryTask(feedback: "Off by 40 mm."))
    await answered(other)
    unreported.subscriptions = [subscription("sub", in: 3600)]
    // Unreported, the next question is an ordinary one, on the subscription.
    other.send("Hello?")
    await answered(other)
    #expect(unreported.tiers == [.trial, .trial, .subscription])
    #expect(unreported.requests.last?.task == nil)
    #expect(unreported.pins.last.map { $0 == nil } == true)
    #expect(other.task == nil)
    #expect(other.error == nil)
  }

  @Test func aTaskTheTrialEndedBegunAgainTakesAFreshPin() async throws {
    let relay = TierRelay([
      [started(), answer("Drawn.")], [trialEnded()], [started(), answer("Drawn again.")],
    ])
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: ToolTable())
    let draw = AssistantTask(type: "calque.draw-from-plan")
    session.send("Draw.", task: draw)
    await answered(session)
    #expect(session.retryTask(feedback: "Off by 40 mm."))
    await answered(session)
    relay.subscriptions = [subscription("sub", in: 3600)]
    session.send("Draw.", task: draw)
    await answered(session)

    #expect(relay.tiers == [.trial, .trial, .subscription])
    let pins = relay.pins.map { $0.map(ObjectIdentifier.init) }
    #expect(pins[2] != nil && pins[2] != pins[0])
    #expect(relay.requests.last?.task == draw.ref())
    #expect(session.task?.phase == .answered)
    #expect(session.task?.tracking == .tracked)
  }

  @Test func aTaskWhoseTrialWasRefundedStopsRatherThanMoveToTheSubscription() async throws {
    let relay = TierRelay([[started(), answer("Drawn.")], [answer("Hello.")]])
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: ToolTable())
    session.send("Draw.", task: AssistantTask(type: "calque.draw-from-plan"))
    await answered(session)
    relay.subscriptions = [subscription("sub", in: 3600)]
    relay.trials = [pro(revoked: true)]
    session.send("Move the door.")
    await answered(session)

    #expect(relay.requests.count == 1)
    #expect(session.error?.code == .noSubscription)
    #expect(session.task?.phase == .refused(.none))
    // Its outcome cannot go under another account either.
    await #expect(throws: RelayError.none) { try await session.reportTaskOutcome(.failed) }
    session.send("Hi.")
    await answered(session)
    #expect(relay.tiers == [.trial, nil, nil, .subscription])
    #expect(relay.requests.last?.task == nil)
    #expect(session.task == nil)
  }

  @Test func aTaskWhoseSubscriptionLapsedIsNeverMovedToTheTrial() async {
    let relay = TierRelay([[started(), answer("Drawn.")]])
    relay.subscriptions = [subscription("sub", in: 3600)]
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: ToolTable())
    session.send("Draw.", task: AssistantTask(type: "calque.draw-from-plan"))
    await answered(session)
    relay.subscriptions = []
    session.send("Move the door.")
    await answered(session)

    #expect(relay.tiers == [.subscription, nil])
    #expect(relay.requests.count == 1)
    #expect(session.task?.phase == .refused(.none))
  }

  @Test func theTrialEndingBeforeTheTaskWasTakenLetsASubscriptionCarryIt() async {
    let relay = TierRelay([[trialEnded()], [started(), answer("Drawn.")]])
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: ToolTable())
    let draw = AssistantTask(type: "calque.draw-from-plan")
    session.send("Draw.", task: draw)
    await answered(session)
    #expect(session.error?.code == .trialEnded)
    #expect(session.task?.phase == .interrupted)

    relay.subscriptions = [subscription("sub", in: 3600)]
    session.send("Draw.", task: draw)
    await answered(session)
    #expect(relay.tiers == [.trial, .subscription])
    #expect(session.task?.phase == .answered)
  }

  @Test func trialEndedIsNeitherRetriedNorTakenForTryHarder() async {
    let relay = TierRelay([[trialEnded()], [answer("Must not be asked.")]])
    let session = AssistantSession(
      configuration: configuration, transport: relay, tools: ToolTable())
    session.effort = .harder
    session.send("Hi")
    await answered(session)

    #expect(relay.requests.count == 1)
    #expect(session.error?.code == .trialEnded)
    #expect(session.effort == .harder)
    #expect(session.items.map(\.kind) == [.question("Hi")])
  }
}
