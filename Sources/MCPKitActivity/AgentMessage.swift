import Foundation

/// A thing of the app an agent's message names, from a `mcp:<kind>/<id>` link.
public struct AgentMention: Hashable, Sendable {
  public let kind: String
  public let id: String
  /// The link's text, as the agent wrote it.
  public let label: String

  public init(kind: String, id: String, label: String) {
    self.kind = kind
    self.id = id
    self.label = label
  }

  /// The mention a link's destination names, when it is one: `mcp:person/3f2a…`.
  public init?(url: URL, label: String) {
    guard url.scheme?.lowercased() == "mcp" else { return nil }
    // `mcp:person/3f2a` has no authority, so the whole of it after the scheme is the path.
    let rest = url.absoluteString.dropFirst("mcp:".count)
    let parts = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
      let id = String(parts[1]).removingPercentEncoding
    else { return nil }
    self.init(kind: String(parts[0]).lowercased(), id: id, label: label)
  }
}

/// An agent's message, as the card draws it (agent activity spec §2): text with bold and
/// italic, things of the app it names, and `https` pages it cites. Everything else Markdown
/// could say (other schemes, images, code, headings, lists) is kept as its plain text.
public enum AgentMessage {

  public struct Emphasis: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let bold = Emphasis(rawValue: 1)
    public static let italic = Emphasis(rawValue: 2)
  }

  public enum Run: Hashable, Sendable {
    case text(String, Emphasis)
    case mention(AgentMention)
    case web(URL, label: String)
  }

  /// The runs a message draws as. Pure, and total: text Markdown cannot parse comes back whole,
  /// as one plain run.
  public static func parse(_ message: String) -> [Run] {
    let options = AttributedString.MarkdownParsingOptions(
      allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
      failurePolicy: .returnPartiallyParsedIfPossible)
    guard let parsed = try? AttributedString(markdown: message, options: options) else {
      return message.isEmpty ? [] : [.text(message, [])]
    }

    var runs: [Run] = []
    for run in parsed.runs {
      let text = String(parsed[run.range].characters)
      guard !text.isEmpty else { continue }
      if let url = run.link {
        if let mention = AgentMention(url: url, label: text) {
          append(.mention(mention), to: &runs)
          continue
        }
        if url.scheme?.lowercased() == "https", url.host() != nil {
          append(.web(url, label: text), to: &runs)
          continue
        }
      }
      var emphasis: Emphasis = []
      if let intent = run.inlinePresentationIntent {
        if intent.contains(.stronglyEmphasized) { emphasis.insert(.bold) }
        if intent.contains(.emphasized) { emphasis.insert(.italic) }
      }
      append(.text(text, emphasis), to: &runs)
    }
    return runs
  }

  /// Adds a run, joining it to the last when both are text drawn alike or both are one link
  /// split across runs (a link's label with a bold word in it).
  private static func append(_ run: Run, to runs: inout [Run]) {
    switch (runs.last, run) {
    case (.text(let previous, let a)?, .text(let next, let b)) where a == b:
      runs[runs.count - 1] = .text(previous + next, a)
    case (.mention(let previous)?, .mention(let next))
    where previous.kind == next.kind && previous.id == next.id:
      runs[runs.count - 1] = .mention(
        AgentMention(kind: next.kind, id: next.id, label: previous.label + next.label))
    case (.web(let previousURL, let previous)?, .web(let url, let next)) where previousURL == url:
      runs[runs.count - 1] = .web(url, label: previous + next)
    default:
      runs.append(run)
    }
  }

  /// The message as plain text, every link reduced to its label: for a row with no room for
  /// links, and for VoiceOver's summary.
  public static func plainText(_ message: String) -> String {
    parse(message).map { run in
      switch run {
      case .text(let text, _): text
      case .mention(let mention): mention.label
      case .web(_, let label): label
      }
    }.joined()
  }
}
