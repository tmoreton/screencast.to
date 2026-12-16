import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class OnboardingManager: NSObject, NSWindowDelegate {
    static let shared = OnboardingManager()
    private override init() { super.init() }

    private var window: NSWindow?

    /// Screen Recording is the only permission required for the core app.
    /// Microphone and camera access remain optional and are requested only
    /// when the user chooses those features.
    var needsOnboarding: Bool {
        !CGPreflightScreenCaptureAccess()
    }

    func showIfNeeded() {
        if needsOnboarding {
            show()
        }
    }

    func show(permissionsOnly: Bool = false) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        let root = OnboardingView(startOnPermissions: permissionsOnly) { [weak self] in
            self?.window?.close()
        }
        let hosting = NSHostingController(rootView: root)
        let win = NSWindow(contentViewController: hosting)
        win.styleMask = [.titled, .closable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.title = "Screencast Setup"
        win.isMovableByWindowBackground = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        self.window = win
        win.backgroundColor = NSColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1)

        // Briefly show in dock so the window can grab focus reliably.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }

    // Finish, the close button and ⌘W all return to menu-bar-only mode.
    func windowWillClose(_ notification: Notification) {
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}
