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

    /// A size measured is kept for its width until the text changes, and the container it is
    /// drawn in is left at the frame's width whatever is measured.
    @Test func aMeasuredSizeIsKeptUntilTheTextChanges() throws {
      let view = MarkdownNSTextView(usingTextLayoutManager: false)
      let coordinator = MarkdownProseText.Coordinator()
      MarkdownLinkText.configureTextView(view, delegate: coordinator)
      view.setFrameSize(NSSize(width: 250, height: 100))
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
      #expect(view.textContainer?.size.width == 250)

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

      // Its ideal size and its size at zero agree with a layout from scratch, and so does a
      // width past the ideal one, which is not laid out at all.
      let ideal = coordinator.size(
        proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false)
      let zero = coordinator.size(
        proposal: ProposedViewSize(width: 0, height: nil), in: view, fillProposedWidth: false)
      #expect(view.textContainer?.size.width == 250)
      #expect(
        ideal
          == MarkdownLinkText.measureSize(
            proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false)
      )
      #expect(
        zero
          == MarkdownLinkText.measureSize(
            proposal: ProposedViewSize(width: 0, height: nil), in: view, fillProposedWidth: false))
      let wide = try #require(ideal).width + 10
      #expect(
        size(wide)
          == MarkdownLinkText.measureSize(
            proposal: ProposedViewSize(width: wide, height: nil), in: view, fillProposedWidth: false
          ))
      // And they follow the text as it grows.
      storage.append(NSAttributedString(string: "\nOne more line."))
      coordinator.textChanged()
      let grown = coordinator.size(
        proposal: ProposedViewSize(width: nil, height: nil), in: view, fillProposedWidth: false)
      #expect(grown.map(\.height) ?? 0 > ideal.map(\.height) ?? 0)
    }

    @Observable final class Streamed {
      var text = ""
      var rows = 0
    }

    /// As the assistant's transcript holds a reply: beside its mark, in a lazy stack.
    struct Transcript: View {
      let reply: Streamed

      var body: some View {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
              Color.clear.frame(width: 16, height: 16)
              MarkdownView(reply.text)
            }
            ForEach(0..<reply.rows, id: \.self) { Text(verbatim: "Row \($0)") }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }

    /// The text was once drawn at a width SwiftUI had only asked about, over the rows under it.
    @Test(arguments: [380.0, 450])
    func aReplyIsDrawnAtTheWidthOfItsFrame(width: CGFloat) async throws {
      let text = """
        I can do it, but I first need to know where and how.

        The open plan has a single level with five rooms, all still without a name: 17.95 m², \
        9.25 m², 4.25 m², 8.44 m² and 5.66 m². I cannot tell which one is a bedroom.

        1. **Which room would become the new bedroom**, or should one be made by splitting an \
        existing room with a partition? Then tell me which room, and the width you want.
        2. **Should it be a separate proposal**, beside the existing house, which stays as it is?

        Tell me what you want, and I will show you the changes before making them.
        """
      let reply = Streamed()
      let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: width, height: 700),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(rootView: Transcript(reply: reply))
      window.alphaValue = 0
      window.ignoresMouseEvents = true
      window.orderBack(nil)
      defer { window.close() }

      func check(_ moment: Comment) async throws {
        try await Task.sleep(for: .milliseconds(50))
        let view = try #require(Self.proseView(in: window.contentView!))
        try #require(view.string.hasSuffix("before making them."), moment)
        let container = try #require(view.textContainer)
        let layout = try #require(view.layoutManager)
        layout.ensureLayout(for: container)
        #expect(container.size.width == view.frame.width, moment)
        #expect(ceil(layout.usedRect(for: container).height) == view.frame.height, moment)
      }

      for end in stride(from: 25, to: text.count + 25, by: 25) {
        reply.text = String(text.prefix(end))
        try await Task.sleep(for: .milliseconds(4))
      }
      try await check("streamed")
      reply.rows = 3
      try await check("rows under it")
      for change in [-40.0, 60, -15] {
        var frame = window.frame
        frame.size.width += change
        window.setFrame(frame, display: true)
        try await check("resized by \(change)")
      }
    }

    /// AppKit rounds a frame to the screen's pixels: text measured at the width before rounding
    /// could take a line more than its frame has.
    @Test func aFractionalWidthLeavesNoLineOut() throws {
      let text = """
        The open plan has a single level with five rooms, all still without a name, and I cannot \
        tell which one of them is a bedroom, nor which one would become the new one.

        - **Should it be a separate proposal**, beside the existing house, which stays as it is?

        ---

        Tell me what you want, and I will show you the changes before making them.
        """
      let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 500, height: 900),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      var wrong: [String] = []
      for text in [text, text.replacingOccurrences(of: "---\n\n", with: "")] {
        for start in [7.0, 7.3, 7.5] {
          for step in 0..<150 {
            let width = 150 + Double(step) * 1.237
            let host = NSHostingView(
              rootView: MarkdownView(text).frame(width: width, alignment: .leading)
                .padding(.leading, start)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let view = try #require(Self.proseView(in: host))
            let container = try #require(view.textContainer)
            let layout = try #require(view.layoutManager)
            layout.ensureLayout(for: container)
            let used = ceil(layout.usedRect(for: container).height)
            if used != view.frame.height {
              wrong.append("\(width) at \(start): \(used) in \(view.frame.height)")
            }
          }
        }
      }
      #expect(wrong.isEmpty)
    }

    private static func proseView(in view: NSView) -> MarkdownNSTextView? {
      (view as? MarkdownNSTextView) ?? view.subviews.lazy.compactMap(proseView).first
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
