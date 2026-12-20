import Foundation
import StoreKit
import os

/// What the relay is shown a turn under: the app's assistant subscription, or the one-off
/// trial a purchase of the app's own (Calque Pro) opens.
public enum AssistantTier: String, Sendable, Equatable {
  /// The auto-renewable assistant subscription: its allowance, renewed each period.
  case subscription
  /// The relay's trial for the owner of `AssistantSubscription.trialProductID`: a week from
  /// its first use and a fixed number of units, the standard model only, once. The relay
  /// answers `trial_ended` when either runs out.
  case trial
}

/// The app's assistant subscription: one auto-renewable product per app, whose App Store
/// signed transaction is the whole account. The relay is shown it on every turn
/// (`credential()`), checks it against Apple's root, and keeps that subscription's allowance
/// for the period. Nobody signs in.
///
/// An app may also name a one-time purchase of its own (`trialProductID`), whose buyer the
/// relay gives a trial of the assistant when the app opted in there. A running subscription
/// always wins over it.
///
/// One per app, kept for its life (a `static let`), so a purchase recorded by `bought(_:)`
/// is there for the next question. Hand it to `HTTPRelayTransport(app:subscription:)` and to
/// `AssistantPanel(session:subscription:privacyPolicy:)`, which offers it when the relay
/// says there is none.
public final class AssistantSubscription: Sendable {
  /// The subscription's product (`io.mgcrea.filiation.assistant.monthly`), one the relay
  /// lists for the app.
  public let productID: String
  /// The one-time purchase whose buyer the relay gives a trial (`io.mgcrea.Calque.pro`,
  /// compared exactly, case included), or nil: no trial, and the kit behaves as it did
  /// before trials existed.
  public let trialProductID: String?
  /// Where a Debug build looks for a stand-in credential: `<app>.debug.assistantToken`.
  public let debugTokenKey: String

  /// The purchases just made, until `Transaction.currentEntitlements` lists them, which can
  /// lag a purchase by a moment: the first question after buying would otherwise be refused
  /// for want of a subscription.
  private let justBought = OSAllocatedUnfairLock<Bought>(initialState: Bought())
  /// The tier of the last credential handed out, and whether the relay said the trial ended.
  private let state = OSAllocatedUnfairLock<State>(initialState: State())

  private struct Bought {
    var subscription: JustBought<Entitlement>?
    var trial: JustBought<TrialPurchase>?
  }

  private struct State {
    var tier: AssistantTier?
    /// The relay answered `trial_ended` in this process, since a subscription last answered.
    var trialEnded = false
  }

  /// How long a purchase just made stands in for StoreKit's list at most. The lag is a
  /// moment; past it, a purchase StoreKit still does not list was refunded, or belongs to an
  /// Apple Account no longer signed in, and its signed transaction would still pass the
  /// relay.
  static let purchaseLag: TimeInterval = 5 * 60

  /// - Parameters:
  ///   - app: the app as the relay knows it (`AssistantConfiguration.app`), naming the
  ///     Debug defaults key.
  ///   - trialProductID: the app's one-time purchase whose buyer the relay gives a trial of
  ///     the assistant, when the app opted in on the relay. Only the buyer's own purchase
  ///     counts: a Family Sharing copy, or a refunded one, never opens it.
  public init(productID: String, app: String, trialProductID: String? = nil) {
    self.productID = productID
    self.trialProductID = trialProductID
    self.debugTokenKey = "\(app).debug.assistantToken"
  }

  /// The tier of the last credential handed out, nil before the first or when there was
  /// none: what the panel reads to say the assistant runs on its trial. A Debug token has no
  /// tier.
  public var tier: AssistantTier? { state.withLock { $0.tier } }

  /// Whether the panel says the assistant runs on its trial: the last credential was the
  /// trial's, and the relay has not said it ended. The trial's credential is still sent
  /// then, so the relay's `trial_ended` keeps showing the ended card with Subscribe.
  var showsTrial: Bool { state.withLock { $0.tier == .trial && !$0.trialEnded } }

  /// The relay answered `trial_ended`: the trial line goes, until a subscription answers.
  func relayEndedTrial() {
    state.withLock { $0.trialEnded = true }
  }

