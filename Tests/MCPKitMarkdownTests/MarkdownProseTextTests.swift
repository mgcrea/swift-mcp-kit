#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing

  @testable import MCPKitMarkdown

  @MainActor
  @Suite("Unified prose Markdown surface")
  struct MarkdownTextTests {
    @Test func groupsContiguousProseBlocksAndSeparatesCodeAndTables() {
      let markdown = """
        # Title

        First paragraph.

        - Item one
        - Item two

        > Quote

        ---

        ```swift
        let x = 1
        ```

        After code.

        | A | B |
        |---|---|
        | 1 | 2 |

        Final paragraph.
        """
      let sections = MarkdownSection.group(MarkdownBlock.parse(markdown))
      #expect(sections.count == 5)
      guard case .prose(let head) = sections[0] else {
        Issue.record("Expected leading prose section")
        return
      }
      #expect(head.count == 6)
      guard case .code(let code) = sections[1] else {
        Issue.record("Expected code section")
        return
      }
      #expect(code == "let x = 1")
      guard case .prose(let mid) = sections[2] else {
        Issue.record("Expected middle prose section")
        return
      }
      #expect(mid == [.paragraph("After code.")])
      guard case .table = sections[3] else {
        Issue.record("Expected table section")
        return
      }
      guard case .prose(let tail) = sections[4] else {
        Issue.record("Expected trailing prose section")
        return
      }
      #expect(tail == [.paragraph("Final paragraph.")])
    }

    @Test func attributedStringPreservesStylesLinksAndBlockSpacing() {
      let blocks = MarkdownBlock.parse(
        """
        # Heading

        First `code` and **bold** and [site](https://example.com) and [file](src/Main.swift).

        1. Numbered item
          - Nested bullet

        > Quoted note
        """)
      let full = MarkdownProseText.attributedString(for: blocks)
      let text = full.string as NSString

      // All blocks live in one attributed string, so selection can span paragraphs.
      #expect(text.contains("Heading\nFirst code and bold"))
      #expect(text.contains("1. Numbered item\n• Nested bullet\nQuoted note"))

      // Heading font is bold and larger than body.
      let headingRange = text.range(of: "Heading")
      let headingFont =
        full.attribute(.font, at: headingRange.location, effectiveRange: nil) as? NSFont
      #expect(headingFont != nil)
      #expect(headingFont!.pointSize > NSFont.systemFontSize)
      #expect(NSFontManager.shared.traits(of: headingFont!).contains(.boldFontMask))

      // Inline code uses monospaced font.
      let codeRange = text.range(of: "code")
      let codeFont = full.attribute(.font, at: codeRange.location, effectiveRange: nil) as? NSFont
      #expect(codeFont?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)

      // Both web and file links are kept without a rewrite.
      let webRange = text.range(of: "site")
      let fileRange = text.range(of: "file")
      #expect(full.attribute(.link, at: webRange.location, effectiveRange: nil) != nil)
      #expect(full.attribute(.link, at: fileRange.location, effectiveRange: nil) != nil)

      // A rewrite (Drakar's runner sessions drop file links) applies to every link.
      let dropFileLinks = MarkdownLinkRewrite(id: "drop-files") { text in
        var text = text
        for run in text.runs where run.link?.scheme == nil { text[run.range].link = nil }
        return text
      }
      let stripped = MarkdownProseText.attributedString(for: blocks, linkRewrite: dropFileLinks)
      #expect(stripped.attribute(.link, at: webRange.location, effectiveRange: nil) != nil)
      #expect(stripped.attribute(.link, at: fileRange.location, effectiveRange: nil) == nil)

      // Nested bullet is indented beyond top-level list item, and quote is indented by 10pt.
      let numRange = text.range(of: "Numbered item")
      let nestedRange = text.range(of: "Nested bullet")
      let quoteRange = text.range(of: "Quoted note")
      let numStyle =
        full.attribute(.paragraphStyle, at: numRange.location, effectiveRange: nil)
        as? NSParagraphStyle
      let nestedStyle =
        full.attribute(.paragraphStyle, at: nestedRange.location, effectiveRange: nil)
        as? NSParagraphStyle
      let quoteStyle =
        full.attribute(.paragraphStyle, at: quoteRange.location, effectiveRange: nil)
        as? NSParagraphStyle
      #expect(numStyle!.firstLineHeadIndent == 0)
      #expect(numStyle!.headIndent > 0)
      #expect(nestedStyle!.firstLineHeadIndent == 18)
      #expect(nestedStyle!.headIndent > 18)
      #expect(quoteStyle!.firstLineHeadIndent == 10)
      #expect(quoteStyle!.paragraphSpacing == 0)
    }

    @Test func streamingUpdatePreservesActiveSelectionAcrossParagraphs() {
      let view = MarkdownNSTextView(usingTextLayoutManager: false)
      let initial = MarkdownProseText.attributedString(
        for: MarkdownBlock.parse("First paragraph.\n\nSecond paragraph."))
      view.textStorage?.setAttributedString(initial)

      // Select across the boundary from "paragraph." in first block into "Second" in second block.
      let full = view.string as NSString
      let start = full.range(of: "paragraph.").location
      let secondEnd = NSMaxRange(full.range(of: "Second"))
      let selected = NSRange(location: start, length: secondEnd - start)
      view.setSelectedRange(selected)

      let streamed = MarkdownProseText.attributedString(
        for: MarkdownBlock.parse(
          "First paragraph.\n\nSecond paragraph.\n\nThird paragraph arriving."))
      MarkdownProseText.updateStorage(view.textStorage!, in: view, with: streamed)

      #expect(view.selectedRange() == selected)
      #expect(
        (view.string as NSString).substring(with: view.selectedRange()) == "paragraph.\nSecond")
    }

    /// Blocks taken from the last render, and the prefix they say is unchanged, leave the view
    /// holding what rendering every block again does: as a reply grows, when a block before the
    /// end changes, when the last block stops being last (its spacing changes), and when the
    /// text shrinks.
    @Test func reusedBlocksRenderAsAFreshRenderDoes() throws {
      let view = MarkdownNSTextView(usingTextLayoutManager: false)
      let storage = try #require(view.textStorage)
      let fresh = MarkdownNSTextView(usingTextLayoutManager: false)
      let freshStorage = try #require(fresh.textStorage)
      var rendered: [MarkdownProseText.RenderedBlock] = []
      for text in [
        "# Title\n\nFirst **bold**", "# Title\n\nFirst **bold** paragraph.",
        "# Title\n\nFirst **bold** paragraph.\n\n- one\n- two",
        "# Title\n\nFirst *edited* paragraph.\n\n- one\n- two\n\n> quoted",
        "# Title\n\nFirst *edited* paragraph.\n\n---\n\nAfter the rule.", "# Title",
      ] {
        let blocks = MarkdownBlock.parse(text)
        let (string, unchanged) = MarkdownProseText.attributedString(
          for: blocks, linkRewrite: nil, reusing: &rendered)
        MarkdownProseText.updateStorage(storage, in: view, with: string, unchanged: unchanged)
        MarkdownProseText.updateStorage(
          freshStorage, in: fresh, with: MarkdownProseText.attributedString(for: blocks))
        #expect(storage.isEqual(to: freshStorage), "\(text)")
      }
    }

    /// A size measured is kept for its width until the text changes, and the container is left
    /// at the width last asked for, as measuring leaves it.
    @Test func aMeasuredSizeIsKeptUntilTheTextChanges() throws {
      let view = MarkdownNSTextView(usingTextLayoutManager: false)
      let coordinator = MarkdownProseText.Coordinator()
      MarkdownLinkText.configureTextView(view, delegate: coordinator)
      let storage = try #require(view.textStorage)
      storage.setAttributedString(
        MarkdownProseText.attributedString(for: MarkdownBlock.parse("A short line.")))
      func size(_ width: CGFloat) -> CGSize? {
        coordinator.size(
          proposal: ProposedViewSize(width: width, height: nil), in: view, fillProposedWidth: false)
      }
      let short = try #require(size(300))
      #expect(size(300) == short)
      _ = size(80)
      #expect(size(300) == short)
      #expect(view.textContainer?.size.width == 300)

      storage.setAttributedString(
        MarkdownProseText.attributedString(
          for: MarkdownBlock.parse(String(repeating: "A longer paragraph now. ", count: 20))))
      coordinator.textChanged()
      let long = try #require(size(300))
      #expect(long.height > short.height)
      #expect(
        long
          == MarkdownLinkText.measureSize(
            proposal: ProposedViewSize(width: 300, height: nil), in: view, fillProposedWidth: false)
      )

      // Its ideal size and its size at zero are measured beside the view's own layout, which
      // stays at the width it was last given, and agree with measuring them in it.
      let ideal = coordinator.size(
        proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false)
      let zero = coordinator.size(
        proposal: ProposedViewSize(width: 0, height: nil), in: view, fillProposedWidth: false)
      #expect(view.textContainer?.size.width == 300)
      #expect(
        ideal
          == MarkdownLinkText.measureSize(
            proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false)
      )
      #expect(
        zero
          == MarkdownLinkText.measureSize(
            proposal: ProposedViewSize(width: 0, height: nil), in: view, fillProposedWidth: false))
      // And they follow the text as it grows.
      storage.append(NSAttributedString(string: "\nOne more line."))
      coordinator.textChanged()
      let grown = coordinator.size(
        proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false)
      #expect(grown.map(\.height) ?? 0 > ideal.map(\.height) ?? 0)
    }

    @Test func completingAStreamedLinkKeepsItsSelectedText() throws {
      let view = MarkdownNSTextView(usingTextLayoutManager: false)
      let storage = try #require(view.textStorage)
      storage.setAttributedString(
        MarkdownProseText.attributedString(
          for: MarkdownBlock.parse("First paragraph.\n\nSee [this")))
      view.setSelectedRange((view.string as NSString).range(of: "this"))

      let completed = MarkdownProseText.attributedString(
        for: MarkdownBlock.parse("First paragraph.\n\nSee [this link](https://example.com)."))
      MarkdownProseText.updateStorage(storage, in: view, with: completed)

      #expect((view.string as NSString).substring(with: view.selectedRange()) == "this")
    }
  }
#endif
