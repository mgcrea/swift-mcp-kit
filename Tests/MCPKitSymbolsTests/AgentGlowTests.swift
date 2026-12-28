import CoreGraphics
import Foundation
import QuartzCore
import Testing

@testable import MCPKitSymbols

#if canImport(AppKit)
  import AppKit
#endif

@MainActor
@Suite("What an agent changed, lit")
struct AgentGlowTests {

  // MARK: How long

  @Test func aChangeIsLit_thenGoesByItself() async {
    let glow = AgentGlow<Int>(duration: .milliseconds(10))
    glow.light([1])
    #expect(glow.shown?.items == [1])
    await glow.expiry?.value
    #expect(glow.shown == nil)
  }

  /// The app's own edit path clears the glow for an agent's write as for a person's edit, and
  /// what was lit before it stays with what it changed.
  @Test func changesCloseTogether_shareOneGlow() {
    let glow = AgentGlow<Int>(duration: .seconds(60))
    glow.light([1])
    let before = glow.shown
    glow.clear()
    glow.light([2], after: before)
    #expect(glow.shown?.items == [1, 2])
    glow.clear()
  }

  @Test func aChangeThatShowsNothing_givesTheRestOfItsTimeAndNoMore() {
    let glow = AgentGlow<Int>(duration: .seconds(60))
    glow.light([], after: nil)
    #expect(glow.shown == nil)
    glow.light([1])
    let before = glow.shown
    glow.light([], after: before)
    #expect(glow.shown == before)
    glow.clear()
    glow.light([], after: before)
    #expect(glow.shown == before)

    glow.fade()
    let fading = glow.shown
    glow.clear()
    glow.light([], after: fading)
    #expect(glow.shown == nil)
  }

  @Test func aChangeWhileItFades_lightsItAgain() {
    let glow = AgentGlow<Int>(duration: .seconds(60))
    glow.light([1])
    glow.fade()
    #expect(glow.shown?.isFading == true)
    let fading = glow.expiry
    glow.light([2], after: glow.shown)
    #expect(fading?.isCancelled == true)
    #expect(glow.shown?.items == [1, 2])
    #expect(glow.shown?.isFading == false)
    glow.clear()
  }

  @Test func clearing_putsItOutAtOnce() {
    let glow = AgentGlow<Int>(duration: .seconds(60))
    glow.light([1])
    let expiry = glow.expiry
    glow.clear()
    #expect(glow.shown == nil)
    #expect(expiry?.isCancelled == true)
  }

  // MARK: With nobody looking

  @Test func aChangeNobodySaw_restsUntilSomebodyLooks() async {
    let glow = AgentGlow<Int>(duration: .milliseconds(10))
    glow.isWatched = false
    glow.light([1])
    #expect(glow.shown?.isResting == false)
    await glow.expiry?.value
    #expect(glow.shown?.items == [1])
    #expect(glow.shown?.isResting == true)
    // It would wait here for ever, were a light at rest one that is still going out.
    await glow.waitUntilOut()
    #expect(glow.shown != nil)

    glow.isWatched = true
    #expect(glow.shown?.isResting == false)
    await glow.waitUntilOut()
    #expect(glow.shown == nil)
  }

  /// Back before its time was over, the person still has all of it to look.
  @Test func whoeverComesBackEarly_hasItsWholeTime() async throws {
    let glow = AgentGlow<Int>(duration: .milliseconds(20))
    glow.isWatched = false
    glow.light([1])
    let first = glow.expiry
    // Told apart from what was left of the first by being far longer.
    glow.duration = .seconds(60)
    glow.isWatched = true
    #expect(first?.isCancelled == true)
    try await Task.sleep(for: .milliseconds(60))
    #expect(glow.shown?.items == [1])
    #expect(glow.shown?.isFading == false)
    #expect(glow.shown?.isResting == false)
    glow.clear()
  }

