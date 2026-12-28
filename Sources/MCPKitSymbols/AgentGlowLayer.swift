import Foundation
import QuartzCore

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// The light around what an agent just changed: a band of colour running along each outline,
/// laid over an app's canvas for as long as its `AgentGlow` shows something.
///
/// A Core Animation layer rather than a part of the app's drawing: the band moves, and moving
/// it there would draw the canvas again at every refresh. It also keeps it out of every export
/// and print, which draw the document alone.
@MainActor
public final class AgentGlowLayer {
  /// How long it takes to go out once its time is over.
  public nonisolated static let fade: Duration = .milliseconds(400)

  /// Whether the person asked for less motion: the colours then stay still.
  public static var systemReducesMotion: Bool {
    #if canImport(UIKit)
      UIAccessibility.isReduceMotionEnabled
    #else
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    #endif
  }

  /// To put over the canvas's own layer. A gradient, seen only through `line` and `halo`.
  public let layer: CALayer
  private let gradient = CAGradientLayer()
  private let mask = CALayer()
  private let halo = CAShapeLayer()
  private let line = CAShapeLayer()
  private var isFading = false

  static let haloWidth: CGFloat = 7
  private static let lineWidth: CGFloat = 2
  private static let sweepKey = "sweep"
  private static let opacityKey = "opacity"

  public init() {
    layer = gradient
    gradient.isHidden = true
    gradient.type = .axial
    gradient.startPoint = CGPoint(x: 0, y: 0)
    gradient.endPoint = CGPoint(x: 2, y: 2)
    gradient.mask = mask
    let shapes: [(CAShapeLayer, CGFloat, Float)] = [
      (halo, Self.haloWidth, 0.3), (line, Self.lineWidth, 1),
    ]
    for (shape, width, opacity) in shapes {
      shape.fillColor = nil
      shape.strokeColor = CGColor(gray: 0, alpha: 1)
      shape.lineWidth = width
      shape.lineJoin = .round
      shape.lineCap = .round
      shape.opacity = opacity
      mask.addSublayer(shape)
    }
  }

  /// Whether anything shows.
  public var isLit: Bool { !gradient.isHidden }
  /// Whether the colours are moving.
  public var isMoving: Bool { gradient.animation(forKey: Self.sweepKey) != nil }

  /// Called with every frame of the canvas, so the light stays on its items through a pan or a
  /// zoom. `path` holds the outlines in the coordinates of the canvas's layer, whose visible
  /// part is `bounds`; nil or empty puts the light out. The band goes from `accent`, the app's
  /// own, to `second` and back, and stays where it is while `isResting` (`AgentGlow.Shown`): it
  /// may wait there for hours.
  public func update(
    _ path: CGPath?, isFading: Bool, isResting: Bool = false, in bounds: CGRect, accent: CGColor,
    second: CGColor,
    contentsScale: CGFloat, reducesMotion: Bool = AgentGlowLayer.systemReducesMotion
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    // A path of one straight line is as wide as nothing, and is no less to be seen.
    guard let path, !path.isEmpty else { return hide() }
    let seen = path.boundingBox.insetBy(dx: -Self.haloWidth, dy: -Self.haloWidth)
      .intersection(bounds)
    guard !seen.isEmpty else { return hide() }

    // As wide as what is lit rather than the canvas, or a small item would show one colour.
    gradient.frame = seen
    mask.frame = gradient.bounds
    var offset = CGAffineTransform(translationX: -seen.minX, y: -seen.minY)
    let local = path.copy(using: &offset)
    for shape in [halo, line] {
      shape.frame = gradient.bounds
      shape.contentsScale = contentsScale
      shape.path = local
    }
    gradient.colors = [accent, second, accent, second, accent]

    if gradient.isHidden || self.isFading && !isFading { appear() }
    if isFading, !self.isFading { fadeOut() }
    self.isFading = isFading
    sweep(!reducesMotion && !isResting)
  }

  private func appear() {
    // From where a fade cut short had got to, not from nothing again.
    let shown = gradient.isHidden ? 0 : gradient.presentation()?.opacity ?? 0
    gradient.isHidden = false
    gradient.opacity = 1
    let opacity = CABasicAnimation(keyPath: "opacity")
    opacity.fromValue = shown
    opacity.duration = 0.15
    gradient.add(opacity, forKey: Self.opacityKey)
  }

  /// Asked with every frame, as Reduce Motion can be turned on while something is lit.
  private func sweep(_ moves: Bool) {
    guard moves != isMoving else { return }
    guard moves else { return gradient.removeAnimation(forKey: Self.sweepKey) }
    // The colours come round twice over the gradient's length, so a shift of half of it ends
    // on the picture it began with.
    let start = CABasicAnimation(keyPath: "startPoint")
    start.fromValue = CGPoint(x: -1, y: -1)
    start.toValue = CGPoint(x: 0, y: 0)
    let end = CABasicAnimation(keyPath: "endPoint")
    end.fromValue = CGPoint(x: 1, y: 1)
    end.toValue = CGPoint(x: 2, y: 2)
    let sweep = CAAnimationGroup()
    sweep.animations = [start, end]
    sweep.duration = 1.6
    sweep.repeatCount = .infinity
    gradient.add(sweep, forKey: Self.sweepKey)
  }

  private func fadeOut() {
    let opacity = CABasicAnimation(keyPath: "opacity")
    opacity.fromValue = 1
    opacity.duration = Self.fade / .seconds(1)
    gradient.opacity = 0
    gradient.add(opacity, forKey: Self.opacityKey)
  }

  private func hide() {
    guard !gradient.isHidden else { return }
    gradient.isHidden = true
    gradient.removeAllAnimations()
    isFading = false
  }
}
