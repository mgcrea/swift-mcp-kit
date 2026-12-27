#if os(macOS)
  import AppKit
  import MCPKit
  import SwiftUI
  import Testing

  @testable import MCPKitAssistant

  /// The panel's transcript in a clear window, while a reply streams into it.
  @MainActor
  @Suite("The panel while a reply streams", .serialized)
  struct AssistantPanelTests {
    @Test("It opens at the end, and follows a reply as it grows")
    func follows() async throws {
      let stage = try await Stage()
      defer { stage.close() }
      #expect(stage.distanceFromEnd < 40)
      stage.ask()
      try await stage.wait { stage.isWriting }
      let before = stage.scroll.documentView!.frame.height
      while stage.session.isWorking {
        try await Task.sleep(for: .milliseconds(100))
        #expect(stage.distanceFromEnd < 60)
      }
      try await Task.sleep(for: .milliseconds(200))
      #expect(stage.scroll.documentView!.frame.height > before)
      #expect(stage.distanceFromEnd < 40)
    }

    /// AppKit takes a window's least size from its content measured at no size.
    @Test("What the relay refused asks for no taller a window")
    func refusalKeepsTheWindow() async throws {
      struct Refusing: RelayTransport {
        func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
          AsyncThrowingStream {
            $0.finish(throwing: RelayError(code: .noSubscription, message: "No subscription."))
          }
        }
      }
      let session = AssistantSession(
        configuration: AssistantConfiguration(app: "panel", appName: "Test", instructions: ""),
        transport: Refusing(), tools: ToolTable())
      let host = NSHostingController(rootView: AssistantPanel(session: session))
      let before = host.sizeThatFits(in: .zero).height
      session.send("Who is Marie?")
      while session.isWorking { try await Task.sleep(for: .milliseconds(2)) }
      #expect(session.error != nil)
      try await Task.sleep(for: .milliseconds(50))
      #expect(host.sizeThatFits(in: .zero).height == before)
    }

    @Test("The end is followed through growth and shrinking, and let go only by going up")
    func rule() {
      func follows(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat), byPerson: Bool) -> Bool {
        FollowedEnd(offset: to.0, end: to.1).isFollowed(
          from: FollowedEnd(offset: from.0, end: from.1), following: true, byPerson: byPerson)
      }
      // It grew, or it shrank and the offset came back with it.
      #expect(follows((500, 500), (500, 560), byPerson: true))
      #expect(follows((500, 500), (440, 440), byPerson: true))
      // Up, by any step, while it grows or shrinks too.
      #expect(!follows((500, 500), (480, 500), byPerson: true))
      #expect(!follows((499, 500), (497.5, 500), byPerson: true))
      #expect(!follows((500, 500), (480, 560), byPerson: true))
      #expect(!follows((500, 500), (380, 400), byPerson: true))
      // A nudge nobody made is not a person leaving; the scroller's knob, dragged further, is.
      #expect(follows((500, 500), (488, 500), byPerson: false))
      #expect(!follows((500, 500), (440, 500), byPerson: false))
      // Past an end that shrank, then brought back to just short of it.
      #expect(follows((560, 500), (500, 510), byPerson: true))

      // Let go, growth alone does not take it back; the end does, or a transcript that fits.
      let left = FollowedEnd(offset: 300, end: 500)
      let grown = FollowedEnd(offset: 300, end: 560)
      #expect(!grown.isFollowed(from: left, following: false, byPerson: false))
      #expect(
        FollowedEnd(offset: 560, end: 560).isFollowed(from: grown, following: false, byPerson: true)
      )
      #expect(
        FollowedEnd(offset: 0, end: -200).isFollowed(from: left, following: false, byPerson: false))
    }

    @Test("Scrolling up while it streams stays where the person went")
    func staysPut() async throws {
      let stage = try await Stage()
      defer { stage.close() }
      stage.ask()
      try await stage.wait { stage.isWriting }
      for _ in 0..<10 {
        stage.wheel(by: 40)
        try await Task.sleep(for: .milliseconds(10))
      }
      try await Task.sleep(for: .milliseconds(100))
      let top = stage.scroll.contentView.bounds.minY
      #expect(stage.distanceFromEnd > 250)
      #expect(stage.session.isWorking)
      while stage.session.isWorking { try await Task.sleep(for: .milliseconds(20)) }
      try await Task.sleep(for: .milliseconds(200))
      #expect(abs(stage.scroll.contentView.bounds.minY - top) < 30)

      // The next question is brought into sight all the same.
      stage.ask()
      try await stage.wait { stage.isWriting }
      try await Task.sleep(for: .milliseconds(200))
      #expect(stage.distanceFromEnd < 60)
    }

    @Test("A welcome taller than the panel opens at its top, and so does one after a clear")
    func welcomeFromItsTop() async throws {
      let stage = try await Stage(turns: 0)
      defer { stage.close() }
      #expect(stage.scroll.documentView!.frame.height > stage.scroll.frame.height)
      #expect(stage.scroll.contentView.bounds.minY < 1)
      stage.ask()
      try await stage.wait { stage.isWriting }
      stage.session.clear()
      try await Task.sleep(for: .milliseconds(300))
      #expect(try stage.current.contentView.bounds.minY < 1)
    }

    @Test("Once the answer has ended, what grows is left where it is")
    func settles() async throws {
      let stage = try await Stage()
      defer { stage.close() }
      try await Task.sleep(for: .milliseconds(200))
      let top = stage.scroll.contentView.bounds.minY
      stage.resize(by: -120)
      try await Task.sleep(for: .milliseconds(200))
      #expect(abs(stage.scroll.contentView.bounds.minY - top) < 2)
    }

    @Test("An option clicked is asked as a typed question is, and its buttons go")
    func answersAQuestion() async throws {
      struct Asking: RelayTransport {
        func skills() async throws -> AssistantSkillCatalog {
          AssistantSkillCatalog(
            setHash: "h",
            skills: [AssistantSkill(name: "ask", title: "Ask", description: "Asks.", body: "")],
            image: AssistantSkillCatalog.empty.image)
        }

        func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
          let call: JSONValue = [
            "type": "tool_use", "id": "1", "name": "ask_skill_question",
            "input": ["question": "Who?", "options": [["label": "Jean"], ["label": "Paul"]]],
          ]
          return AsyncThrowingStream {
            // Asked once: the answer gets a reply that is no question.
            if request.messages.count == 1 {
              $0.yield(.message(content: [call], stopReason: "tool_use"))
            } else {
              $0.yield(
                .message(content: [["type": "text", "text": "Done"]], stopReason: "end_turn"))
            }
            $0.finish()
          }
        }
      }
      let consent = "MCPKitAssistant.consented.panel-answers"
      UserDefaults.standard.set(true, forKey: consent)
      defer { UserDefaults.standard.removeObject(forKey: consent) }
      let session = AssistantSession(
        configuration: AssistantConfiguration(
          app: "panel-answers", appName: "Test", instructions: ""),
        transport: Asking(), tools: ToolTable())
      session.send("Who is Marie's father?")
      while session.isWorking { try await Task.sleep(for: .milliseconds(2)) }
      var asked = 0
      let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 320, height: 500),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.contentView = NSHostingView(
        rootView: AssistantPanel(session: session).onAsk { asked += 1 })
      window.alphaValue = 0
      window.ignoresMouseEvents = true
      window.orderBack(nil)
      try await Task.sleep(for: .milliseconds(300))

      // Up the panel from above the composer, so that the first thing met is the button, not
      // the question, whose text view would wait for the mouse in a loop of its own.
      for y in stride(from: CGFloat(150), to: 440, by: 8) where asked == 0 {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          window.sendEvent(
            NSEvent.mouseEvent(
              with: type, location: NSPoint(x: 52, y: y), modifierFlags: [], timestamp: 0,
              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
              pressure: 1)!)
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(asked == 1)
      while session.isWorking { try await Task.sleep(for: .milliseconds(2)) }
      #expect(session.items.contains { $0.kind == .question("Jean") })
      #expect(session.items.last?.kind == .reply("Done"))
      #expect(session.openQuestion == nil)
    }

    /// Prints what a streamed reply costs the main thread. Run by hand, in Release:
    /// `PANEL_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter AssistantPanelTests`.
    /// On an M5 Max, 2026-12-26: 65–75% of a core in 1.25.2, whose glyph pulsed and whose
    /// `scrollTo` was animated at each delta.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PANEL_BENCH"] != nil))
    func cost() async throws {
      for _ in 0..<3 {
        let stage = try await Stage()
        let start = (cpu: Self.cpu(), at: Date())
        stage.ask()
        while stage.session.isWorking { try await Task.sleep(for: .milliseconds(4)) }
        let used = Self.cpu() - start.cpu
        let wall = Date().timeIntervalSince(start.at) * 1000
        print("BENCH main thread \(Int(used)) ms of \(Int(wall)), \(Int(used / wall * 100))%")
        stage.close()
      }
    }

    private static func cpu() -> Double {
      var time = timespec()
      clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
      return Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1e6
    }
  }

  /// A conversation already longer than the panel, and a relay that streams its next reply.
  @MainActor
  private final class Stage {
    static let paragraph = """
      **Marie** was born on 12 March 1850 in [Dieppe](https://example.com), and *three* \
      witnesses signed the act, two of them sailors.

      - a point about the family
      - another, with `code`


      """
    let session: AssistantSession
    private(set) var scroll: NSScrollView
    private let window: NSWindow
    private let relay = StreamingRelay()

    init(turns: Int = 3) async throws {
      session = AssistantSession(
        configuration: AssistantConfiguration(app: "panel", appName: "Test", instructions: ""),
        transport: relay, tools: ToolTable())
      relay.chunks = [String(repeating: Self.paragraph, count: 4)]
      for _ in 0..<turns {
        session.send("Who is Marie?")
        while session.isWorking { try await Task.sleep(for: .milliseconds(2)) }
      }
      window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 400, height: 700),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(
        rootView: AssistantPanel(session: session).windowWelcome { Color.clear.frame(height: 1200) }
      )
      // On a screen, or it scrolls for no wheel, but clear, behind everything and out of the
      // pointer's way: somebody is working at this Mac.
      window.alphaValue = 0
      window.ignoresMouseEvents = true
      window.orderBack(nil)
      try await Task.sleep(for: .milliseconds(500))
      scroll = try #require(Self.scroller(in: window.contentView!))
    }

    func close() { window.close() }

    /// The scroll view shown now: the welcome's and the conversation's are not one view.
    var current: NSScrollView {
      get throws { try #require(Self.scroller(in: window.contentView!)) }
    }

    func resize(by height: CGFloat) {
      var frame = window.frame
      frame.size.height += height
      window.setFrame(frame, display: true)
    }

    func ask() {
      let text = Array(String(repeating: Self.paragraph, count: 20))
      relay.chunks = stride(from: 0, to: text.count, by: 20).map {
        String(text[$0..<min($0 + 20, text.count)])
      }
      relay.gap = .milliseconds(10)
      session.send("Tell me more")
    }

    /// Far enough into the reply that it fills more than the panel's height.
    var isWriting: Bool {
      if case .reply(let text) = session.items.last?.kind { text.count > 1200 } else { false }
    }

    var distanceFromEnd: CGFloat {
      let end = scroll.documentView!.frame.height + scroll.contentInsets.bottom
      return end - scroll.contentView.bounds.maxY
    }

    func wait(until condition: () -> Bool) async throws {
      for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
      try #require(condition())
    }

    /// A wheel's event, as a person's comes, up the transcript.
    func wheel(by points: Int32) {
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0,
        wheel3: 0)!
      scroll.scrollWheel(with: NSEvent(cgEvent: event)!)
    }

    private static func scroller(in view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView, scroll.frame.height > 300 { return scroll }
      return view.subviews.lazy.compactMap(scroller).first
    }
  }

  private final class StreamingRelay: RelayTransport, @unchecked Sendable {
    var chunks: [String] = []
    var gap = Duration.zero

    func skills() async throws -> AssistantSkillCatalog { .empty }
    func upload(image: Data, mimeType: String) async throws -> URL { throw URLError(.badURL) }

    func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
      let chunks = chunks
      let gap = gap
      return AsyncThrowingStream { continuation in
        Task.detached {
          for chunk in chunks {
            if gap > .zero { try? await Task.sleep(for: gap) }
            continuation.yield(.text(chunk))
          }
          let text: JSONValue = .object(["type": "text", "text": .string(chunks.joined())])
          continuation.yield(.message(content: [text], stopReason: "end_turn"))
          continuation.finish()
        }
      }
    }
  }
#endif
