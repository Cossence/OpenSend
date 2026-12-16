import AppKit
import SwiftUI

/// Gives SwiftUI the hosting NSWindow, and handles the keys Finder treats
/// specially outside of menus: Space (Quick Look) and Return (Rename).
struct WindowKeys: NSViewRepresentable {
    let model: BrowserModel

    func makeNSView(context: Context) -> NSView {
        let view = KeyView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class KeyView: NSView {
        weak var model: BrowserModel?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, monitor == nil else { return }
            MainActor.assumeIsolated { model?.quickLook.attach(to: window) }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                return MainActor.assumeIsolated { self.handle(event, in: window) }
            }
        }

        override func removeFromSuperview() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            super.removeFromSuperview()
        }

        @MainActor
        private func handle(_ event: NSEvent, in window: NSWindow) -> NSEvent? {
            guard let model, model.state == .connected else { return event }
            // Typing in a text field (rename, search) keeps its keys.
            if window.firstResponder is NSText { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
            guard mods.isEmpty else { return event }
            switch event.keyCode {
            case 49: // Space
                model.quickLook.toggle()
                return nil
            case 36, 76: // Return, Enter
                if model.selection.count == 1 {
                    model.beginRename()
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }
}
