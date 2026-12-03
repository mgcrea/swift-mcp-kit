import SwiftUI

/// An agent's message drawn as text, its mentions resolved by the app and its `https` links
/// followed by their host (agent activity spec §2).
///
/// A click on a mention goes to the resolver; a click on a web link to the browser. No other
/// link is ever drawn, so nothing else can be clicked: the message came from an agent that may
/// have read a hostile page.
public struct AgentMessageText: View {
  private let message: String
  private let task: AgentTask
  private let resolver: any AgentMentionResolver

  public init(_ message: String, task: AgentTask, resolver: any AgentMentionResolver) {
    self.message = message
    self.task = task
    self.resolver = resolver
  }

  /// The scheme a mention's link is drawn with, its run's index as the rest: the mention is
  /// read back from the runs rather than from a URL an agent's id would have to be escaped into.
  static let scheme = "x-mcpkit-mention"

  public var body: some View {
    let runs = AgentMessage.parse(message)
    Text(Self.attributed(runs, task: task, resolver: resolver))
      .environment(
        \.openURL,
        OpenURLAction { url in
          guard url.scheme == Self.scheme else {
            // Only an `https` link is drawn besides a mention; `URL` keeps the case the agent
            // wrote the scheme in, which the parser did not hold against it.
            return url.scheme?.lowercased() == "https" ? .systemAction : .discarded
          }
          if let index = Int(url.absoluteString.dropFirst(Self.scheme.count + 1)),
            runs.indices.contains(index), case .mention(let mention) = runs[index]
          {
            resolver.open(mention, in: task)
          }
          return .handled
        })
  }

  static func attributed(
    _ runs: [AgentMessage.Run], task: AgentTask, resolver: any AgentMentionResolver
  ) -> AttributedString {
    var result = AttributedString()
    for (index, run) in runs.enumerated() {
      switch run {
      case .text(let text, let emphasis):
        var piece = AttributedString(text)
        var intent: InlinePresentationIntent = []
        if emphasis.contains(.bold) { intent.insert(.stronglyEmphasized) }
        if emphasis.contains(.italic) { intent.insert(.emphasized) }
        if !intent.isEmpty { piece.inlinePresentationIntent = intent }
        result += piece
      case .mention(let mention):
        switch resolver.resolve(mention, in: task) {
        case .link(let label):
          var piece = AttributedString(label)
          piece.link = URL(string: "\(scheme):\(index)")
          result += piece
        case .text(let label):
          result += AttributedString(label)
        case .unknown:
          result += AttributedString(mention.label)
        }
      case .web(let url, let label):
        var piece = AttributedString(label)
        piece.link = url
        result += piece
        if let host = url.host(), label != host, label != url.absoluteString {
          var suffix = AttributedString(" (\(host))")
          suffix.foregroundColor = .secondary
          result += suffix
        }
      }
    }
    return result
  }

  /// The message in plain words, mentions in the app's: a row's or VoiceOver's.
  static func plain(
    _ message: String, task: AgentTask, resolver: any AgentMentionResolver
  ) -> String {
    String(attributed(AgentMessage.parse(message), task: task, resolver: resolver).characters)
  }
}
