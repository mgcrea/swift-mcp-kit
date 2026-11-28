import Foundation

#if os(macOS)
  import AppKit
#endif

/// LaunchServices and Finder, as far as this package asks them: where an app is installed,
/// which app a link opens in, and showing a config file in a Finder window.
///
/// `NSWorkspace` on the Mac. Under Mac Catalyst the class is marked unavailable, yet it is in
/// every Catalyst process, since AppKit draws the windows; UIKit has no way to ask any of
/// them, so the same methods are sent through the Objective-C runtime. Each takes one
/// object, which is what `perform(_:with:)` can carry.
enum Workspace {
  static func application(bundleIdentifier: String) -> URL? {
    #if os(macOS)
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    #elseif targetEnvironment(macCatalyst)
      send("URLForApplicationWithBundleIdentifier:", bundleIdentifier as NSString)
    #else
      nil
    #endif
  }

  /// The app LaunchServices opens `url` in, which for a custom scheme is whichever app claimed
  /// it: not necessarily the one that was meant to.
  static func application(toOpen url: URL) -> URL? {
    #if os(macOS)
      NSWorkspace.shared.urlForApplication(toOpen: url)
    #elseif targetEnvironment(macCatalyst)
      send("URLForApplicationToOpenURL:", url as NSURL)
    #else
      nil
    #endif
  }

  /// A Finder window with `url` selected.
  static func reveal(_ url: URL) {
    #if os(macOS)
      NSWorkspace.shared.activateFileViewerSelecting([url])
    #elseif targetEnvironment(macCatalyst)
      // Not `send`: this method returns nothing, so there is no object to take, and reading
      // the return register as one would be reading whatever was left in it.
      guard let shared = sharedWorkspace() else { return }
      _ = shared.perform(NSSelectorFromString("activateFileViewerSelectingURLs:"), with: [url])
    #endif
  }

  #if targetEnvironment(macCatalyst)
    private static func sharedWorkspace() -> NSObject? {
      guard let workspace = NSClassFromString("NSWorkspace") as AnyObject? else { return nil }
      return workspace.perform(NSSelectorFromString("sharedWorkspace"))?
        .takeUnretainedValue() as? NSObject
    }

    private static func send(_ selector: String, _ argument: NSObject) -> URL? {
      guard let shared = sharedWorkspace() else { return nil }
      return shared.perform(NSSelectorFromString(selector), with: argument)?
        .takeUnretainedValue() as? URL
    }
  #endif
}
