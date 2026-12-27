import Foundation
import MCPKit
import Testing

@testable import MCPKitAssistant

@Suite("The allowance the panel shows")
@MainActor
struct AssistantAllowanceTests {
  @Test(
    "0 and 100 are kept for an allowance untouched or spent",
    arguments: [(0, 0), (1, 1), (5491, 18), (29999, 99), (30000, 100), (31000, 100)])
  func percentages(used: Int, expected: Int) {
    let allowance = AssistantAllowance(used: used, allowance: 30000)
    #expect(allowance.usedPercent == expected)
    #expect(allowance.remainingPercent == 100 - expected)
  }

  @Test("No allowance at all has nothing left")
  func none() {
    #expect(AssistantAllowance(used: 0, allowance: 0).remainingPercent == 0)
  }

  @Test(
    "No balance stands beside a refusal for want of a subscription",
    arguments: [
      RelayError.Code.noSubscription, .trialEnded,
    ])
  func refused(code: RelayError.Code) async throws {
    struct Refusing: RelayTransport {
      let code: RelayError.Code
      func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: RelayError(code: code, message: "")) }
      }
    }
    let session = AssistantSession(
      configuration: AssistantConfiguration(app: "panel", appName: "Test", instructions: ""),
      transport: Refusing(code: code), tools: ToolTable())
    let panel = AssistantPanel(session: session)
      .allowance(AssistantAllowance(used: 47, allowance: 100))
    #expect(panel.balance != nil)
    session.send("Who is Marie?")
    while session.isWorking { try await Task.sleep(for: .milliseconds(2)) }
    #expect(panel.balance == nil)
    session.clearError()
    #expect(panel.balance != nil)
  }

  @Test("The relay's status is read as it is sent")
  func decodes() throws {
    let status = Data(#"{"used": 47, "allowance": 100, "plan": "plus"}"#.utf8)
    #expect(
      try JSONDecoder().decode(AssistantAllowance.self, from: status)
        == AssistantAllowance(used: 47, allowance: 100))
  }

  @Test("The session's balance until the app gives its own, which stands even when it has none")
  func source() async throws {
    struct Answering: RelayTransport {
      func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
        AsyncThrowingStream { continuation in
          continuation.yield(.usage(used: 3, allowance: 100))
          continuation.finish()
        }
      }
    }
    let session = AssistantSession(
      configuration: AssistantConfiguration(app: "panel", appName: "Test", instructions: ""),
      transport: Answering(), tools: ToolTable())
    let panel = AssistantPanel(session: session)
    #expect(panel.balance == nil)
    session.send("Who is Marie?")
    while session.isWorking { try await Task.sleep(for: .milliseconds(2)) }
    #expect(panel.balance == AssistantAllowance(used: 3, allowance: 100))
    let app = AssistantAllowance(used: 47, allowance: 100)
    #expect(panel.allowance(app).balance == app)
    #expect(panel.allowance(nil).balance == nil)
    #expect(panel.allowance(AssistantAllowance(used: 0, allowance: 0)).balance == nil)
  }
}
