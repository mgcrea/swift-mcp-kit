import Foundation

/// Looks a string up in **this module's** catalog, as `MCPKitUI`'s `localized` does and for
/// the same reason: a literal handed to SwiftUI inside a package resolves against the host
/// app's bundle and draws English. Entries are written by hand; `MCPKitUILocalizationTests`
/// holds the catalog to the call sites.
func localized(_ key: String.LocalizationValue) -> String {
  String(localized: key, bundle: .module)
}
