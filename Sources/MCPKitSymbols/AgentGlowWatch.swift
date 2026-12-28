import SwiftUI

extension View {
  /// Has `glow` wait for the person: what an agent changes while they are in another app, or the
  /// window this view is in is hidden or minimised, stays lit until they are back.
  ///
  /// For the view that shows the document, once a window. `isCovered` says something of the
  /// app's own hides it, as a sheet the assistant is in does on an iPhone.
  public func waitsToBeSeen<Item>(_ glow: AgentGlow<Item>, isCovered: Bool = false) -> some View {
    background {
      AgentGlowWatch(glow: ObjectIdentifier(glow), isCovered: isCovered) {
        glow.view($0, isInSight: $1)
      }
      .accessibilityHidden(true)
    }
  }
}

/// A view with nothing in it, which knows the window it is in and whether the person sees it.
struct AgentGlowWatch {
  /// Which glow `onChange` tells: another document in the same view has another.
  let glow: ObjectIdentifier
  let isCovered: Bool
  let onChange: @MainActor (ObjectIdentifier, Bool) -> Void
}

#if canImport(UIKit)
  import UIKit

  extension AgentGlowWatch: UIViewRepresentable {
    func makeUIView(context: Context) -> Watcher { Watcher() }
    func updateUIView(_ view: Watcher, context: Context) { view.watch = self }

    final class Watcher: UIView {
      var watch: AgentGlowWatch? {
        didSet {
          if let oldValue, oldValue.glow != watch?.glow {
            // Out of sight is safe to say at once: it changes nothing that is lit.
            oldValue.onChange(ObjectIdentifier(self), false)
            said = nil
          }
          tellSoon()
        }
      }
      private var isActive = false
      private var said: Bool?

      override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("made in code only") }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        let scene = window?.windowScene
        isActive = scene?.activationState == .foregroundActive
        if let scene {
          center.addObserver(
            self, selector: #selector(activated), name: UIScene.didActivateNotification,
            object: scene)
          center.addObserver(
            self, selector: #selector(deactivated), name: UIScene.willDeactivateNotification,
            object: scene)
        }
        tellSoon()
      }

      @objc private func activated() {
        isActive = true
        tell()
      }

      @objc private func deactivated() {
        isActive = false
        tell()
      }

      /// Once SwiftUI is done with the update or the layout this came in: what is lit is read
      /// in views' bodies, and must not change under them. Held until then: a view let go as it
      /// leaves its window has yet to say so.
      private func tellSoon() { Task { self.tell() } }

      private func tell() {
        guard let watch else { return }
        let sees = window != nil && isActive && !watch.isCovered
        guard sees != said else { return }
        said = sees
        watch.onChange(ObjectIdentifier(self), sees)
      }
    }
  }
#elseif canImport(AppKit)
  import AppKit

  extension AgentGlowWatch: NSViewRepresentable {
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.watch = self }

    final class Watcher: NSView {
      var watch: AgentGlowWatch? {
        didSet {
          if let oldValue, oldValue.glow != watch?.glow {
            // Out of sight is safe to say at once: it changes nothing that is lit.
            oldValue.onChange(ObjectIdentifier(self), false)
            said = nil
          }
          tellSoon()
        }
      }
      private var said: Bool?

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
          // Minimised, on another Space, or behind other windows whole.
          center.addObserver(
            self, selector: #selector(tell), name: NSWindow.didChangeOcclusionStateNotification,
            object: window)
          for name in [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
          ] {
            center.addObserver(self, selector: #selector(tell), name: name, object: nil)
          }
        }
        tellSoon()
      }

      /// Once SwiftUI is done with the update or the layout this came in: what is lit is read
      /// in views' bodies, and must not change under them. Held until then: a view let go as it
      /// leaves its window has yet to say so.
      private func tellSoon() { Task { self.tell() } }

      @objc private func tell() {
        guard let watch else { return }
        let sees =
          window?.occlusionState.contains(.visible) == true && NSApplication.shared.isActive
          && !watch.isCovered
        guard sees != said else { return }
        said = sees
        watch.onChange(ObjectIdentifier(self), sees)
      }
    }
  }
#endif
