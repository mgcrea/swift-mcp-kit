#if os(macOS)
  import AppKit
  import SwiftUI

  /// Inline Markdown that holds a link, in a text view: AppKit shows the pointing hand over a
  /// link, which SwiftUI's `Text` does not on the Mac. A click goes to the environment's
  /// `openURL`, so an app takes the links it knows (a file, a person) there.
  public struct MarkdownLinkText: NSViewRepresentable {
    let text: AttributedString
    var isSecondary = false
    var textAlignment: MarkdownBlock.TableAlignment = .leading

    public init(
      text: AttributedString, isSecondary: Bool = false,
      textAlignment: MarkdownBlock.TableAlignment = .leading
    ) {
      self.text = text
      self.isSecondary = isSecondary
      self.textAlignment = textAlignment
    }

    public static func holdsLink(_ text: AttributedString) -> Bool {
      text.runs.contains { $0.link != nil }
    }

    /// The first line's baseline from the top: a representable has none of its own, and a
    /// list item's marker, aligned on it, would sit a line above the text.
    public nonisolated static let firstBaseline = NSLayoutManager().defaultBaselineOffset(
      for: .systemFont(ofSize: NSFont.systemFontSize))

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> NSTextView {
      let view = NSTextView(usingTextLayoutManager: false)
      Self.configureTextView(view, delegate: context.coordinator)
      return view
    }

    public func updateNSView(_ view: NSTextView, context: Context) {
      context.coordinator.openURL = context.environment.openURL
      let string = Self.styled(
        text, color: isSecondary ? .secondaryLabelColor : .labelColor,
        alignment: textAlignment == .center
          ? .center : textAlignment == .trailing ? .right : .natural
      )
      guard let storage = view.textStorage, !storage.isEqual(to: string) else { return }
      storage.setAttributedString(string)
      context.coordinator.textChanged()
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context)
      -> CGSize?
    {
      context.coordinator.size(proposal: proposal, in: nsView, fillProposedWidth: true)
    }

    public static func configureTextView(_ view: NSTextView, delegate: NSTextViewDelegate) {
      view.isEditable = false
      view.isSelectable = true
      view.drawsBackground = false
      view.isRichText = true
      view.textContainerInset = .zero
      view.textContainer?.lineFragmentPadding = 0
      // The frame alone sets the width the text is drawn at: nothing that measures may touch
      // this container (`Coordinator.size`).
      view.textContainer?.widthTracksTextView = true
      view.isVerticallyResizable = false
      view.isHorizontallyResizable = false
      view.linkTextAttributes = [
        .foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand,
      ]
      view.delegate = delegate
    }

    /// The size of `textView`'s text at the width proposed, laid out from scratch beside the
    /// view's own layout, which stays as it is drawn.
    public static func measureSize(
      proposal: ProposedViewSize, in textView: NSTextView, fillProposedWidth: Bool
    ) -> CGSize? {
      guard let storage = textView.textStorage else { return nil }
      let proposed = wholeWidth(proposal)
      let (layout, container) = makeLayout(width: proposed ?? .greatestFiniteMagnitude, of: storage)
      defer { storage.removeLayoutManager(layout) }
      if let drawn = textView.textContainer {
        container.lineFragmentPadding = drawn.lineFragmentPadding
      }
      return measure(
        layout: layout, container: container, proposed: proposed,
        fillProposedWidth: fillProposedWidth)
    }

    /// The width proposed, nil for none, in whole points: AppKit rounds the frame to the
    /// screen's pixels, and a fraction lost there could take a line more than was measured.
    fileprivate static func wholeWidth(_ proposal: ProposedViewSize) -> CGFloat? {
      proposal.width.flatMap { $0.isFinite ? max(0, $0.rounded(.down)) : nil }
    }

    fileprivate static func makeLayout(width: CGFloat, of storage: NSTextStorage)
      -> (NSLayoutManager, NSTextContainer)
    {
      let layout = NSLayoutManager()
      let container = NSTextContainer(
        size: NSSize(width: width, height: .greatestFiniteMagnitude))
      container.lineFragmentPadding = 0
      layout.addTextContainer(container)
      storage.addLayoutManager(layout)
      return (layout, container)
    }

    /// The size of the text laid out in `container`, already at the width proposed.
    fileprivate static func measure(
      layout: NSLayoutManager, container: NSTextContainer, proposed: CGFloat?,
      fillProposedWidth: Bool
    ) -> CGSize {
      layout.ensureLayout(for: container)
      let used = layout.usedRect(for: container)
      let width: CGFloat
      if fillProposedWidth {
        width = proposed ?? ceil(used.width)
      } else {
        var contentWidth: CGFloat = 0
        let glyphs = layout.glyphRange(for: container)
        if glyphs.length > 0 {
          layout.enumerateLineFragments(forGlyphRange: glyphs) { _, lineUsed, _, _, _ in
            contentWidth = max(contentWidth, ceil(lineUsed.maxX))
          }
        }
        width = proposed.map { min($0, contentWidth) } ?? contentWidth
      }
      return CGSize(width: width, height: ceil(used.height))
    }

    /// SwiftUI's styling of inline Markdown, in AppKit's attributes: the body font, bold,
    /// italic, code spans and strikethrough, and the links.
    public static func styled(
      _ text: AttributedString,
      color: NSColor,
      baseFont: NSFont = .systemFont(ofSize: NSFont.systemFontSize),
      paragraphStyle: NSParagraphStyle? = nil,
      alignment: NSTextAlignment = .natural
    ) -> NSAttributedString {
      let resolvedParagraph: NSParagraphStyle
      if let paragraphStyle {
        resolvedParagraph = paragraphStyle
      } else {
        let mutable = NSMutableParagraphStyle()
        mutable.alignment = alignment
        resolvedParagraph = mutable
      }
      let codeWeight: NSFont.Weight =
        NSFontManager.shared.traits(of: baseFont).contains(.boldFontMask) ? .bold : .regular
      let result = NSMutableAttributedString()
      for run in text.runs {
        let intent = run.inlinePresentationIntent ?? []
        var font = baseFont
        if intent.contains(.code) {
          font = .monospacedSystemFont(ofSize: baseFont.pointSize, weight: codeWeight)
        }
        if intent.contains(.stronglyEmphasized) {
          font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        }
        if intent.contains(.emphasized) {
          font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        var attributes: [NSAttributedString.Key: Any] = [
          .font: font, .foregroundColor: color, .paragraphStyle: resolvedParagraph,
        ]
        if intent.contains(.strikethrough) {
          attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let link = run.link { attributes[.link] = link }
        result.append(
          NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
      }
      return result
    }

    @MainActor public class Coordinator: NSObject, NSTextViewDelegate {
      var openURL: OpenURLAction?
      /// The sizes measured since the text last changed, by the width proposed. SwiftUI asks on
      /// every layout pass, for rows whose text has not changed too, and measuring lays the text
      /// out and walks its lines: about 10 ms for 20 KB even when it is laid out already
      /// (`ensureLayout(for:)` alone, 5 ms; 2026-12-10, macOS 27.2).
      private var measured: [MeasureKey: CGSize] = [:]

      private struct MeasureKey: Hashable {
        let width: CGFloat?
        let fillsWidth: Bool
      }

      /// The text view's text was written: what was measured no longer holds.
      func textChanged() { measured = [:] }

      /// The widths measured each in a layout of its own, which then lays out only what is
      /// appended to a streaming reply. One layout moved between them laid the whole text out
      /// again at each move, three times a pass, 4.5 ms an update at 5 KB (2026-12-10).
      private enum Side: Hashable {
        /// No width proposed: the ideal size.
        case ideal
        case zero
        /// The width of the column, the last one proposed.
        case column
      }

      private var sideLayouts: [Side: (layout: NSLayoutManager, container: NSTextContainer)] = [:]

      /// `MarkdownLinkText.measureSize`, or what it said for this width since the text last
      /// changed.
      ///
      /// Never measured in the view's own container, which its frame sizes. SwiftUI asks about
      /// widths it does not draw at, and keeps the sizes it was told: measured there, the last
      /// one asked about stayed in the container, and the text was drawn at it, over the rows
      /// under it when it was the narrower (Calque, 2026-12-27).
      func size(proposal: ProposedViewSize, in view: NSTextView, fillProposedWidth: Bool)
        -> CGSize?
      {
        let width = MarkdownLinkText.wholeWidth(proposal)
        let key = MeasureKey(width: width, fillsWidth: fillProposedWidth)
        if let size = measured[key] { return size }
        // At its ideal width or wider, no line breaks that did not already. SwiftUI proposes the
        // ideal width back, a new one at each delta: the column's layout is not moved for it.
        if !fillProposedWidth, let width,
          let ideal = measured[MeasureKey(width: nil, fillsWidth: false)], width >= ideal.width
        {
          measured[key] = ideal
          return ideal
        }
        guard let storage = view.textStorage else { return nil }
        let side = sideLayout(
          width == nil ? .ideal : width == 0 ? .zero : .column,
          width: width ?? .greatestFiniteMagnitude, of: storage)
        let size = MarkdownLinkText.measure(
          layout: side.layout, container: side.container, proposed: width,
          fillProposedWidth: fillProposedWidth)
        measured[key] = size
        return size
      }

      private func sideLayout(_ side: Side, width: CGFloat, of storage: NSTextStorage)
        -> (layout: NSLayoutManager, container: NSTextContainer)
      {
        if let made = sideLayouts[side] {
          if made.container.size.width != width {
            made.container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
          }
          return made
        }
        let made = MarkdownLinkText.makeLayout(width: width, of: storage)
        sideLayouts[side] = made
        return made
      }

      public func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int)
        -> Bool
      {
        guard let openURL else { return false }
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url else { return false }
        openURL(url)
        return true
      }
    }
  }
#endif
