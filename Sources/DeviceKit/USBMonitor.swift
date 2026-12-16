import Foundation
import IOKit
import IOKit.usb

/// Calls `onChange` whenever any USB device is plugged in or unplugged, so the
/// app can look for a phone without a Refresh button.
public final class USBMonitor: @unchecked Sendable {
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private let onChange: @Sendable () -> Void
    private var debounce: DispatchWorkItem?

    public init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    deinit { stop() }

    public func start() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { context, iterator in
            guard let context else { return }
            USBMonitor.drain(iterator)
            Unmanaged<USBMonitor>.fromOpaque(context).takeUnretainedValue().changed()
        }
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let matching = IOServiceMatching("IOUSBHostDevice")
            if IOServiceAddMatchingNotification(port, type, matching, callback, context, &iterator) == KERN_SUCCESS {
                USBMonitor.drain(iterator) // Arms the notification.
                iterators.append(iterator)
            }
        }
    }

    public func stop() {
        iterators.forEach { IOObjectRelease($0) }
        iterators.removeAll()
        if let port { IONotificationPortDestroy(port) }
        port = nil
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let object = IOIteratorNext(iterator), object != 0 {
            IOObjectRelease(object)
        }
    }

    /// Phones enumerate as several USB events in a burst; wait for it to settle.
    private func changed() {
        debounce?.cancel()
        let item = DispatchWorkItem { [onChange] in onChange() }
        debounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }
}
