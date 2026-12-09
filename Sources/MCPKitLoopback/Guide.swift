import Foundation

/// Something to ask an agent first, offered by an app's guide (`MCPGuideSheet`): a prompt the
/// person copies into their own agent. The app writes them for its own data, in its language.
public struct MCPStarter: Identifiable, Hashable, Sendable {
  public var id: String
  public var title: String
  /// What comes back, in a line.
  public var detail: String
  /// What is copied: the whole request, naming the app's tools where that helps.
  public var prompt: String
  /// Whether the task changes the app's data, so needs its write switch on.
  public var needsWrites: Bool

  public init(id: String, title: String, detail: String, prompt: String, needsWrites: Bool = false)
  {
    self.id = id
    self.title = title
    self.detail = detail
    self.prompt = prompt
    self.needsWrites = needsWrites
  }
}

/// Whether an agent has reached the server, as a guide says it: the answer to "did my setup
/// work?", which the setup itself cannot give.
///
/// Not a connection (see `MCPActivity`): a request served with the right token is all there is
/// to hear, and one is enough to know the configuration pasted somewhere was right.
public enum MCPConnection: Equatable, Sendable {
  /// Nothing listens, so nothing can be heard.
  case notListening
  /// Listening, and no request served yet.
  case waiting
  /// A request was served. `client` is the name the agent gave of itself, when it gave one.
  case connected(client: String?)

  public init(state: LoopbackListener.State, activity: MCPActivity) {
    guard case .running = state else {
      self = .notListening
      return
    }
    self = activity.lastServed == nil ? .waiting : .connected(client: activity.lastClient)
  }

  public var isConnected: Bool {
    if case .connected = self { return true }
    return false
  }
}
