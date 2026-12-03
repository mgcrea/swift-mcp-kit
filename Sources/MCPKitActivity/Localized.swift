import Foundation

/// Looks a string up in **this module's** catalog, as `MCPKitUI`'s `localized` does and for the
/// same reason: a literal handed to SwiftUI inside a package resolves in the host app's bundle,
/// which has none of these keys. Entries are written by hand and checked by
/// `MCPKitUILocalizationTests`.
func localized(_ key: String.LocalizationValue) -> String {
  String(localized: key, bundle: .module)
}
