import SwiftUI

/// How much of a period's allowance is spent, as the relay counts it (`used` and `allowance` in
/// its `/v1/status` too), and the percentages the panel and an app's own plans sheet both show.
public struct AssistantAllowance: Equatable, Sendable, Decodable {
  public let used: Int
  public let allowance: Int

  public init(used: Int, allowance: Int) {
    self.used = used
    self.allowance = allowance
  }

  /// How much is spent, from 0 to 1.
  public var fraction: Double {
    guard allowance > 0 else { return 1 }
    return min(1, max(0, Double(used) / Double(allowance)))
  }

  /// 0 and 100 are kept for an allowance untouched or spent.
  public var usedPercent: Int {
    if fraction == 0 { return 0 }
    if fraction == 1 { return 100 }
    return min(99, max(1, Int((fraction * 100).rounded())))
  }

  public var remainingPercent: Int { 100 - usedPercent }
}

/// What is left of the allowance: a bar that empties, as a battery's does, and its figure. A
/// button where the app has plans to show.
struct AllowanceGauge: View {
  let allowance: AssistantAllowance
  /// "53% left" rather than "53%".
  var isSpelledOut = false
  let showPlans: (() -> Void)?

  var body: some View {
    if let showPlans {
      Button(action: showPlans) { content }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(localized("Allowance left"))
        .accessibilityValue(left)
        .accessibilityHint(localized("Show plans."))
        .accessibilityIdentifier("assistant.allowance")
    } else {
      content
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localized("Allowance left"))
        .accessibilityValue(left)
        .accessibilityIdentifier("assistant.allowance")
    }
  }

  private var content: some View {
    HStack(spacing: 6) {
      // Labelled, though the label is hidden, for the toolbar's overflow menu in a narrow window.
      Gauge(value: 1 - allowance.fraction) {
        Text(localized("Allowance left"))
      }
      .gaugeStyle(.accessoryLinearCapacity)
      .labelsHidden()
      .frame(width: 44)
      Text(isSpelledOut ? localized("\(left) left") : left)
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
        // Never shortened, so held back before it leaves the title no room.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
    .contentShape(Rectangle())
  }

  private var left: String { Self.percent(allowance.remainingPercent) }

  private var help: String {
    let used = Self.percent(allowance.usedPercent)
    let balance = localized("AI allowance: \(used) used, \(left) left.")
    guard showPlans != nil else { return balance }
    return balance + " " + localized("Show plans.")
  }

  static func percent(_ value: Int) -> String {
    (Double(value) / 100).formatted(.percent.precision(.fractionLength(0)))
  }
}
