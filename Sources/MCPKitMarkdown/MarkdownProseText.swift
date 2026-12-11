#if os(macOS)
  import AppKit
  import SwiftUI

  /// A contiguous run of prose Markdown blocks (headings, paragraphs, lists, quotes, rules)
  /// rendered in one `NSTextView`, so drag selection crosses block boundaries while keeping
  /// inline styling and clickable links.
  public struct MarkdownProseText: NSViewRepresentable {
    let blocks: [MarkdownBlock]
    /// What this text is to the environment's `markdownFind`, to draw its matches; nil where
    /// nothing searches it.
    var findKey: String? = nil
    @Environment(\.markdownLinkRewrite) private var linkRewrite
    @Environment(\.markdownFind) private var find

    public init(blocks: [MarkdownBlock], findKey: String? = nil) {
      self.blocks = blocks
      self.findKey = findKey
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> MarkdownNSTextView {
      let view = MarkdownNSTextView(usingTextLayoutManager: false)
      MarkdownLinkText.configureTextView(view, delegate: context.coordinator)
      return view
    }

    public func updateNSView(_ view: MarkdownNSTextView, context: Context) {
      context.coordinator.openURL = context.environment.openURL
      let key = RenderKey(blocks: blocks, linkRewrite: linkRewrite)
      if context.coordinator.lastKey != key {
        if context.coordinator.lastKey?.linkRewrite != key.linkRewrite {
          context.coordinator.rendered = []
        }
        context.coordinator.lastKey = key
        let (string, unchanged) = Self.attributedString(
          for: blocks, linkRewrite: linkRewrite, reusing: &context.coordinator.rendered)
        if let storage = view.textStorage {
          Self.updateStorage(storage, in: view, with: string, unchanged: unchanged)
        }
        context.coordinator.textChanged()
        // A rewrite of the storage drops the temporary attributes past where it starts.
        context.coordinator.findWasWiped()
      }
      context.coordinator.drawFind(
        findKey.flatMap { key in find?.ranges(view.string, key) },
        colors: find?.colors ?? .standard, in: view)
    }

    public func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MarkdownNSTextView, context: Context
    )
      -> CGSize?
    {
      let containsRule = blocks.contains { if case .rule = $0 { true } else { false } }
      return context.coordinator.size(
        proposal: proposal, in: nsView, fillProposedWidth: containsRule)
    }

    /// Replaces only the differing suffix of `storage` so streaming updates do not invalidate
    /// earlier paragraphs or clear an active text selection. `unchanged` is how many UTF-16
    /// units at the start are known to be the same, text and attributes, so not compared again.
    static func updateStorage(
      _ storage: NSTextStorage, in textView: NSTextView, with target: NSAttributedString,
      unchanged: Int = 0
    ) {
      let current = storage.string as NSString
      let next = target.string as NSString
      let minLength = min(current.length, next.length)
      var commonChars = min(unchanged, minLength)
      while commonChars < minLength,
        current.character(at: commonChars) == next.character(at: commonChars)
      {
        commonChars += 1
      }

      var prefix = min(unchanged, minLength)
      while prefix < commonChars {
        var curRange = NSRange()
        var nxtRange = NSRange()
        let curAttrs = storage.attributes(at: prefix, effectiveRange: &curRange)
        let nxtAttrs = target.attributes(at: prefix, effectiveRange: &nxtRange)
        let stepEnd = min(commonChars, min(NSMaxRange(curRange), NSMaxRange(nxtRange)))
        guard stepEnd > prefix, NSDictionary(dictionary: curAttrs).isEqual(to: nxtAttrs) else {
          break
        }
        prefix = stepEnd
      }
      guard prefix < current.length || prefix < next.length else { return }

      let savedRanges = textView.selectedRanges
      let restoredRanges =
        savedRanges.contains { $0.rangeValue.length > 0 }
        ? remapSelection(savedRanges, from: current, to: next, after: commonChars)
        : nil

      let replaceRange = NSRange(location: prefix, length: current.length - prefix)
      let tail = target.attributedSubstring(
        from: NSRange(location: prefix, length: next.length - prefix))
      storage.beginEditing()
      storage.replaceCharacters(in: replaceRange, with: tail)
      storage.endEditing()

      if let restoredRanges, textView.selectedRanges != restoredRanges {
        textView.selectedRanges = restoredRanges
      }
    }

    private static func remapSelection(
      _ ranges: [NSValue], from current: NSString, to next: NSString, after prefix: Int
    ) -> [NSValue] {
      guard ranges.contains(where: { NSMaxRange($0.rangeValue) > prefix }) else { return ranges }

      // Markdown can remove delimiters inside the changed tail while leaving selected words
      // intact. Diff the displayed UTF-16 text, independently of its attributes.
      let oldTail = (prefix..<current.length).map { current.character(at: $0) }
      let newTail = (prefix..<next.length).map { next.character(at: $0) }
      let changes = newTail.difference(from: oldTail)

      func mapOffset(_ offset: Int, includingInsertionAtBoundary: Bool) -> Int {
        guard offset >= prefix else { return offset }
        let original = offset - prefix
        var mapped = original
        for removal in changes.removals {
          if case .remove(let index, _, _) = removal, index < original { mapped -= 1 }
        }
        for insertion in changes.insertions {
          if case .insert(let index, _, _) = insertion,
            index < mapped || (index == mapped && includingInsertionAtBoundary)
          {
            mapped += 1
          }
        }
        return min(prefix + mapped, next.length)
      }

      return ranges.map { value in
        let range = value.rangeValue
        // Keep inserted text immediately outside either edge out of the selection.
        let start = mapOffset(range.location, includingInsertionAtBoundary: true)
        let end = mapOffset(NSMaxRange(range), includingInsertionAtBoundary: false)
        return NSValue(range: NSRange(location: start, length: max(0, end - start)))
      }
    }

    static func attributedString(
      for blocks: [MarkdownBlock], linkRewrite: MarkdownLinkRewrite? = nil
    ) -> NSAttributedString {
      var rendered: [RenderedBlock] = []
      return attributedString(for: blocks, linkRewrite: linkRewrite, reusing: &rendered).string
    }

    /// One block as last rendered, where it stood: its spacing depends on being first or last.
    struct RenderedBlock {
      let block: MarkdownBlock
      let isFirst: Bool
      let isLast: Bool
      let string: NSAttributedString
    }

    /// The blocks' text, taking each block unchanged since `rendered` from there, and how many
    /// UTF-16 units at its start are the leading blocks taken so. A streaming reply grows at its
    /// end, so an update styles its last block or two, not all of them: `AttributedString(
    /// markdown:)` on every block was most of an update's cost (784 µs against 46 at 5 KB).
    static func attributedString(
      for blocks: [MarkdownBlock], linkRewrite: MarkdownLinkRewrite?,
      reusing rendered: inout [RenderedBlock]
    ) -> (string: NSAttributedString, unchanged: Int) {
      let result = NSMutableAttributedString()
      var unchanged = 0
      var leading = true
      let lastIndex = blocks.count - 1
      var next: [RenderedBlock] = []
      next.reserveCapacity(blocks.count)
      for (index, block) in blocks.enumerated() {
        let isFirst = index == 0
        let isLast = index == lastIndex
        if !isFirst {
          result.append(NSAttributedString(string: "\n"))
        }
        let string: NSAttributedString
        if index < rendered.count, rendered[index].isFirst == isFirst,
          rendered[index].isLast == isLast, rendered[index].block == block
        {
          string = rendered[index].string
        } else {
          string = render(block, isFirst: isFirst, isLast: isLast, linkRewrite: linkRewrite)
          leading = false
        }
        result.append(string)
        if leading { unchanged = result.length }
        next.append(RenderedBlock(block: block, isFirst: isFirst, isLast: isLast, string: string))
      }
      rendered = next
      return (result, unchanged)
    }

    private static func render(
      _ block: MarkdownBlock, isFirst: Bool, isLast: Bool, linkRewrite: MarkdownLinkRewrite?
    ) -> NSAttributedString {
      let result = NSMutableAttributedString()
      switch block {
      case .heading(let level, let text):
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacingBefore = isFirst ? 0 : 4
        paragraph.paragraphSpacing = isLast ? 0 : 8
        let font = headingFont(level: level)
        let inline = parseInline(text, linkRewrite: linkRewrite)
        result.append(
          MarkdownLinkText.styled(
            inline, color: .labelColor, baseFont: font, paragraphStyle: paragraph))

      case .paragraph(let text):
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = isLast ? 0 : 8
        let inline = parseInline(text, linkRewrite: linkRewrite)
        result.append(
          MarkdownLinkText.styled(inline, color: .labelColor, paragraphStyle: paragraph))

      case .listItem(let marker, let indent, let text):
        let markerText = marker ?? "•"
        let baseFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let markerFont: NSFont =
          marker != nil
          ? .monospacedDigitSystemFont(ofSize: baseFont.pointSize, weight: .regular)
          : baseFont
        let markerPrefix = NSMutableAttributedString(
          string: markerText,
          attributes: [.font: markerFont, .foregroundColor: NSColor.secondaryLabelColor])
        // A regular ASCII space keeps clipboard copy clean; kerning widens it to 6pt.
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: baseFont]).width
        let gapKern = max(0, 6 - spaceWidth)
        let spacer = NSAttributedString(
          string: " ",
          attributes: [
            .font: baseFont, .foregroundColor: NSColor.secondaryLabelColor, .kern: gapKern,
          ]
        )
        markerPrefix.append(spacer)

        let prefixWidth = ceil(markerPrefix.size().width)
        let baseIndent = CGFloat(indent) * 18
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = baseIndent
        paragraph.headIndent = baseIndent + prefixWidth
        paragraph.paragraphSpacing = isLast ? 0 : 8
        markerPrefix.addAttribute(
          .paragraphStyle, value: paragraph,
          range: NSRange(location: 0, length: markerPrefix.length))

        let inline = parseInline(text, linkRewrite: linkRewrite)
        result.append(markerPrefix)
        result.append(
          MarkdownLinkText.styled(inline, color: .labelColor, paragraphStyle: paragraph))

      case .quote(let text):
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = 10
        paragraph.headIndent = 10
        paragraph.paragraphSpacing = isLast ? 0 : 8
        let inline = parseInline(text, linkRewrite: linkRewrite)
        let styled = NSMutableAttributedString(
          attributedString: MarkdownLinkText.styled(
            inline, color: .secondaryLabelColor, paragraphStyle: paragraph))
        styled.addAttribute(
          .markdownQuote, value: true, range: NSRange(location: 0, length: styled.length))
        result.append(styled)

      case .rule:
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 1
        paragraph.maximumLineHeight = 1
        paragraph.paragraphSpacing = isLast ? 0 : 8
        let rule = NSAttributedString(
          string: " ",
          attributes: [
            .font: NSFont.systemFont(ofSize: 1),
            .foregroundColor: NSColor.clear,
            .paragraphStyle: paragraph,
            .markdownRule: true,
          ])
        result.append(rule)

      case .code, .table, .directive:
        break
      }
      return result
    }

    private static func headingFont(level: Int) -> NSFont {
      let style: NSFont.TextStyle =
        level == 1 ? .title2 : level == 2 ? .title3 : .headline
      let preferred = NSFont.preferredFont(forTextStyle: style)
      return NSFontManager.shared.convert(preferred, toHaveTrait: .boldFontMask)
    }

    private static func parseInline(_ text: String, linkRewrite: MarkdownLinkRewrite?)
      -> AttributedString
    {
      let attributed =
        (try? AttributedString(
          markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(text)
      return linkRewrite?.rewrite(attributed) ?? attributed
    }

    fileprivate struct RenderKey: Equatable {
      let blocks: [MarkdownBlock]
      let linkRewrite: MarkdownLinkRewrite?
    }

    public final class Coordinator: MarkdownLinkText.Coordinator {
      fileprivate var lastKey: RenderKey?
      /// The blocks as last rendered, so an update styles only those that changed.
      var rendered: [RenderedBlock] = []
      /// The find matches drawn now, to leave the layout alone when they did not change.
      private var drawnFind: [NSRange] = []
      private var drawnCurrent: NSRange?

      /// The transcript's find matches in this text, as temporary attributes: nothing changes
      /// in the text, its selection or its size.
      func findWasWiped() {
        drawnFind = []
        drawnCurrent = nil
      }

      func drawFind(
        _ found: MarkdownFind.Matches?, colors: MarkdownFind.Colors, in view: NSTextView
      ) {
        let all = found?.all ?? []
        let current = found?.current
        guard all != drawnFind || current != drawnCurrent,
          let layoutManager = view.layoutManager
        else { return }
        let length = view.textStorage?.length ?? 0
        layoutManager.removeTemporaryAttribute(
          .backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
        for range in all where NSMaxRange(range) <= length {
          layoutManager.addTemporaryAttribute(
            .backgroundColor, value: range == current ? colors.current : colors.match,
            forCharacterRange: range)
        }
        drawnFind = all
        drawnCurrent = current
      }
    }
  }

  extension NSAttributedString.Key {
    fileprivate static let markdownQuote = NSAttributedString.Key("MCPKitMarkdownQuote")
    fileprivate static let markdownRule = NSAttributedString.Key("MCPKitMarkdownRule")
  }

  /// Draws block decorations (blockquote vertical bars and horizontal rules) alongside the
  /// text inside a unified prose `NSTextView`.
  public final class MarkdownNSTextView: NSTextView {
    public override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let storage = textStorage, let layout = layoutManager, let container = textContainer
      else {
        return
      }
      let fullRange = NSRange(location: 0, length: storage.length)
      guard fullRange.length > 0 else { return }
      let origin = textContainerOrigin

      storage.enumerateAttribute(.markdownQuote, in: fullRange) { value, range, _ in
        guard value != nil else { return }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return }
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = CGFloat.leastNormalMagnitude
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, usedRect, _, _, _ in
          minY = min(minY, usedRect.minY)
          maxY = max(maxY, usedRect.maxY)
        }
        guard minY < maxY else { return }
        let bar = NSRect(x: origin.x, y: origin.y + minY, width: 3, height: maxY - minY)
        guard dirtyRect.intersects(bar) else { return }
        NSColor.tertiaryLabelColor.setFill()
        bar.fill()
      }

      storage.enumerateAttribute(.markdownRule, in: fullRange) { value, range, _ in
        guard value != nil else { return }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return }
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let line = NSRect(
          x: origin.x, y: origin.y + floor(used.midY), width: container.containerSize.width,
          height: 1
        )
        guard dirtyRect.intersects(line) else { return }
        NSColor.separatorColor.setFill()
        line.fill()
      }
    }
  }
#endif
