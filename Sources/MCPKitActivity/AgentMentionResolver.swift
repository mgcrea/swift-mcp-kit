import Foundation

/// How a mention is drawn, decided by the app that holds the thing it names.
public enum AgentMentionResolution: Hashable, Sendable {
  /// A link, labelled with the app's own name for the thing.
  case link(String)
  /// Plain text, in the app's words: a living person the tree withholds is "a living person",
  /// whatever label the agent wrote.
  case text(String)
  /// Nothing the app knows: the agent's label, unlinked. An id the agent made up links nowhere.
  case unknown
}

/// The app's side of the links in an agent's messages (agent activity spec §2): which kinds of
/// `mcp:<kind>/<id>` it knows, what each is called, and what a click on one does.
@MainActor
public protocol AgentMentionResolver {
  func resolve(_ mention: AgentMention, in task: AgentTask) -> AgentMentionResolution
  func open(_ mention: AgentMention, in task: AgentTask)
}

/// For an app that links nothing yet: every mention is its label.
public struct NoAgentMentions: AgentMentionResolver {
  public init() {}
  public func resolve(_ mention: AgentMention, in task: AgentTask) -> AgentMentionResolution {
    .unknown
  }
  public func open(_ mention: AgentMention, in task: AgentTask) {}
}
