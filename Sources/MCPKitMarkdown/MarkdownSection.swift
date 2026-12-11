import Foundation

/// A message's Markdown as the transcript lays it out: runs of prose blocks share one
/// selectable surface, code blocks, tables and directives keep their own.
public enum MarkdownSection: Sendable, Equatable {
  case prose([MarkdownBlock])
  case code(String)
  case table(header: [String], alignments: [MarkdownBlock.TableAlignment], rows: [[String]])
  case directive(name: String, attributes: [String: String])

  /// Merges consecutive prose blocks (headings, paragraphs, lists, quotes, rules) into one
  /// selectable surface while keeping code blocks and tables separate.
  public static func group(_ blocks: [MarkdownBlock]) -> [MarkdownSection] {
    var sections: [MarkdownSection] = []
    var prose: [MarkdownBlock] = []

    func flushProse() {
      guard !prose.isEmpty else { return }
      sections.append(.prose(prose))
      prose = []
    }

    for block in blocks {
      switch block {
      case .code(_, let text):
        flushProse()
        sections.append(.code(text))
      case .table(let header, let alignments, let rows):
        flushProse()
        sections.append(.table(header: header, alignments: alignments, rows: rows))
      case .directive(let name, let attributes):
        flushProse()
        sections.append(.directive(name: name, attributes: attributes))
      case .heading, .paragraph, .listItem, .quote, .rule:
        prose.append(block)
      }
    }
    flushProse()
    return sections
  }

  /// The words the section shows, without its markup: what ⌘F in the transcript searches.
  /// For prose it is character for character the string `MarkdownText` lays out (a test in
  /// the app holds the two together), so a match's range is a range of that text view's.
  public var displayedText: String {
    switch self {
    case .prose(let blocks): Self.displayedText(of: blocks)
    case .code(let text): text
    case .table(let header, _, let rows):
      ([header] + rows).map { $0.map(Self.inline).joined(separator: "\t") }
        .joined(separator: "\n")
    case .directive(let name, let attributes):
      Self.directiveTitle(name: name, attributes: attributes)
    }
  }

  static func displayedText(of blocks: [MarkdownBlock]) -> String {
    blocks.map { block -> String in
      switch block {
      case .heading(_, let text), .paragraph(let text), .quote(let text): inline(text)
      case .listItem(let marker, _, let text): (marker ?? "•") + " " + inline(text)
      case .rule: " "
      case .code, .table, .directive: ""
      }
    }
    .joined(separator: "\n")
  }

  /// Inline Markdown's text, as `AttributedString` parses it for display.
  public static func inline(_ text: String) -> String {
    let attributed =
      (try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
    return String(attributed.characters)
  }

  /// A Codex app directive (`::browser-complete{title="…"}`) as the line that app shows for
  /// it: its title or, without one, its name in words.
  public static func directiveTitle(name: String, attributes: [String: String]) -> String {
    if let title = attributes["title"], !title.isEmpty { return title }
    let words = name.split { $0 == "-" || $0 == "_" }.joined(separator: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
  }
}
