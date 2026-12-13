import Foundation

/// Where the fleet's relay is: `https://assistant.mgcrea.io` (the mgcrea-assistant repo).
public enum AssistantRelay {
  public static let production = URL(string: "https://assistant.mgcrea.io")!

  /// The relay `app` talks to. In a Debug build, the defaults' `<app>.debug.assistantRelay`
  /// points it elsewhere, `http://localhost:18787` for `wrangler dev`.
  public static func url(app: String, defaults: UserDefaults = .standard) -> URL {
    #if DEBUG
      if let override = defaults.string(forKey: "\(app).debug.assistantRelay"),
        let url = URL(string: override), url.scheme != nil
      {
        return url
      }
    #endif
    return production
  }
}

extension HTTPRelayTransport {
  /// The relay `app` talks to (`AssistantRelay.url(app:)`), shown `subscription`'s credential
  /// on every turn.
  public init(app: String, subscription: AssistantSubscription, session: URLSession = .shared) {
    self.init(
      baseURL: AssistantRelay.url(app: app), app: app, session: session,
      credential: { try await subscription.credential() })
  }
}