  /// Keeps a verified purchase of the subscription, or of the trial's product, for
  /// `credential()`. The subscribe sheet `AssistantPanel` shows calls it; an app with a sheet
  /// of its own calls it on a purchase, and may call it on a purchase of `trialProductID`
  /// so the trial opens at once.
  ///
  /// Kept only until StoreKit lists the product, and for `purchaseLag` at most.
  public func bought(_ result: VerificationResult<Transaction>) {
    guard case .verified(let transaction) = result else { return }
    if transaction.productID == productID, let expires = transaction.expirationDate {
      let entitlement = Entitlement(jws: result.jwsRepresentation, expires: expires)
      justBought.withLock { $0.subscription = JustBought(value: entitlement, at: .now) }
    } else if let trialProductID, transaction.productID == trialProductID {
      let purchase = TrialPurchase(
        jws: result.jwsRepresentation, purchased: transaction.ownershipType == .purchased,
        revoked: transaction.revocationDate != nil)
      justBought.withLock { $0.trial = JustBought(value: purchase, at: .now) }
    }
  }

  /// The App Store's signed transaction the relay reads as proof: the subscription running
  /// now, or else the buyer's own purchase of `trialProductID` for the trial. Asked for on
  /// every turn, so a renewal is picked up as it happens and a lapsed subscription shows the
  /// panel's Subscribe button.
  ///
  /// Inside a task's requests (`AssistantSession` says which task), the tier the task
  /// started under holds for as long as the session works on it: a trial task goes on with
  /// the trial's credential after a subscription is bought, so its turns and its outcome
  /// reach the relay under one account. When that tier's credential is gone (the trial's
  /// purchase refunded, the subscription lapsed), it throws `no_subscription` rather than
  /// show another account, which does not know the task. A new task, or an ordinary
  /// question, takes whatever there is now.
  ///
  /// In a Debug build, the defaults' `debugTokenKey` stands in for it, for a relay run with
  /// `wrangler dev` and its `DEV_TOKEN`.
  public func credential() async throws -> String {
    #if DEBUG
      if let token = UserDefaults.standard.string(forKey: debugTokenKey), !token.isEmpty {
        state.withLock { $0.tier = nil }
        return token
      }
    #endif
    // Every entitlement, filtered here: `currentEntitlements(for:)` needs macOS 15.4 and
    // iOS 18.4, above the package's floor.
    var subscriptions: [Entitlement] = []
    var trials: [TrialPurchase] = []
    var listedSubscription = false
    var listedTrial = false
    for await result in Transaction.currentEntitlements {
      // Listed at all, even unverified: StoreKit has the purchase, and is the only source
      // from now on.
      let listed = result.unsafePayloadValue.productID
      if listed == productID { listedSubscription = true }
      if listed == trialProductID { listedTrial = true }
      guard case .verified(let transaction) = result else { continue }
      if transaction.productID == productID {
        guard transaction.revocationDate == nil, let expires = transaction.expirationDate
        else { continue }
        subscriptions.append(Entitlement(jws: result.jwsRepresentation, expires: expires))
      } else if let trialProductID, transaction.productID == trialProductID {
        trials.append(
          TrialPurchase(
            jws: result.jwsRepresentation, purchased: transaction.ownershipType == .purchased,
            revoked: transaction.revocationDate != nil))
      }
    }
    let now = Date.now
    let (subscriptionListed, trialListed) = (listedSubscription, listedTrial)
    let bought = justBought.withLock { bought in
      bought.subscription = Self.standIn(bought.subscription, listed: subscriptionListed, now: now)
      bought.trial = Self.standIn(bought.trial, listed: trialListed, now: now)
      return bought
    }
    if let trial = bought.trial { trials.append(trial.value) }
    guard
      let chosen = resolve(
        subscriptions, justBought: bought.subscription?.value, trials: trials,
        pin: CredentialScope.pin, now: now)
    else {
      throw RelayError(code: .noSubscription, message: "No \(productID) subscription is running.")
    }
    return chosen.jws
  }

  /// A purchase just made, and when.
  struct JustBought<Value: Sendable & Equatable>: Sendable, Equatable {
    var value: Value
    var at: Date
  }

