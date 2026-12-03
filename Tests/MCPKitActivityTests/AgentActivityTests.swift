import Foundation
import MCPKit
import Testing

@testable import MCPKitActivity

@MainActor
@Suite("The agent activity store")
struct AgentActivityStoreTests {
  private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

  private func report(
    _ task: String, _ message: String = "m", title: String? = nil, step: Int? = nil,
    total: Int? = nil, state: AgentTaskState = .working, target: String? = nil,
    at offset: TimeInterval = 0
  ) -> AgentReport {
    AgentReport(
      task: task, title: title, message: message, step: step, total: total, state: state,
      target: target, date: now.addingTimeInterval(offset))
  }

  @Test("Reports gather by task, the one updated last first")
  func gathering() {
    let store = AgentActivityStore()
    store.receive(report("a", "one", title: "Task A", target: "t1"))
    store.receive(report("b", "two", at: 1))
    store.receive(report("a", "three", at: 2))
    #expect(store.tasks.map(\.id) == ["a", "b"])
    let a = store.task("a")
    #expect(a?.title == "Task A")
    #expect(a?.target == "t1")
    #expect(a?.message == "three")
    #expect(a?.entries.map(\.message) == ["one", "three"])
    #expect(a?.started == now)
    #expect(a?.updated == now.addingTimeInterval(2))
  }

  @Test("A task keeps its last messages only")
  func messageLimit() {
    let store = AgentActivityStore(messagesPerTask: 3)
    for index in 0..<5 { store.receive(report("a", "\(index)", at: Double(index))) }
    #expect(store.task("a")?.entries.map(\.message) == ["2", "3", "4"])
  }

  @Test("Past capacity, the finished task updated longest ago goes first")
  func eviction() {
    let store = AgentActivityStore(capacity: 2)
    store.receive(report("done", state: .done))
    store.receive(report("working", at: 1))
    store.receive(report("new", at: 2))
    #expect(Set(store.tasks.map(\.id)) == ["working", "new"])
    store.receive(report("newer", at: 3))
    #expect(Set(store.tasks.map(\.id)) == ["new", "newer"])
  }

  @Test("Progress is the last a report gave")
  func progress() {
    let store = AgentActivityStore()
    store.receive(report("a", step: 2, total: 8))
    store.receive(report("a", at: 1))
    #expect(store.task("a")?.progress?.step == 2)
    #expect(store.task("a")?.progress?.total == 8)
  }

  @Test("A working task goes quiet after five minutes without a report")
  func quiet() throws {
    let store = AgentActivityStore()
    store.receive(report("a"))
    let task = try #require(store.task("a"))
    #expect(task.phase(now: now.addingTimeInterval(299)) == .working)
    #expect(task.phase(now: now.addingTimeInterval(300)) == .quiet(since: now))
    store.receive(report("a", state: .failed, at: 400))
    #expect(store.task("a")?.phase(now: now.addingTimeInterval(1000)) == .failed)
  }

  @Test("A done task folds to a pill after a few seconds, unless the person opened it")
  func folding() throws {
    let store = AgentActivityStore()
    store.receive(report("a", state: .done))
    let task = try #require(store.task("a"))
    #expect(!store.isCollapsed(task, now: now.addingTimeInterval(4)))
    #expect(store.isCollapsed(task, now: now.addingTimeInterval(5)))
    store.expand("a")
    #expect(!store.isCollapsed(task, now: now.addingTimeInterval(60)))
  }

  @Test("A failure stays open")
  func failureStaysOpen() throws {
    let store = AgentActivityStore()
    store.receive(report("a", state: .failed))
    #expect(!store.isCollapsed(try #require(store.task("a")), now: now.addingTimeInterval(600)))
  }

  @Test("A folded task unfolds when it works again")
  func unfoldOnWork() throws {
    let store = AgentActivityStore()
    store.receive(report("a"))
    store.collapse("a")
    #expect(store.isCollapsed(try #require(store.task("a")), now: now))
    store.receive(report("a", at: 1))
    #expect(!store.isCollapsed(try #require(store.task("a")), now: now.addingTimeInterval(1)))
  }

  @Test("A dismissed task stays hidden as it reports, and a new one still shows")
  func dismissal() {
    let store = AgentActivityStore()
    store.receive(report("a", target: "t1"))
    store.dismiss("a")
    store.receive(report("a", at: 1))
    store.receive(report("b", target: "t1", at: 2))
    #expect(store.visibleTasks { _ in true }.map(\.id) == ["b"])
    store.restore("a")
    #expect(store.visibleTasks { _ in true }.map(\.id) == ["b", "a"])
  }

