import Foundation
import MCPKitLoopback
import Testing

@testable import MCPKitUI

/// The server's status on the toolbar's Assistant button, against the server's own button.
@Suite("The server's light on the Assistant button")
struct MCPStatusLightTests {
  private let activity = MCPActivity(lastServed: Date(timeIntervalSinceReferenceDate: 1))

  @Test("Nothing while the server is off, or only listens")
  func dark() {
    for status in [MCPStatus.unavailable, .off, .starting, .listening(port: 8795)] {
      #expect(status.assistantLight(activity) == nil)
    }
    #expect(MCPStatus.listening(port: 8795).light(activity) != nil)
  }

  @Test("The server's colour and words for an agent at work, one turned away and a failure")
  func lit() throws {
    for status in [
      MCPStatus.working(port: 8795), .turnedAway(port: 8795), .failed("The port is taken"),
    ] {
      let light = try #require(status.assistantLight(activity))
      #expect(light == status.light(activity))
      #expect(light.tint == status.tint)
      #expect(light.summary == status.summary)
      #expect(light.lastServed == activity.lastServed)
    }
  }
}
