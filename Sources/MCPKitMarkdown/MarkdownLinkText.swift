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
      view.textContainer?.widthTracksTextView = true
      view.isVerticallyResizable = false
      view.isHorizontallyResizable = false
      view.linkTextAttributes = [
        .foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand,
      ]
      view.delegate = delegate
    }

    public static func measureSize(
      proposal: ProposedViewSize, in textView: NSTextView, fillProposedWidth: Bool
    ) -> CGSize? {
      guard let container = textView.textContainer, let layout = textView.layoutManager else {
        return nil
      }
      let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
      container.size = NSSize(
        width: proposed ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
      return measure(
        layout: layout, container: container, proposed: proposed,
        fillProposedWidth: fillProposedWidth)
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

      /// Layouts of the view's own text at the widths SwiftUI asks about on every pass but
      /// never draws at, none (its ideal size) and zero, each kept at its width. Measured in the
      /// view's own container, every pass moved it from one width to the next and back, and each
      /// move laid the whole text out again: three times a pass for a streaming reply, 4.5 ms an
      /// update at 5 KB. Kept apart, each lays out only what was appended (2026-12-10).
      private var sideLayouts: [CGFloat: NSLayoutManager] = [:]

      /// `MarkdownLinkText.measureSize`, or what it said for this width since the text last changed. A
      /// width the view is drawn at is measured in its own container, as `measureSize` does;
      /// none or zero in a layout of their own (`sideLayouts`).
      func size(proposal: ProposedViewSize, in view: NSTextView, fillProposedWidth: Bool)
        -> CGSize?
      {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let key = MeasureKey(width: width, fillsWidth: fillProposedWidth)
        if let size = measured[key] {
          // A width it is drawn at is still given to its container, as measuring would: what is
          // drawn is laid out at the width last proposed.
          if let width, width > 0, let container = view.textContainer,
            container.size.width != width
          {
            container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
          }
          return size
        }
        let size: CGSize?
        if width == nil || width == 0, let storage = view.textStorage {
          let side = sideLayout(width: width ?? .greatestFiniteMagnitude, of: storage)
          size = side.textContainers.first.map {
            MarkdownLinkText.measure(
              layout: side, container: $0, proposed: width, fillProposedWidth: fillProposedWidth)
          }
        } else {
          size = MarkdownLinkText.measureSize(
            proposal: proposal, in: view, fillProposedWidth: fillProposedWidth)
        }
        if let size { measured[key] = size }
        return size
      }

      private func sideLayout(width: CGFloat, of storage: NSTextStorage) -> NSLayoutManager {
        if let layout = sideLayouts[width] { return layout }
        let layout = NSLayoutManager()
        let container = NSTextContainer(
          size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        sideLayouts[width] = layout
        return layout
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