  @Test("A window draws only its own tasks")
  func matching() {
    let store = AgentActivityStore()
    store.receive(report("a", target: "t1"))
    store.receive(report("b", target: "t2", at: 1))
    #expect(store.visibleTasks { $0.target == "t1" }.map(\.id) == ["a"])
  }

  @Test("The receiver hands reports over and says whether they show")
  func receiver() async throws {
    let store = AgentActivityStore()
    let shown = try await store.receiver(report("a"))
    store.isShown = false
    let hidden = try await store.receiver(report("b"))
    #expect(shown == .shown)
    #expect(hidden == .hidden)
    // Taken either way, so turning reports back on shows the tasks under way.
    #expect(store.tasks.map(\.id) == ["b", "a"])
    #expect(store.visibleTasks { _ in true }.isEmpty)
    store.isShown = true
    #expect(store.visibleTasks { _ in true }.count == 2)
  }

  @Test("A total said once holds while later reports give only the step")
  func stepWithoutTotal() {
    let store = AgentActivityStore()
    store.receive(report("a", step: 0, total: 10))
    store.receive(report("a", step: 7, at: 1))
    #expect(store.task("a")?.progress?.step == 7)
    store.receive(report("a", step: 12, at: 2))
    #expect(store.task("a")?.progress?.step == 10)
  }

  @Test("A task finished in its only report is never the one evicted")
  func evictionSparesTheNewest() {
    let store = AgentActivityStore(capacity: 2)
    store.receive(report("w1"))
    store.receive(report("w2", at: 1))
    store.receive(report("d", state: .done, at: 2))
    #expect(store.tasks.map(\.id) == ["d", "w2"])
  }

  @Test("Restoring a task makes it the card's page, however many came after it")
  func restoreMakesTheCard() {
    let store = AgentActivityStore()
    for index in 0..<6 { store.receive(report("t\(index)", at: Double(index))) }
    store.dismiss("t0")
    store.restore("t0")
    #expect(store.current(in: store.pages { _ in true })?.id == "t0")
  }

  @Test("Pages run in the order the tasks started, not the order they reported")
  func pageOrder() {
    let store = AgentActivityStore()
    store.receive(report("a"))
    store.receive(report("b", at: 1))
    store.receive(report("a", at: 2))
    #expect(store.pages { _ in true }.map(\.id) == ["a", "b"])
  }

  @Test("The card stays on its page while another task reports")
  func cardStaysPut() {
    let store = AgentActivityStore()
    store.receive(report("a", target: "t"))
    store.receive(report("b", target: "t", at: 1))
    store.receive(report("b", target: "t", at: 2))
    #expect(store.current(in: store.pages { _ in true })?.id == "a")
  }

  @Test("A task starting while nothing is under way for its target takes the card")
  func newTaskWhenIdle() {
    let store = AgentActivityStore()
    store.receive(report("a", target: "t"))
    store.receive(report("a", state: .done, target: "t", at: 1))
    store.receive(report("other", target: "u", at: 2))
    store.receive(report("b", target: "t", at: 3))
    #expect(store.current(in: store.pages { $0.target == "t" })?.id == "b")
  }

  @Test("A failure comes to the front once")
  func failureComesForward() {
    let store = AgentActivityStore()
    store.receive(report("a"))
    store.receive(report("b", at: 1))
    store.receive(report("b", state: .failed, at: 2))
    #expect(store.current(in: store.pages { _ in true })?.id == "b")
    store.select("a")
    store.receive(report("b", state: .failed, at: 3))
    #expect(store.current(in: store.pages { _ in true })?.id == "a")
  }

  @Test("A page that reported since it was seen has news; the page shown does not")
  func news() throws {
    let store = AgentActivityStore()
    store.receive(report("a"))
    store.receive(report("b", at: 1))
    store.markSeen(try #require(store.task("a")))
    #expect(!store.hasUnseen(try #require(store.task("a"))))
    #expect(store.hasUnseen(try #require(store.task("b"))))
    store.markSeen(try #require(store.task("b")))
    store.receive(report("b", at: 2))
    #expect(store.hasUnseen(try #require(store.task("b"))))
  }

  @Test("The card folds only when every page has")
  func cardFolding() {
    let store = AgentActivityStore()
    store.receive(report("a", state: .done))
    store.receive(report("b", at: 1))
    let later = now.addingTimeInterval(60)
    #expect(!store.isFolded(store.pages { _ in true }, now: later))
    store.fold(store.pages { _ in true })
    #expect(store.isFolded(store.pages { _ in true }, now: later))
    // A page working again unfolds the card.
    store.receive(report("b", at: 2))
    #expect(!store.isFolded(store.pages { _ in true }, now: later))
  }

}

@Suite("An agent's message")
struct AgentMessageTests {

  @Test("Plain text is one run")
  func plain() {
    #expect(
      AgentMessage.parse("Searching the registers.") == [.text("Searching the registers.", [])])
    #expect(AgentMessage.parse("").isEmpty)
  }

  @Test("A mention is read from its link, its kind lowercased")
  func mention() {
    let runs = AgentMessage.parse("Baptism of [Jean Durand](mcp:Person/3f2a-01) found.")
    #expect(
      runs == [
        .text("Baptism of ", []),
        .mention(AgentMention(kind: "person", id: "3f2a-01", label: "Jean Durand")),
        .text(" found.", []),
      ])
  }

