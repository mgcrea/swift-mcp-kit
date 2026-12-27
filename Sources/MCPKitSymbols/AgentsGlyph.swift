import SwiftUI

#if canImport(UIKit)
  import UIKit
#else
  import AppKit
#endif

/// The kit's own symbol for an app's assistant: the MCP server's triangle of nodes stood on its
/// base, a sparkle for its apex (`agents.sparkle`, drawn by `design/glyphs/gen.py`).
///
/// A module of its own, with nothing but SwiftUI under it, so that the toolbar's button
/// (`MCPKitUI`), the assistant's panel (`MCPKitAssistant`) and an app's own menu or window
/// draw the same glyph without one of them pulling in the other.
///
/// The sparkle takes the accent; the rest takes the foreground style around it, so
/// `.foregroundStyle(.secondary)` dims the lines and leaves the sparkle lit, and
/// `.foregroundStyle(.tint)` draws it all in the accent. Sized by `.font`, as any symbol.
public struct AgentsGlyph: View {
  private let fallback: String

  /// - Parameter fallback: The stock symbol drawn where the asset catalogue was not
  ///   compiled, as under `swift build`, rather than nothing at all.
  public init(fallback: String = "point.3.connected.trianglepath.dotted") {
    self.fallback = fallback
  }

  public var body: some View {
    if Self.isBundled {
      // Decorative: it always stands beside words, and its name is nothing to read out.
      Image(decorative: Self.name, bundle: .module)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.primary, .tint)
    } else {
      Image(systemName: fallback)
    }
  }

  static let name = "agents.sparkle"

  #if canImport(AppKit) && !targetEnvironment(macCatalyst)
    /// The symbol as AppKit holds it, a template image, for an `NSMenuItem` and for a Mac
    /// toolbar, which draws nothing for the SwiftUI image of a package's own symbol (Calque,
    /// macOS 27, 2026-12-19). Nil where the asset catalogue was not compiled.
    ///
    /// - Parameter pointSize: The symbol's size, as a font's; nil leaves AppKit's own, which
    ///   suits a menu and is small beside a toolbar's stock symbols.
    public static func nsImage(pointSize: CGFloat? = nil, weight: NSFont.Weight = .regular)
      -> NSImage?
    {
      guard var image = Bundle.module.image(forResource: name) else { return nil }
      if let pointSize {
        let sized = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        image = image.withSymbolConfiguration(sized) ?? image
      }
      image.isTemplate = true
      return image
    }
  #endif

  /// Whether this module's bundle holds the compiled symbol. Looked up once.
  static let isBundled: Bool = {
    #if canImport(UIKit)
      UIImage(named: name, in: .module, with: nil) != nil
    #else
      Bundle.module.image(forResource: name) != nil
    #endif
  }()
}