  /// Seen, and the person gone since: it does not wait to be seen again.
  @Test func aChangeAlreadySeen_goesInItsTime() async {
    let glow = AgentGlow<Int>(duration: .milliseconds(10))
    glow.light([1])
    let lit = glow.shown
    glow.isWatched = false
    #expect(glow.shown == lit)
    await glow.waitUntilOut()
    #expect(glow.shown == nil)
    glow.isWatched = true
    #expect(glow.shown == nil)
  }

  @Test func aChangeAlreadySeen_doesNotWaitWithOneThatWasNot() {
    let glow = AgentGlow<Int>(duration: .seconds(60))
    glow.light([1])
    let seen = glow.shown
    glow.isWatched = false
    glow.clear()
    glow.light([2], after: seen)
    #expect(glow.shown?.items == [2])
    glow.clear()
  }

  /// A view let go as it leaves its window still says so.
  @Test func aViewTakenAway_isOutOfSight() async {
    let glow = AgentGlow<Int>()
    var out: [Bool] = []
    #if canImport(AppKit)
      let window = NSWindow(
        contentRect: canvas, styleMask: [.borderless], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      autoreleasepool {
        let watcher = AgentGlowWatch.Watcher()
        watcher.watch = AgentGlowWatch(glow: ObjectIdentifier(glow), isCovered: false) {
          out.append($1)
          glow.view($0, isInSight: $1)
        }
        window.contentView?.addSubview(watcher)
        watcher.removeFromSuperview()
      }
      for _ in 0..<100 where out.isEmpty { await Task.yield() }
      #expect(out == [false])
      #expect(!glow.isWatched)
    #endif
  }

  #if canImport(AppKit)
    /// The view that shows a document can be given another one.
    @Test func anotherDocumentInTheSameView_isWatchedInItsTurn() async {
      let (first, second) = (AgentGlow<Int>(), AgentGlow<Int>())
      func watch(_ glow: AgentGlow<Int>) -> AgentGlowWatch {
        AgentGlowWatch(glow: ObjectIdentifier(glow), isCovered: false) {
          glow.view($0, isInSight: $1)
        }
      }
      let watcher = AgentGlowWatch.Watcher()
      watcher.watch = watch(first)
      for _ in 0..<100 where first.isWatched { await Task.yield() }
      #expect(!first.isWatched)
      first.view(ObjectIdentifier(watcher), isInSight: true)
      watcher.watch = watch(second)
      #expect(!first.isWatched)
      for _ in 0..<100 where second.isWatched { await Task.yield() }
      #expect(!second.isWatched)
    }
  #endif

  @Test func everythingChangedMeanwhile_isLitTogether() async {
    let glow = AgentGlow<Int>(duration: .milliseconds(10))
    glow.isWatched = false
    glow.light([1])
    await glow.expiry?.value
    let before = glow.shown
    glow.clear()
    glow.light([2], after: before)
    #expect(glow.shown?.items == [1, 2])
    #expect(glow.shown?.isResting == false)
    await glow.expiry?.value

    // A write that shows nothing leaves it at rest, its colours not set going for nothing.
    let resting = glow.shown
    glow.clear()
    glow.light([], after: resting)
    #expect(glow.shown == resting)
    glow.clear()

    // And lights it for whoever came back while that write was on its way.
    glow.duration = .seconds(60)
    glow.isWatched = true
    glow.light([], after: resting)
    #expect(glow.shown?.items == [1, 2])
    #expect(glow.shown?.isResting == false)
    glow.clear()
  }

  @Test func atRest_itIsPutOutLikeAnyOther() async {
    let glow = AgentGlow<Int>(duration: .milliseconds(10))
    glow.isWatched = false
    glow.light([1])
    await glow.expiry?.value
    glow.clear()
    #expect(glow.shown == nil)
    glow.isWatched = true
    #expect(glow.shown == nil)

    glow.isWatched = false
    glow.light([1])
    await glow.expiry?.value
    #expect(glow.shown?.isResting == true)
    glow.fade()
    await glow.waitUntilOut()
    #expect(glow.shown == nil)
  }

  /// SwiftUI can make a view again before it takes the old one away.
  @Test func aViewMadeAgain_isStillInSight() {
    let glow = AgentGlow<Int>()
    let (old, new) = (NSObject(), NSObject())
    glow.view(ObjectIdentifier(old), isInSight: true)
    glow.view(ObjectIdentifier(new), isInSight: true)
    glow.view(ObjectIdentifier(old), isInSight: false)
    #expect(glow.isWatched)
    glow.view(ObjectIdentifier(new), isInSight: false)
    #expect(!glow.isWatched)
  }

  // MARK: How it looks

  private let canvas = CGRect(x: 0, y: 0, width: 400, height: 300)

  private func update(
    _ glow: AgentGlowLayer, _ rect: CGRect?, isFading: Bool = false, reducesMotion: Bool = false
  ) {
    glow.update(
      rect.map { CGPath(rect: $0, transform: nil) }, isFading: isFading, in: canvas,
      accent: CGColor(red: 1, green: 0, blue: 0, alpha: 1),
      second: CGColor(red: 0, green: 0, blue: 1, alpha: 1), contentsScale: 2,
      reducesMotion: reducesMotion)
  }

  @Test func theLayerCoversWhatIsLit_andNoMoreThanTheCanvas() {
    let glow = AgentGlowLayer()
    #expect(!glow.isLit)
    let item = CGRect(x: 100, y: 50, width: 40, height: 20)
    update(glow, item)
    #expect(glow.isLit)
    #expect(glow.layer.frame.contains(item))
    #expect(glow.layer.frame.width < 60)

    update(glow, CGRect(x: -5_000, y: -5_000, width: 10_000, height: 10_000))
    #expect(glow.layer.frame == canvas)
    update(glow, CGRect(x: 1_000, y: 50, width: 40, height: 20))
    #expect(!glow.isLit)
  }

  /// A wall seen end on, or an edge of a part: a path with no height.
  @Test func aStraightLineIsLit() {
    let glow = AgentGlowLayer()
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 10, y: 20))
    path.addLine(to: CGPoint(x: 90, y: 20))
    glow.update(
      path, isFading: false, in: canvas, accent: CGColor(gray: 0, alpha: 1),
      second: CGColor(gray: 1, alpha: 1), contentsScale: 2, reducesMotion: true)
    #expect(glow.isLit)
    #expect(glow.layer.frame.height > 0)
  }

  /// Turned on while something is lit, Reduce Motion stills it there and then.
  @Test func underReduceMotion_theColoursStayStill() {
    let glow = AgentGlowLayer()
    for reducesMotion in [false, true, false] {
      update(glow, CGRect(x: 0, y: 0, width: 40, height: 40), reducesMotion: reducesMotion)
      #expect(glow.isMoving != reducesMotion)
      #expect(glow.isLit)
    }
  }

  @Test func atRest_theColoursStayStill() {
    let glow = AgentGlowLayer()
    for isResting in [false, true, false] {
      glow.update(
        CGPath(rect: CGRect(x: 0, y: 0, width: 40, height: 40), transform: nil),
        isFading: false, isResting: isResting, in: canvas, accent: CGColor(gray: 0, alpha: 1),
        second: CGColor(gray: 1, alpha: 1), contentsScale: 2, reducesMotion: false)
      #expect(glow.isMoving != isResting)
      #expect(glow.isLit)
    }
  }

  /// Out, it leaves nothing for the display to animate.
  @Test func onceOut_nothingIsLeftRunning() {
    let glow = AgentGlowLayer()
    let item = CGRect(x: 0, y: 0, width: 40, height: 40)
    update(glow, item)
    update(glow, item, isFading: true)
    #expect(glow.isLit)
    #expect(glow.layer.opacity == 0)
    update(glow, nil)
    #expect(!glow.isLit)
    #expect(glow.layer.animationKeys() == nil)

    update(glow, item)
    #expect(glow.layer.opacity == 1)
  }
}