  @Test("A link label with a bold word in it stays one mention")
  func splitLabel() {
    let runs = AgentMessage.parse("[Jean **Durand**](mcp:person/3f2a)")
    #expect(runs == [.mention(AgentMention(kind: "person", id: "3f2a", label: "Jean Durand"))])
  }

  @Test("An https page is a web link")
  func web() throws {
    let runs = AgentMessage.parse("See [the register](https://archives.tarn.fr/r/12).")
    let url = try #require(URL(string: "https://archives.tarn.fr/r/12"))
    #expect(runs == [.text("See ", []), .web(url, label: "the register"), .text(".", [])])
  }

  @Test(
    "Any other link is its label, unlinked",
    arguments: [
      "[x](http://example.com)", "[x](file:///etc/passwd)", "[x](javascript:alert(1))",
      "[x](filiation://person/1)", "[x](mcp:person)", "[x](mcp:/1)",
    ])
  func otherLinks(message: String) {
    #expect(AgentMessage.parse(message) == [.text("x", [])])
  }

  @Test("Bold and italic are kept, code and images are plain text")
  func emphasis() {
    #expect(
      AgentMessage.parse("a **b** *c*")
        == [.text("a ", []), .text("b", .bold), .text(" ", []), .text("c", .italic)])
    #expect(AgentMessage.parse("run `x`") == [.text("run x", [])])
    #expect(AgentMessage.plainText("![alt](https://e.com/i.png)") == "alt")
  }

  @Test("A message reads as plain text, links reduced to labels")
  func plainText() {
    #expect(
      AgentMessage.plainText("[Jean](mcp:person/1) in [AD81](https://archives.tarn.fr)")
        == "Jean in AD81")
  }

  @Test("Block syntax is kept as written")
  func blocks() {
    #expect(AgentMessage.plainText("# Title\n- item") == "# Title\n- item")
  }
}

@MainActor
@Suite("Mentions drawn")
struct AgentMessageTextTests {
  private struct Resolver: AgentMentionResolver {
    func resolve(_ mention: AgentMention, in task: AgentTask) -> AgentMentionResolution {
      switch mention.id {
      case "shown": .link("Jean Durand")
      case "withheld": .text("a living person")
      default: .unknown
      }
    }
    func open(_ mention: AgentMention, in task: AgentTask) {}
  }

  private var task: AgentTask {
    let store = AgentActivityStore()
    store.receive(AgentReport(task: "a", message: "m"))
    return store.task("a")!
  }

  @Test("The app's label wins, a withheld person is not named, an unknown id is unlinked")
  func resolution() {
    let message =
      "[J. D.](mcp:person/shown), [Marie Martin](mcp:person/withheld), [Ghost](mcp:person/nope)"
    let text = AgentMessageText.attributed(
      AgentMessage.parse(message), task: task, resolver: Resolver())
    #expect(String(text.characters) == "Jean Durand, a living person, Ghost")
    let links = text.runs.compactMap(\.link)
    #expect(links.map(\.absoluteString) == ["\(AgentMessageText.scheme):0"])
  }

  @Test("An https link whose scheme is written in capitals is still a web link")
  func capitalScheme() {
    let runs = AgentMessage.parse("[page](HTTPS://Example.com/x)")
    guard case .web(let url, _)? = runs.first else {
      Issue.record("Not a web link: \(runs)")
      return
    }
    #expect(url.scheme?.lowercased() == "https")
  }

  @Test("A web link is followed by its host")
  func host() {
    let text = AgentMessageText.plain(
      "[the register](https://archives.tarn.fr/r/12)", task: task, resolver: Resolver())
    #expect(text == "the register (archives.tarn.fr)")
  }
}