  /// The purchase just made while it may still stand in for StoreKit's list: until StoreKit
  /// lists its product once, and for `purchaseLag` at most. Nil drops it for good.
  static func standIn<Value>(_ bought: JustBought<Value>?, listed: Bool, now: Date)
    -> JustBought<Value>?
  {
    guard let bought, !listed else { return nil }
    let age = now.timeIntervalSince(bought.at)
    return age >= 0 && age < purchaseLag ? bought : nil
  }

  struct Entitlement: Sendable, Equatable {
    var jws: String
    var expires: Date
  }

  /// A purchase of the trial's product, as StoreKit lists it.
  struct TrialPurchase: Sendable, Equatable {
    var jws: String
    /// Bought by this Apple Account, not shared with it by Family Sharing.
    var purchased: Bool
    var revoked: Bool
  }

  struct Credential: Sendable, Equatable {
    var jws: String
    var tier: AssistantTier
  }

  /// The running entitlement that lasts longest, or the purchase just made when StoreKit
  /// lists none yet.
  static func current(_ listed: [Entitlement], justBought: Entitlement?, now: Date) -> String? {
    let running = listed.filter { $0.expires > now }.max { $0.expires < $1.expires }
    if let running { return running.jws }
    if let justBought, justBought.expires > now { return justBought.jws }
    return nil
  }

  /// The trial's credential: the buyer's own purchase, never a Family Sharing copy or a
  /// refunded one, which the relay refuses too.
  static func trial(_ purchases: [TrialPurchase]) -> String? {
    purchases.first { $0.purchased && !$0.revoked }?.jws
  }

  /// The credential to show, with no StoreKit in it. A running subscription wins, then the
  /// trial. Inside a task `pinned` to a tier, that tier's credential or none: a task never
  /// moves to another of the relay's subscribers.
  static func select(
    _ subscriptions: [Entitlement], justBought: Entitlement?, trials: [TrialPurchase],
    pinned: AssistantTier?, now: Date
  ) -> Credential? {
    let subscription = current(subscriptions, justBought: justBought, now: now).map {
      Credential(jws: $0, tier: .subscription)
    }
    let trial = trial(trials).map { Credential(jws: $0, tier: .trial) }
    switch pinned {
    case .subscription: return subscription
    case .trial: return trial
    case nil: return subscription ?? trial
    }
  }

  /// `select` inside a task's requests: the tier the task's first credential set (`pin`),
  /// and the tier handed out, for `tier`.
  func resolve(
    _ subscriptions: [Entitlement], justBought: Entitlement?, trials: [TrialPurchase],
    pin: CredentialPin?, now: Date
  ) -> Credential? {
    let chosen = Self.select(
      subscriptions, justBought: justBought, trials: trials, pinned: pin?.tier, now: now)
    state.withLock { state in
      state.tier = chosen?.tier
      if chosen?.tier == .subscription { state.trialEnded = false }
    }
    if let chosen { pin?.hold(chosen.tier) }
    return chosen
  }
}

/// The tier a task's requests keep: set by the task's first credential, and held by the
/// session for as long as that task is its own, so a subscription bought halfway leaves the
/// task's later turns and its outcome on the account the relay started it under.
final class CredentialPin: Sendable {
  private let value = OSAllocatedUnfairLock<AssistantTier?>(initialState: nil)

  var tier: AssistantTier? { value.withLock { $0 } }

  /// Keeps `tier` unless one is held already.
  func hold(_ tier: AssistantTier) {
    value.withLock { if $0 == nil { $0 = tier } }
  }

  /// Forgets the tier, so the next credential sets it again: when the relay refused the
  /// task's first turn, before it accounted for the task under any account.
  func release() {
    value.withLock { $0 = nil }
  }
}

/// The pin of the task a request works toward, which `AssistantSession` sets around a task's
/// turns, pictures and outcome, for `AssistantSubscription.credential()` asked for inside
/// them. A task-local rather than a parameter: the transport asks for the credential through
/// a closure that knows nothing of turns, and an unstructured task the transport starts for
/// a turn's stream inherits it.
enum CredentialScope {
  @TaskLocal static var pin: CredentialPin?
}
