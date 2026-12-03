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

  #if os(macOS)
    /// Where the links were last drawn, for the pointer to turn into a hand over them.
    @State private var links = LinkFrames()
    @State private var isOverLink = false
  #endif

  public var body: some View {
    let runs = AgentMessage.parse(message)
    let attributed = Self.attributed(runs, task: task, resolver: resolver)
    text(attributed)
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

  /// The message as one `Text`. On the Mac each link is a piece of its own, marked so the
  /// renderer can say where it was drawn, and the pointer is a hand over it, as over a link in a
  /// page: SwiftUI draws a link in `Text` with no cursor of its own and says nowhere where it is.
  @ViewBuilder private func text(_ attributed: AttributedString) -> some View {
    #if os(macOS)
      Self.marked(attributed)
        .textRenderer(LinkFrameRenderer(frames: links))
        .onContinuousHover { phase in
          let over: Bool
          switch phase {
          case .active(let point): over = links.contains(point)
          case .ended: over = false
          }
          if over != isOverLink { isOverLink = over }
        }
        .pointerStyle(isOverLink ? .link : nil)
    #else
      Text(attributed)
    #endif
  }

  #if os(macOS)
    /// `attributed` as a `Text` whose link runs carry `LinkMark`, which only a `Text` modifier
    /// can set.
    static func marked(_ attributed: AttributedString) -> Text {
      attributed.runs.reduce(Text(verbatim: "")) { text, run in
        let piece = Text(AttributedString(attributed[run.range]))
        return text + (run.link == nil ? piece : piece.customAttribute(LinkMark()))
      }
    }
  #endif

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

#if os(macOS)
  import Synchronization

  /// A link's run in a marked message.
  struct LinkMark: TextAttribute {}

  /// The rectangles the links of a message were drawn in, in the text's own coordinates:
  /// written by the renderer as it draws, read by the hover.
  final class LinkFrames: Sendable {
    private let rects = Mutex<[CGRect]>([])

    func set(_ new: [CGRect]) { rects.withLock { $0 = new } }

    func contains(_ point: CGPoint) -> Bool {
      rects.withLock { $0.contains { $0.contains(point) } }
    }
  }

  /// Draws a message as it is, noting where each link went.
  struct LinkFrameRenderer: TextRenderer {
    let frames: LinkFrames

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
      var rects: [CGRect] = []
      for line in layout {
        for run in line {
          if run[LinkMark.self] != nil { rects.append(run.typographicBounds.rect) }
          context.draw(run)
        }
      }
      frames.set(rects)
    }
  }
#endif
