import StoreKit
import SwiftUI

/// The subscription offer `AssistantPanel` shows when the relay finds no subscription: the
/// App Store's own sheet, with the price, the terms, the period and Restore.
///
/// Closed only once bought: a purchase cancelled, pending (Ask to Buy) or failed leaves it
/// up, saying so itself. A verified purchase is kept for the next question
/// (`AssistantSubscription.bought(_:)`), which can use it at once.
struct AssistantSubscribeSheet: View {
  let subscription: AssistantSubscription
  let session: AssistantSession
  let dismiss: () -> Void

  var body: some View {
    SubscriptionStoreView(productIDs: [subscription.productID])
      .storeButton(.visible, for: .restorePurchases)
      #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(localized("Cancel"), action: dismiss)
          }
        }
      #else
        // The store view's own: a sheet with no navigation bar draws no toolbar.
        .storeButton(.visible, for: .cancellation)
      #endif
      .onInAppPurchaseCompletion { _, result in
        guard case .success(.success(let verification)) = result,
          case .verified = verification
        else { return }
        subscription.bought(verification)
        session.clearError()
        dismiss()
      }
  }
}
