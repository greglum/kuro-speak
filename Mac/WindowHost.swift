import AppKit
import SwiftUI

@MainActor final class MacWindowHost {
    @MainActor private final class Coordinator: NSObject, NSWindowDelegate {
        weak var host: MacWindowHost?

        func windowWillClose(_ notification: Notification) {
            guard let window = notification.object as? NSWindow else { return }
            host?.removeClosedWindow(window)
        }
    }

    private let coordinator = Coordinator()
    private var windows: [String: NSWindow] = [:]

    func present<Content: View>(
        id: String,
        title: String,
        size: NSSize,
        resizable: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        let rootView = content()
        let window: NSWindow
        if let existing = windows[id] {
            window = existing
            if resizable { window.styleMask.insert(.resizable) }
            else { window.styleMask.remove(.resizable) }
            if let host = window.contentViewController as? NSHostingController<Content> {
                host.rootView = rootView
            } else {
                window.contentViewController = NSHostingController(rootView: rootView)
                window.setContentSize(size)
            }  // An open window keeps the size the user gave it.
        } else {
            var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
            if resizable { style.insert(.resizable) }
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: style, backing: .buffered, defer: false)
            window.contentViewController = NSHostingController(rootView: rootView)
            window.setContentSize(size)
            window.isReleasedWhenClosed = false

            let pointer = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
                let area = screen.visibleFrame
                window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2,
                                              y: area.midY - window.frame.height / 2))
            }
            coordinator.host = self
            window.delegate = coordinator
            windows[id] = window
        }

        window.title = title
        window.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate()
    }

    private func removeClosedWindow(_ window: NSWindow) {
        guard let id = windows.first(where: { $0.value === window })?.key else { return }
        windows.removeValue(forKey: id)
        window.delegate = nil
        window.contentViewController = nil
    }

    func close(id: String) {
        guard let window = windows.removeValue(forKey: id) else { return }
        window.delegate = nil
        window.contentViewController = nil
        window.close()
    }

    func closeAll() {
        for id in windows.keys { close(id: id) }
    }

    isolated deinit {
        closeAll()
    }
}
