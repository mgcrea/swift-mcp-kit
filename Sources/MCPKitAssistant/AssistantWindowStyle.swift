import SwiftUI

#if os(macOS)
  import AppKit
#endif

extension EnvironmentValues {
  @Entry var isAssistantWindow = false
}

extension View {
  /// The look of a window that holds only `AssistantPanel`, for the content of its `Window`
  /// scene. On the Mac: Liquid Glass behind it from macOS 26, with the window's own colour
  /// laid back over it at 60 %, so the transcript stays readable over a busy desktop (chosen
  /// by eye in Filiation on 2026-12-12, against an opaque window and a frosted blur); the
  /// window's plain colour before 26. The title leaves the toolbar, the panel's header
  /// already saying Assistant; the window keeps it for the Window menu and Mission Control.
  /// Elsewhere it changes nothing.
  public func assistantWindowStyle() -> some View {
    #if os(macOS)
      containerBackground(for: .window) { AssistantWindowBackground() }
        .toolbar(removing: .title)
        .environment(\.isAssistantWindow, true)
    #else
      self
    #endif
  }
}

#if os(macOS)
  private struct AssistantWindowBackground: View {
    var body: some View {
      // The macOS 15 CI builds with an SDK that has no glass: Swift 6.2 comes with the 26 SDKs.
      #if compiler(>=6.2)
        if #available(macOS 26, *) {
          ZStack {
            WindowGlass()
            Color(nsColor: .windowBackgroundColor).opacity(0.6)
          }
          .ignoresSafeArea()
        } else {
          Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
        }
      #else
        Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
      #endif
    }
  }

  #if compiler(>=6.2)
    /// macOS 26's glass across the whole window, with square corners (the window clips its
    /// own). The glass needs a window that does not draw its own opaque colour under it, which
    /// a SwiftUI window still does with a `containerBackground`, so it clears its window once
    /// in it.
    @available(macOS 26, *)
    private struct WindowGlass: NSViewRepresentable {
      func makeNSView(context: Context) -> NSGlassEffectView {
        let view = ClearingGlassEffectView()
        view.cornerRadius = 0
        view.style = .regular
        return view
      }

      func updateNSView(_ view: NSGlassEffectView, context: Context) {}
    }

    @available(macOS 26, *)
    private final class ClearingGlassEffectView: NSGlassEffectView {
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.isOpaque = false
        window?.backgroundColor = .clear
      }
    }
  #endif
#endif
