import Foundation
import Testing

@testable import MCPKit

@Suite("Agent reports and the progress tool")
struct AgentReportTests {
  private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private let tree = AgentTarget(name: "tree", description: "The tree.")

  private func parse(
    _ arguments: JSONValue, target: AgentTarget? = nil
  ) throws(AgentReport.Refusal) -> AgentReport {
    try AgentReport.parse(arguments: arguments, target: target, now: now, mint: { "minted01" })
  }

  @Test("A first report mints its task and keeps what it said")
  func firstReport() throws {
    let report = try parse(
      [
        "title": "  Find the parents of Jean  ", "message": "Searching AD81.", "step": 1,
        "total": 8,
      ])
    #expect(report.task == "minted01")
    #expect(report.title == "Find the parents of Jean")
    #expect(report.message == "Searching AD81.")
    #expect(report.step == 1 && report.total == 8)
    #expect(report.state == .working)
    #expect(report.source == .loopback)
    #expect(report.date == now)
  }

  @Test("A later report keeps the task it names, even one never seen")
  func laterReport() throws {
    let report = try parse(["task": "a91c-2_x", "message": "Done.", "state": "done"])
    #expect(report.task == "a91c-2_x")
    #expect(report.state == .done)
  }

  @Test("A whole number sent as a double is taken")
  func wholeDouble() throws {
    #expect(try parse(["message": "m", "step": 2.0, "total": 3.0]).step == 2)
  }

  @Test(
    "A bad call is refused, naming its field",
    arguments: [
      (JSONValue.object([:]), "'message'"),
      (["message": "   "], "'message'"),
      (["message": .string(String(repeating: "x", count: 501))], "'message'"),
      (["message": "m", "title": .string(String(repeating: "x", count: 121))], "'title'"),
      (["message": "m", "task": "has space"], "'task'"),
      (["message": "m", "task": .string(String(repeating: "a", count: 65))], "'task'"),
      (["message": "m", "task": 12], "'task'"),
      (["message": "m", "step": 5, "total": 3], "'step'"),
      (["message": "m", "step": -1], "'step'"),
      (["message": "m", "total": 0], "'total'"),
      (["message": "m", "step": 1.5], "'step'"),
      (["message": "m", "state": "paused"], "'state'"),
      (["message": 3], "'message'"),
    ] as [(JSONValue, String)])
  func refusals(arguments: JSONValue, field: String) {
    #expect {
      _ = try parse(arguments)
    } throws: { error in
      (error as? AgentReport.Refusal)?.message.contains(field) == true
    }
  }

  @Test("The target is read under the app's name for it, and only when it has one")
  func target() throws {
    #expect(try parse(["message": "m", "tree": "Durand"], target: tree).target == "Durand")
    #expect(try parse(["message": "m", "tree": "Durand"]).target == nil)
    #expect(try parse(["message": "m"], target: tree).target == nil)
  }

  @Test("Task ids")
  func taskIDs() {
    #expect(AgentReport.isValidTaskID("a91c"))
    #expect(!AgentReport.isValidTaskID(""))
    #expect(!AgentReport.isValidTaskID("é"))
    #expect(!AgentReport.isValidTaskID("a\nb"))
    let minted = AgentReport.mintTaskID()
    #expect(minted.count == 8 && AgentReport.isValidTaskID(minted))
  }

  // MARK: The tool

  private func table(
    delivery: AgentReportDelivery = .shown, received: Received = Received(),
    sinkError: (any Error)? = nil
  ) -> ToolTable {
    var table = ToolTable()
    table.addProgressTool(
      prefix: "app", target: tree, mentionKinds: ["person": "a person's id"]
    ) { report in
      if let sinkError { throw sinkError }
      received.append(report)
      return delivery
    }
    return table
  }

  final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [AgentReport] = []
    func append(_ report: AgentReport) { lock.withLock { stored.append(report) } }
    var reports: [AgentReport] { lock.withLock { stored } }
  }

  @Test("Listed with writes off, read-only, and its schema names the app's target")
  func listing() throws {
    let listed = table().listing(allowWrites: false)
    let tool = try #require(listed.first { $0.name == "app_report_progress" })
    #expect(tool.gate == .always)
    #expect(tool.annotations.readOnlyHint)
    #expect(tool.properties["tree"] != nil)
    #expect(tool.required == ["message"])
    #expect(tool.description.contains("mcp:person/<a person's id>"))
  }

  @Test("Without a target, the schema has no such field")
  func noTarget() {
    var table = ToolTable()
    table.addProgressTool(prefix: "app") { _ in .shown }
    let tool = table.tool(named: "app_report_progress")
    #expect(
      tool?.properties.keys.sorted() == ["message", "state", "step", "task", "title", "total"])
  }

  @Test("A call reaches the sink and answers with the task")
  func call() async {
    let received = Received()
    let result = await table(received: received).call(
      name: "app_report_progress", arguments: ["message": "Searching.", "tree": "Durand"],
      allowWrites: false)
    #expect(!result.isError)
    let report = received.reports.first
    #expect(report?.target == "Durand")
    #expect(result.structuredContent?["task"]?.stringValue == report?.task)
    #expect(result.structuredContent?["shown"] == .bool(true))
  }

  @Test("Reports turned off say so, so the agent stops")
  func hidden() async {
    let result = await table(delivery: .hidden).call(
      name: "app_report_progress", arguments: ["message": "m"], allowWrites: true)
    #expect(result.structuredContent?["shown"] == .bool(false))
    #expect(result.text.contains("do not report again"))
  }

  @Test("A bad call and a sink's refusal come back as tool errors")
  func errors() async {
    let bad = await table().call(
      name: "app_report_progress", arguments: ["message": "m", "state": "paused"],
      allowWrites: false)
    #expect(bad.isError && bad.text.contains("'state'"))

    let refused = await table(sinkError: AgentReport.Refusal("No tree is named 'X'.")).call(
      name: "app_report_progress", arguments: ["message": "m", "tree": "X"], allowWrites: false)
    #expect(refused.isError && refused.text == "No tree is named 'X'.")
  }

  @Test("The instructions name the tool")
  func instructions() {
    #expect(
      AgentReport.instructions(toolName: "app_report_progress").contains("app_report_progress"))
  }
}
