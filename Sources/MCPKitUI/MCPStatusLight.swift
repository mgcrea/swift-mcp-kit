import MCPKitLoopback
import MCPKitSymbols
import SwiftUI

extension MCPStatus {
  /// The status as the toolbar's Assistant button shows it (`AssistantToolbarToggle` in
  /// `MCPKitAssistant`), the server's own button being in the conversation's header: an agent at
  /// work, one turned away, the server failed. Nil while it only listens, which there would read
  /// as the assistant being online.
  public func assistantLight(_ activity: MCPActivity) -> AgentsLight? {
    if case .listening = self { return nil }
    return light(activity)
  }

  /// The status as the server's own button shows it.
  func light(_ activity: MCPActivity) -> AgentsLight? {
    tint.map { AgentsLight(tint: $0, summary: summary, lastServed: activity.lastServed) }
  }
}
