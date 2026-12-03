import SwiftUI

extension View {
  /// Calls `turn` with 1 for a swipe to the next page and -1 for the previous one: a
  /// two-finger swipe on the Mac's trackpad, a finger's on a touch screen. Once per gesture,
  /// and only for a gesture that starts mostly sideways over this view: anything else, a
  /// scroll or a pinch meant for what lies under the card, goes on to it untouched.
  func horizontalSwipe(enabled: Bool, turn: @escaping (Int) -> Void) -> some View {
    modifier(HorizontalSwipe(isEnabled: enabled, turn: turn))
  }
}

private struct HorizontalSwipe: ViewModifier {
  let isEnabled: Bool
  let turn: (Int) -> Void

  func body(content: Content) -> some View {
    #if os(macOS)
      content.background {
        if isEnabled { SwipeCatcher(turn: turn) }
      }
    #else
      content.simultaneousGesture(
        DragGesture(minimumDistance: 24).onEnded { value in
          let along = value.translation.width
          guard isEnabled, abs(along) > 60, abs(along) > 2 * abs(value.translation.height)
          else { return }
          turn(along < 0 ? 1 : -1)
        })
    #endif
  }
}

#if os(macOS)
  import AppKit

  /// Watches the window's scroll events for a trackpad swipe over its own frame. Not in the
  /// responder chain (it never takes a hit), so it sees a scroll without standing between it
  /// and the view under the card.
  private struct SwipeCatcher: NSViewRepresentable {
    let turn: (Int) -> Void

    func makeNSView(context: Context) -> SwipeView {
      let view = SwipeView()
      view.turn = turn
      return view
    }

    func updateNSView(_ view: SwipeView, context: Context) {
      view.turn = turn
    }

    static func dismantleNSView(_ view: SwipeView, coordinator: ()) {
      view.stopWatching()
    }
  }

  final class SwipeView: NSView {
    var turn: (Int) -> Void = { _ in }

    /// What the gesture under way turned out to be.
    private enum Gesture {
      case none
      case undecided(x: CGFloat, y: CGFloat)
      /// Sideways over the card: its events are the card's, momentum included.
      case swipe(x: CGFloat, turned: Bool)
      /// Anything else: left to the views under the card.
      case other
    }

    private var gesture = Gesture.none
    private var monitor: Any?

    /// The distance, in points, a gesture travels before it is read as one way or the other,
    /// and the distance a swipe travels before it turns the page.
    static let decision: CGFloat = 10
    static let threshold: CGFloat = 40

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stopWatching()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
        // AppKit calls a local monitor on the main thread, with an event of that thread's.
        nonisolated(unsafe) let event = event
        let taken = MainActor.assumeIsolated { self?.takes(event) ?? false }
        return taken ? nil : event
      }
    }

    func stopWatching() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    /// Whether the swipe takes the event, which then goes no further.
    private func takes(_ event: NSEvent) -> Bool {
      // A wheel's clicks have no phase: they are never a swipe.
      guard event.window === window, event.hasPreciseScrollingDeltas else { return false }
      if !event.momentumPhase.isEmpty {
        // The glide after the fingers lift belongs to whoever had the gesture.
        guard case .swipe = gesture else { return false }
        if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
          gesture = .none
        }
        return true
      }
      if event.phase.contains(.began) {
        let point = convert(event.locationInWindow, from: nil)
        gesture = bounds.contains(point) ? .undecided(x: 0, y: 0) : .other
      }
      let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
      defer {
        // A swipe keeps the momentum that follows; anything else is over.
        if ended, case .swipe = gesture {} else if ended { gesture = .none }
      }
      switch gesture {
      case .none, .other:
        return false
      case .undecided(let x, let y):
        let x = x + event.scrollingDeltaX
        let y = y + event.scrollingDeltaY
        if abs(x) >= Self.decision, abs(x) > 2 * abs(y) {
          gesture = .swipe(x: x, turned: false)
          return advance(by: 0)
        }
        if abs(y) >= Self.decision || abs(x) >= Self.decision {
          gesture = .other
          return false
        }
        gesture = .undecided(x: x, y: y)
        return false
      case .swipe:
        return advance(by: event.scrollingDeltaX)
      }
    }

    /// Adds to the swipe's travel and turns the page once it is far enough; true, since a swipe
    /// keeps its events.
    private func advance(by delta: CGFloat) -> Bool {
      guard case .swipe(let x, let turned) = gesture else { return true }
      let travel = x + delta
      if !turned, abs(travel) >= Self.threshold {
        gesture = .swipe(x: travel, turned: true)
        // Content follows the fingers, as in a scroll view: leftwards brings the next page.
        turn(travel < 0 ? 1 : -1)
      } else {
        gesture = .swipe(x: travel, turned: turned)
      }
      return true
    }
  }
#endif
