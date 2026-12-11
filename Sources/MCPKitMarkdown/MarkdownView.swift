import SwiftUI

/// A message's Markdown, as an agent writes it, drawn as it streams in.
///
/// The blocks come from `MarkdownBlock.parse`, cheap enough to run again on every delta. On the
/// Mac, runs of prose share one `NSTextView` (`MarkdownProseText`) so a selection crosses
/// paragraphs, and only the blocks that changed are styled again. On iOS each block is a
/// `Text`. Code blocks are the app's (`code`), or `MarkdownCodeBlock`.
///
/// Links go to the environment's `openURL`; `markdownLinkRewrite` changes them first, and
/// `markdownFind` draws a search over the text, each piece keyed `md.<index>`.
public struct MarkdownView<Code: View>: View {
  let text: String
  let code: (_ text: String, _ findKey: String) -> Code

  public init(
    _ text: String, @ViewBuilder code: @escaping (_ text: String, _ findKey: String) -> Code
  ) {
    self.text = text
    self.code = code
  }

  public var body: some View {
    let sections = MarkdownSection.group(MarkdownBlock.parse(text))
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
        switch section {
        case .prose(let blocks):
          MarkdownProse(blocks: blocks, findKey: "md.\(index)")
        case .code(let text):
          code(text, "md.\(index)")
        case .table(let header, let alignments, let rows):
          MarkdownTableView(header: header, alignments: alignments, rows: rows)
        case .directive(let name, let attributes):
          MarkdownDirectiveView(name: name, attributes: attributes)
        }
      }
    }
    .textSelection(.enabled)
  }
}

extension MarkdownView where Code == MarkdownCodeBlock {
  public init(_ text: String) {
    self.init(text) { text, _ in MarkdownCodeBlock(text: text) }
  }
}

/// Fenced code, monospaced, scrolling past 240 points.
public struct MarkdownCodeBlock: View {
  let text: String

  public init(text: String) { self.text = text }

  public var body: some View {
    ScrollView([.vertical, .horizontal]) {
      Text(text)
        .font(.callout.monospaced())
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }
    .frame(maxHeight: 240)
    .fixedSize(horizontal: false, vertical: true)
    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
  }
}

/// A run of prose blocks: one text view on the Mac, a `Text` per block on iOS.
struct MarkdownProse: View {
  let blocks: [MarkdownBlock]
  let findKey: String

  var body: some View {
    #if os(macOS)
      MarkdownProseText(blocks: blocks, findKey: findKey)
    #else
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
          MarkdownBlockText(block: block)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    #endif
  }
}

#if !os(macOS)
  /// One prose block as SwiftUI draws it.
  struct MarkdownBlockText: View {
    let block: MarkdownBlock
    @Environment(\.markdownLinkRewrite) private var linkRewrite

    var body: some View {
      switch block {
      case .heading(let level, let text):
        Text(inline(text)).font(level <= 2 ? .title3.bold() : .headline)
      case .paragraph(let text):
        Text(inline(text))
      case .listItem(let marker, let indent, let text):
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(marker ?? "•").foregroundStyle(.secondary)
          Text(inline(text))
        }
        .padding(.leading, CGFloat(indent) * 12)
      case .quote(let text):
        Text(inline(text))
          .foregroundStyle(.secondary)
          .padding(.leading, 10)
          .overlay(alignment: .leading) { Rectangle().fill(.secondary).frame(width: 2) }
      case .rule:
        Divider()
      case .code, .table, .directive:
        EmptyView()
      }
    }

    private func inline(_ text: String) -> AttributedString {
      let attributed = MarkdownInline.parse(text)
      return linkRewrite?.rewrite(attributed) ?? attributed
    }
  }
#endif

/// Inline Markdown, line breaks kept as the model wrote them.
enum MarkdownInline {
  static func parse(_ text: String, isBold: Bool = false) -> AttributedString {
    var attributed =
      (try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
    if isBold {
      for run in attributed.runs {
        attributed[run.range].inlinePresentationIntent =
          (run.inlinePresentationIntent ?? []).union(.stronglyEmphasized)
      }
    }
    return attributed
  }
}

/// A Codex app directive (`::browser-complete{title="…"}`) as the quiet line that app shows
/// for it, its title or, without one, its name in words.
struct MarkdownDirectiveView: View {
  let name: String
  let attributes: [String: String]

  var body: some View {
    Label {
      Text(MarkdownSection.directiveTitle(name: name, attributes: attributes))
    } icon: {
      Image(systemName: name == "browser-complete" ? "cursorarrow.click.2" : "sparkle")
    }
    .font(.callout)
    .foregroundStyle(.secondary)
  }
}

struct MarkdownTableView: View {
  let header: [String]
  let alignments: [MarkdownBlock.TableAlignment]
  let rows: [[String]]

  var body: some View {
    ScrollView(.horizontal) {
      Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
        tableRow(header, isHeader: true)
        Divider().gridCellUnsizedAxes(.horizontal)
        ForEach(rows.indices, id: \.self) { index in
          tableRow(rows[index])
        }
      }
    }
  }

  private func tableRow(_ cells: [String], isHeader: Bool = false) -> some View {
    GridRow(alignment: .top) {
      ForEach(cells.indices, id: \.self) { index in
        let alignment = index < alignments.count ? alignments[index] : .leading
        MarkdownInlineText(
          text: MarkdownInline.parse(cells[index], isBold: isHeader), textAlignment: alignment
        )
        .gridColumnAlignment(
          alignment == .center ? .center : alignment == .trailing ? .trailing : .leading
        )
        .accessibilityAddTraits(isHeader ? .isHeader : [])
      }
    }
  }
}

/// A `Text`, or on the Mac a `MarkdownLinkText` when it holds a link, for the pointing hand.
struct MarkdownInlineText: View {
  let text: AttributedString
  var textAlignment: MarkdownBlock.TableAlignment = .leading
  @Environment(\.markdownLinkRewrite) private var linkRewrite

  var body: some View {
    let text = linkRewrite?.rewrite(text) ?? text
    #if os(macOS)
      if MarkdownLinkText.holdsLink(text) {
        MarkdownLinkText(text: text, textAlignment: textAlignment)
          .alignmentGuide(.firstTextBaseline) { _ in MarkdownLinkText.firstBaseline }
      } else {
        plain(text)
      }
    #else
      plain(text)
    #endif
  }

  private func plain(_ text: AttributedString) -> some View {
    Text(text)
      .multilineTextAlignment(
        textAlignment == .center ? .center : textAlignment == .trailing ? .trailing : .leading)
  }
}
