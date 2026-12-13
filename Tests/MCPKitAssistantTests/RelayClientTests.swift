import Foundation
import Testing

@testable import MCPKitAssistant

struct RelayClientTests {
  @Test func readsTheBundleAndTheSystem() {
    let client = RelayClient(
      info: ["CFBundleShortVersionString": "1.4", "CFBundleVersion": "142"],
      processInfo: .processInfo)
    #expect(client.version == "1.4")
    #expect(client.build == "142")
    #expect(
      client.headers == ["X-App-Version": "1.4", "X-App-Build": "142", "X-OS-Version": client.os])
  }

  @Test func leavesOutWhatTheBundleDoesNotSay() {
    let client = RelayClient(info: [:], processInfo: .processInfo)
    #expect(client.headers.keys.sorted() == ["X-OS-Version"])
  }

  @Test func namesTheSystem() {
    let version = OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)
    let patched = OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 1)
    #if os(macOS)
      #expect(RelayClient.system(version, iOSAppOnMac: false) == "macOS 26.2")
      #expect(RelayClient.system(patched, iOSAppOnMac: false) == "macOS 26.2.1")
    #else
      #expect(RelayClient.system(version, iOSAppOnMac: false) == "iOS 26.2")
      #expect(RelayClient.system(version, iOSAppOnMac: true) == "iOS 26.2 (on Mac)")
    #endif
  }
}
