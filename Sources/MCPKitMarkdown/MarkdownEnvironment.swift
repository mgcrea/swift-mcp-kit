import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// A change an app makes to every link in the Markdown under it, such as dropping the file
/// links of a remote session, whose paths open nothing here. Two rewrites are the same when
/// their ids are: the text is styled again only when the id changes.
public struct MarkdownLinkRewrite: Equatable, Sendable {
  private let id: any Hashable & Sendable
  public let rewrite: @Sendable (AttributedString) -> AttributedString

  public init(
    id: some Hashable & Sendable,
    rewrite: @escaping @Sendable (AttributedString) -> AttributedString
  ) {
    self.id = id
    self.rewrite = rewrite
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    AnyHashable(lhs.id) == AnyHashable(rhs.id)
  }
}

/// A search drawn over the Markdown under it: for each piece of text (its `findKey`), the
/// ranges that match and the current one. The app's find bar owns the query; this only draws.
public struct MarkdownFind {
  public typealias Matches = (all: [NSRange], current: NSRange?)

  #if os(macOS)
    /// NSColor is immutable once made, so the pair can be shared.
    public struct Colors: @unchecked Sendable {
      public var match: NSColor
      public var current: NSColor

      public init(match: NSColor, current: NSColor) {
        self.match = match
        self.current = current
      }

      /// Every match softly, the current one strongly.
      public static let standard = Colors(
        match: NSColor(name: nil) { appearance in
          appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.systemYellow.withAlphaComponent(0.28)
            : NSColor.systemYellow.withAlphaComponent(0.4)
        },
        current: NSColor(name: nil) { appearance in
          appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.systemOrange.withAlphaComponent(0.6)
            : NSColor.systemOrange.withAlphaComponent(0.55)
        })
    }

    public var colors: Colors
  #endif

  /// The matches in `text`, the string a view shows for the piece `key` names.
  public let ranges: (_ text: String, _ key: String) -> Matches?

  #if os(macOS)
    public init(colors: Colors = .standard, ranges: @escaping (String, String) -> Matches?) {
      self.colors = colors
      self.ranges = ranges
    }
  #else
    public init(ranges: @escaping (String, String) -> Matches?) {
      self.ranges = ranges
    }
  #endif
}

extension EnvironmentValues {
  @Entry public var markdownLinkRewrite: MarkdownLinkRewrite? = nil
  @Entry public var markdownFind: MarkdownFind? = nil
}
