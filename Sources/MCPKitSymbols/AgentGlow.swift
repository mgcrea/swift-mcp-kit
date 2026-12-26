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
@MainActor
@Observable
public final class AgentGlow<Item: Hashable & Sendable> {
  public struct Shown: Equatable, Sendable {
    public fileprivate(set) var items: Set<Item>
    /// Its time is over and it is going out by itself.
    public fileprivate(set) var isFading = false
    fileprivate var ends: ContinuousClock.Instant
  }

  public private(set) var shown: Shown?

  /// How long a change stays lit before it fades.
  @ObservationIgnored public var duration: Duration
  /// What takes `shown` out in its time. Not public: cancelled from outside, nothing would.
  @ObservationIgnored private(set) var expiry: Task<Void, Never>?

  public init(duration: Duration = .seconds(2)) { self.duration = duration }

  /// Lights `changed`, with what was lit `before` the write: an agent often makes one thing in
  /// several calls. A write that changed nothing the person can see gives what was lit the rest
  /// of its time and no more.
  public func light(_ changed: Set<Item>, after before: Shown? = nil) {
    guard !changed.isEmpty else {
      if shown == nil, let before, !before.isFading { show(before.items, until: before.ends) }
      return
    }
    show(changed.union(before?.items ?? []), until: .now + duration)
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

  /// Returns once nothing is lit any more, for a test to wait on.
  public func waitUntilOut() async {
    while let expiry, shown != nil { await expiry.value }
  }

  private func show(_ items: Set<Item>, until end: ContinuousClock.Instant) {
    shown = Shown(items: items, ends: end)
    expiry?.cancel()
    expiry = Task { [weak self] in
      try? await Task.sleep(until: end)
      guard !Task.isCancelled else { return }
      if self?.shown?.isFading == false { self?.shown?.isFading = true }
      try? await Task.sleep(for: AgentGlowLayer.fade)
      guard !Task.isCancelled else { return }
      self?.shown = nil
    }
  }
}
