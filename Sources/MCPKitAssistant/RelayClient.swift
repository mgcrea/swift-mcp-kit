import Foundation

/// Which build of the app asks the relay, and on what system: the relay keeps them with each
/// turn so its console can tell one release's turns from another's. Sent as headers
/// (`X-App-Version`, `X-App-Build`, `X-OS-Version`), never in the turn itself.
public struct RelayClient: Sendable, Equatable {
  /// The marketing version, `CFBundleShortVersionString` ("1.4").
  public var version: String?
  /// The build, `CFBundleVersion` ("142").
  public var build: String?
  /// The system and its version: "macOS 26.2", "iOS 26.2", "iOS 26.2 (on Mac)".
  public var os: String

  public init(version: String?, build: String?, os: String) {
    self.version = version
    self.build = build
    self.os = os
  }

  /// The running app's.
  public static let current = RelayClient(
    info: Bundle.main.infoDictionary ?? [:], processInfo: .processInfo)

  init(info: [String: Any], processInfo: ProcessInfo) {
    self.init(
      version: info["CFBundleShortVersionString"] as? String,
      build: info["CFBundleVersion"] as? String,
      os: Self.system(
        processInfo.operatingSystemVersion, iOSAppOnMac: processInfo.isiOSAppOnMac))
  }

  static func system(_ version: OperatingSystemVersion, iOSAppOnMac: Bool) -> String {
    var number = "\(version.majorVersion).\(version.minorVersion)"
    if version.patchVersion > 0 { number += ".\(version.patchVersion)" }
    #if os(macOS)
      return "macOS \(number)"
    #else
      // An iPhone or iPad app on a Mac reports the Mac's iOS-equivalent version.
      return iOSAppOnMac ? "iOS \(number) (on Mac)" : "iOS \(number)"
    #endif
  }

  /// The headers, leaving out what the bundle does not say.
  var headers: [String: String] {
    var headers = ["X-OS-Version": os]
    if let version { headers["X-App-Version"] = version }
    if let build { headers["X-App-Build"] = build }
    return headers
  }
}
