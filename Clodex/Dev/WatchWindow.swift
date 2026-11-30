import AppKit
import SwiftUI

/// The window that asks where to watch (owner 30.11.2026: from the floating button's menu, «Watch Clodex», for
/// everyone), on its own: the menu closes on a click.
enum WatchWindow {
    private static var window: NSWindow?
    static func show() {
        if let window { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let sessions = Executors.list()
            DispatchQueue.main.async {
                guard window == nil else { return }
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 420), styleMask: [.titled, .closable],
                                 backing: .buffered, defer: false)
                w.title = "Watch Clodex"
                w.isReleasedWhenClosed = false
                w.contentView = NSHostingView(rootView: WatchChooser(sessions: sessions) { close() })
                w.center()
                window = w
                NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in window = nil }
                NSApp.activate(ignoringOtherApps: true)
                w.makeKeyAndOrderFront(nil)
            }
        }
    }

    private static func close() { window?.close(); window = nil }
}
