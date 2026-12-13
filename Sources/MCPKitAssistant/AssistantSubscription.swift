import Foundation
import StoreKit
import os

/// The app's assistant subscription: one auto-renewable product per app, whose App Store
/// signed transaction is the whole account. The relay is shown it on every turn
/// (`credential()`), checks it against Apple's root, and keeps that subscription's allowance
/// for the period. Nobody signs in.
///
/// One per app, kept for its life (a `static let`), so a purchase recorded by `bought(_:)`
/// is there for the next question. Hand it to `HTTPRelayTransport(app:subscription:)` and to
/// `AssistantPanel(session:subscription:privacyPolicy:)`, which offers it when the relay
/// says there is none.
public final class AssistantSubscription: Sendable {
  /// The subscription's product (`io.mgcrea.filiation.assistant.monthly`), one the relay
  /// lists for the app.
  public let productID: String
  /// Where a Debug build looks for a stand-in credential: `<app>.debug.assistantToken`.
  public let debugTokenKey: String

  /// The purchase just made, until `Transaction.currentEntitlements` lists it, which can lag
  /// a purchase by a moment: the first question after buying would otherwise be refused for
  /// want of a subscription.
  private let justBought = OSAllocatedUnfairLock<Entitlement?>(initialState: nil)

  /// - Parameters:
  ///   - app: the app as the relay knows it (`AssistantConfiguration.app`), naming the
  ///     Debug defaults key.
  public init(productID: String, app: String) {
    self.productID = productID
    self.debugTokenKey = "\(app).debug.assistantToken"
  }

  /// Keeps a verified purchase of the subscription for `credential()`. The subscribe sheet
  /// `AssistantPanel` shows calls it; an app with a sheet of its own calls it on a purchase.
  public func bought(_ result: VerificationResult<Transaction>) {
    guard case .verified(let transaction) = result, transaction.productID == productID,
      let expires = transaction.expirationDate
    else { return }
    justBought.withLock { $0 = Entitlement(jws: result.jwsRepresentation, expires: expires) }
  }

  /// The App Store's signed transaction of the subscription running now, which the relay
  /// reads as proof of it. Asked for on every turn, so a renewal is picked up as it happens
  /// and a lapsed subscription shows the panel's Subscribe button.
  ///
  /// In a Debug build, the defaults' `debugTokenKey` stands in for it, for a relay run with
  /// `wrangler dev` and its `DEV_TOKEN`.
  public func credential() async throws -> String {
    #if DEBUG
      if let token = UserDefaults.standard.string(forKey: debugTokenKey), !token.isEmpty {
        return token
      }
    #endif
    // Every entitlement, filtered here: `currentEntitlements(for:)` needs macOS 15.4 and
    // iOS 18.4, above the package's floor.
    var entitlements: [Entitlement] = []
    for await result in Transaction.currentEntitlements {
      guard case .verified(let transaction) = result, transaction.productID == productID,
        transaction.revocationDate == nil, let expires = transaction.expirationDate
      else { continue }
      entitlements.append(Entitlement(jws: result.jwsRepresentation, expires: expires))
    }
    guard
      let jws = Self.current(
        entitlements, justBought: justBought.withLock { $0 }, now: .now)
    else {
      throw RelayError(code: .noSubscription, message: "No \(productID) subscription is running.")
    }
    return jws
  }

  struct Entitlement: Sendable, Equatable {
    var jws: String
    var expires: Date
  }

  /// The running entitlement that lasts longest, or the purchase just made when StoreKit
  /// lists none yet.
  static func current(_ listed: [Entitlement], justBought: Entitlement?, now: Date) -> String? {
    let running = listed.filter { $0.expires > now }.max { $0.expires < $1.expires }
    if let running { return running.jws }
    if let justBought, justBought.expires > now { return justBought.jws }
    return nil
  }
}
