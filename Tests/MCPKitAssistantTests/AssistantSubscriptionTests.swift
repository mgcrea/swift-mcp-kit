import Foundation
import Testing

@testable import MCPKitAssistant

@Suite("Assistant subscription")
struct AssistantSubscriptionTests {
  typealias Entitlement = AssistantSubscription.Entitlement
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  func entitlement(_ jws: String, in seconds: TimeInterval) -> Entitlement {
    Entitlement(jws: jws, expires: now.addingTimeInterval(seconds))
  }

  @Test("the running entitlement that lasts longest is shown")
  func latest() {
    let listed = [
      entitlement("expired", in: -60), entitlement("short", in: 60), entitlement("long", in: 600),
    ]
    #expect(AssistantSubscription.current(listed, justBought: nil, now: now) == "long")
  }

  @Test("a listed entitlement wins over the purchase just made")
  func listedFirst() {
    let current = AssistantSubscription.current(
      [entitlement("listed", in: 60)], justBought: entitlement("bought", in: 600), now: now)
    #expect(current == "listed")
  }

  @Test("the purchase just made stands in until StoreKit lists it")
  func justBought() {
    let current = AssistantSubscription.current(
      [entitlement("expired", in: -1)], justBought: entitlement("bought", in: 60), now: now)
    #expect(current == "bought")
  }

  @Test("nothing running, nothing shown")
  func none() {
    #expect(AssistantSubscription.current([], justBought: nil, now: now) == nil)
    #expect(
      AssistantSubscription.current([], justBought: entitlement("bought", in: -1), now: now) == nil)
  }

  @Test("the Debug token's key is named after the app")
  func debugKey() {
    let subscription = AssistantSubscription(productID: "io.test.assistant", app: "sample")
    #expect(subscription.debugTokenKey == "sample.debug.assistantToken")
  }

  @Test("the relay is production unless a Debug build names another")
  func relay() throws {
    let defaults = try #require(UserDefaults(suiteName: "AssistantSubscriptionTests.relay"))
    defaults.removePersistentDomain(forName: "AssistantSubscriptionTests.relay")
    #expect(AssistantRelay.url(app: "sample", defaults: defaults) == AssistantRelay.production)
    defaults.set("not a url", forKey: "sample.debug.assistantRelay")
    #expect(AssistantRelay.url(app: "sample", defaults: defaults) == AssistantRelay.production)
    defaults.set("http://localhost:18787", forKey: "sample.debug.assistantRelay")
    #if DEBUG
      #expect(
        AssistantRelay.url(app: "sample", defaults: defaults)
          == URL(string: "http://localhost:18787"))
    #else
      #expect(AssistantRelay.url(app: "sample", defaults: defaults) == AssistantRelay.production)
    #endif
    defaults.removePersistentDomain(forName: "AssistantSubscriptionTests.relay")
  }
}
