import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
struct LumiSieveApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                #if os(macOS)
                // Sorting thousands of pictures needs all the room there is.
                .background(FullScreenOnLaunch())
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 780)
        #endif
    }
}

#if os(macOS)
/// Puts the window into full screen once it appears, unless it already is (for example when
/// macOS restored it that way).
private struct FullScreenOnLaunch: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowWatcher() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowWatcher: NSView {
        private var done = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !done, let window else { return }
            done = true
            // Let the window finish appearing first; full screen on a window that isn't on
            // screen yet is ignored.
            DispatchQueue.main.async {
                if !window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                }
            }
        }
    }
}
#endif
