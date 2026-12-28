import SwiftUI

extension View {
  /// The light round this view while an agent's change to any of `items` is lit in `glow`: a
  /// row of a list or a form, beside the canvas that lights the same change.
  ///
  /// `outset` is how far outside the view the line runs: further at the sides, since rows stand
  /// close over one another. Its halo goes a few points further.
  public func agentGlow<Item>(
    _ items: Set<Item>, in glow: AgentGlow<Item>?, accent: Color, second: Color,
    cornerRadius: CGFloat = 6,
    outset: CGSize = CGSize(width: 8, height: 2)
  ) -> some View {
    modifier(
      AgentGlowOutline(
        items: items, glow: glow, accent: accent, second: second, cornerRadius: cornerRadius,
        outset: outset))
  }
}

/// Reads the glow in a body of its own, so a light coming and going evaluates this and not the
/// view it is round.
private struct AgentGlowOutline<Item: Hashable & Sendable>: ViewModifier {
  let items: Set<Item>
  let glow: AgentGlow<Item>?
  let accent: Color
  let second: Color
  let cornerRadius: CGFloat
  let outset: CGSize

  @Environment(\.self) private var environment
  @Environment(\.accessibilityReduceMotion) private var reducesMotion

  func body(content: Content) -> some View {
    content.overlay {
      if let shown = glow?.shown, !shown.items.isDisjoint(with: items) {
        AgentGlowFrame(
          isFading: shown.isFading, isResting: shown.isResting, reducesMotion: reducesMotion,
          accent: accent.resolve(in: environment).cgColor,
          second: second.resolve(in: environment).cgColor, cornerRadius: cornerRadius
        )
        .padding(.horizontal, -(outset.width + AgentGlowLayer.haloWidth / 2))
        .padding(.vertical, -(outset.height + AgentGlowLayer.haloWidth / 2))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
    }
  }
}

/// `AgentGlowLayer` along a rounded rectangle just inside the view, which its halo then fills.
struct AgentGlowFrame {
  var isFading: Bool
  var isResting: Bool
  var reducesMotion: Bool
  var accent: CGColor
  var second: CGColor
  var cornerRadius: CGFloat

  @MainActor
  fileprivate func place(_ glow: AgentGlowLayer, in bounds: CGRect, scale: CGFloat) {
    let line = bounds.insetBy(
      dx: AgentGlowLayer.haloWidth / 2, dy: AgentGlowLayer.haloWidth / 2)
    let radius = min(cornerRadius, line.width / 2, line.height / 2)
    glow.update(
      line.isEmpty
        ? nil
        : CGPath(roundedRect: line, cornerWidth: radius, cornerHeight: radius, transform: nil),
      isFading: isFading, isResting: isResting, in: bounds, accent: accent, second: second,
      contentsScale: scale, reducesMotion: reducesMotion)
  }
}

#if canImport(UIKit)
  import UIKit

  extension AgentGlowFrame: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host() }
    func updateUIView(_ view: Host, context: Context) { view.shown = self }

    final class Host: UIView {
      let glow = AgentGlowLayer()
      var shown: AgentGlowFrame? { didSet { place() } }

      override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(glow.layer)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("made in code only") }

      override func layoutSubviews() {
        super.layoutSubviews()
        place()
      }

      private func place() {
        shown?.place(glow, in: bounds, scale: traitCollection.displayScale)
      }
    }
  }
#elseif canImport(AppKit)
  import AppKit

  extension AgentGlowFrame: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) { view.shown = self }

    final class Host: NSView {
      let glow = AgentGlowLayer()
      var shown: AgentGlowFrame? { didSet { place() } }

      override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(glow.layer)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("made in code only") }

      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func layout() {
        super.layout()
        place()
      }

      override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        place()
      }

      private func place() {
        shown?.place(glow, in: bounds, scale: window?.backingScaleFactor ?? 2)
      }
    }
  }
#endif
