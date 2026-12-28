import Foundation
import Observation

/// What an agent just changed in a document, lit for a moment so the person sees where it
/// worked: how long, what a second change adds, and what puts it out. `AgentGlowLayer` draws
/// it; the app says which of its items changed and where their outlines run.
///
/// An app lights a write in two steps, since its own edit path clears the glow as it clears it
/// for a person's edit:
///
///     let before = glow.shown
///     try write()                      // calls glow.clear(), as every edit does
///     glow.light(changed, after: before)
///
/// With `waitsToBeSeen(_:)` on the window's document view, what changes while the person is in
/// another app or the window is hidden stays lit until they come back, and has its time then.
@MainActor
@Observable
public final class AgentGlow<Item: Hashable & Sendable> {
  public struct Shown: Equatable, Sendable {
    public fileprivate(set) var items: Set<Item>
    /// Its time is over and it is going out by itself.
    public fileprivate(set) var isFading = false
    /// Its time went by with nobody looking: lit still, the colours at rest, until somebody is.
    public fileprivate(set) var isResting = false
    /// Changed with nobody looking, so owed its whole time once somebody is.
    fileprivate var isUnseen = false
    fileprivate var ends: ContinuousClock.Instant
  }

  public private(set) var shown: Shown?

  /// How long a change stays lit before it fades.
  @ObservationIgnored public var duration: Duration
  /// Whether the person can see the window: `waitsToBeSeen(_:)` keeps it. Left true, a change
  /// goes out in its time whether anybody looked or not.
  @ObservationIgnored public var isWatched = true {
    didSet {
      guard isWatched, !oldValue, let shown, shown.isUnseen else { return }
      show(shown.items, until: .now + duration)
    }
  }
  /// The views `waitsToBeSeen(_:)` put in sight. By view, since one made again in another's
  /// place can come before the other is gone, whose going must not say nobody is looking.
  @ObservationIgnored private var viewsInSight: Set<ObjectIdentifier> = []
  /// What takes `shown` out in its time. Not public: cancelled from outside, nothing would.
  @ObservationIgnored private(set) var expiry: Task<Void, Never>?

  public init(duration: Duration = .seconds(2)) { self.duration = duration }

  /// Lights `changed`, with what was lit `before` the write: an agent often makes one thing in
  /// several calls. A write that changed nothing the person can see gives what was lit the rest
  /// of its time and no more.
  public func light(_ changed: Set<Item>, after before: Shown? = nil) {
    guard !changed.isEmpty else {
      guard shown == nil, let before, !before.isFading else { return }
      // Seen since it was read, an unseen one starts the time it was owed.
      let isSeenNow = before.isUnseen && isWatched
      show(
        before.items, until: isSeenNow ? .now + duration : before.ends,
        isUnseen: before.isUnseen && !isWatched, isResting: before.isResting && !isWatched)
      return
    }
    // What was seen before the person left does not wait for them with what was not.
    let joins = before.map { isWatched || $0.isUnseen } ?? false
    show(
      joins ? changed.union(before?.items ?? []) : changed, until: .now + duration,
      isUnseen: !isWatched)
  }

  /// Out at once: the person edited, undid, or looks at something else.
  public func clear() {
    guard shown != nil else { return }
    expiry?.cancel()
    expiry = nil
    shown = nil
  }

  /// Out by fading, its time cut short.
  public func fade() {
    guard let shown, !shown.isFading else { return }
    show(shown.items, until: .now)
    self.shown?.isFading = true
  }

  func view(_ view: ObjectIdentifier, isInSight: Bool) {
    if isInSight { viewsInSight.insert(view) } else { viewsInSight.remove(view) }
    isWatched = !viewsInSight.isEmpty
  }

  /// Returns once nothing is lit any more, or what is lit waits for somebody to look, for a
  /// test to wait on.
  public func waitUntilOut() async {
    while let expiry, shown != nil { await expiry.value }
  }

  private func show(
    _ items: Set<Item>, until end: ContinuousClock.Instant, isUnseen: Bool = false,
    isResting: Bool = false
  ) {
    shown = Shown(items: items, isResting: isResting, isUnseen: isUnseen, ends: end)
    expiry?.cancel()
    expiry = Task { [weak self] in
      try? await Task.sleep(until: end)
      guard !Task.isCancelled else { return }
      if self?.rest() == true { return }
      if self?.shown?.isFading == false { self?.shown?.isFading = true }
      try? await Task.sleep(for: AgentGlowLayer.fade)
      guard !Task.isCancelled else { return }
      self?.shown = nil
    }
  }

  /// Keeps what nobody has seen, its time over, and says whether it did.
  private func rest() -> Bool {
    guard let shown, shown.isUnseen, !shown.isFading else { return false }
    if !shown.isResting { self.shown?.isResting = true }
    expiry = nil
    return true
  }
}
