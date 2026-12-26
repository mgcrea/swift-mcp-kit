import CoreGraphics
import QuartzCore
import Testing

@testable import MCPKitSymbols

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
