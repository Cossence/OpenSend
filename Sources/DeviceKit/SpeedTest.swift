import Foundation

/// A read-only speed test: times a folder listing and copying some of the
/// phone's own photos and videos to a temporary folder, which is then deleted.
/// Nothing on the phone changes.
public enum SpeedTest {
    public struct Result: Sendable {
        public var phone: String
        public var link: String?
        public var slowLink: Bool
        /// "MTP" or "USB debugging (adb)".
        public var method: String = "MTP"
        public var folder: String
        public var listedItems: Int
        public var listingSeconds: Double
        public var files: Int
        public var bytes: Int64
        public var copySeconds: Double

        public var megabytesPerSecond: Double { copySeconds > 0 ? Double(bytes) / copySeconds / 1_000_000 : 0 }

        /// Plain text to paste into an issue or the tested-devices list.
        public var report: String {
            var lines = [
                "OpenSend speed test",
                "Phone: \(phone)",
                "Mac: \(SpeedTest.macDescription)",
            ]
            if let link { lines.append("USB link: \(link)") }
            lines.append("Method: \(method)")
            lines += [
                "Listing \(folder): \(listedItems) items in \(String(format: "%.2f", listingSeconds)) s",
                "Copy to Mac: \(files) file\(files == 1 ? "" : "s"), \(TransferMath.size(bytes)) in \(String(format: "%.1f", copySeconds)) s = \(String(format: "%.1f", megabytesPerSecond)) MB/s",
            ]
            return lines.joined(separator: "\n")
        }
    }

    /// Folders tried in order: the first that has media is used.
    public static let folders = ["/DCIM/Camera", "/DCIM", "/Movies", "/Pictures", "/Download"]

    /// Picks files to copy: the largest media that fit in `budget` bytes, so the
    /// test is quick but long enough to measure. If nothing fits, the smallest one.
    public static func pick(_ items: [DeviceItem], budget: Int64 = 200_000_000) -> [DeviceItem] {
        let media = items.filter { PhotoBackup.isMedia($0) && $0.size > 0 }.sorted { $0.size > $1.size }
        var chosen: [DeviceItem] = []
        var total: Int64 = 0
        for item in media where total + item.size <= budget {
            chosen.append(item)
            total += item.size
        }
        if chosen.isEmpty, let smallest = media.last { chosen = [smallest] }
        return chosen
    }

    public static func run(device: any DeviceService, storage: UInt32,
                           progress: @escaping @Sendable (TransferProgress) -> Void = { _ in }) async throws -> Result {
        var listing: [DeviceItem] = []
        var folder = ""
        var listingSeconds = 0.0
        for candidate in folders {
            let started = Date()
            guard let items = try? await device.contents(of: candidate, storage: storage) else { continue }
            if !pick(items).isEmpty {
                listing = items
                folder = candidate
                listingSeconds = Date().timeIntervalSince(started)
                break
            }
        }
        let chosen = pick(listing)
        guard !chosen.isEmpty else {
            throw DeviceError.other("No photos or videos were found to test with. Take a photo or copy a video to the phone, then try again.")
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("OpenSend-speed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let started = Date()
        try await device.download(chosen.map(\.path), storage: storage, to: scratch, progress: progress)
        let seconds = Date().timeIntervalSince(started)
        let usb = PhoneDiagnosis.connectedPhone()
        return Result(phone: "\(device.info.manufacturer) \(device.info.model)".trimmingCharacters(in: .whitespaces),
                      link: usb?.linkSpeed.map(USBDeviceSnapshot.describeLink),
                      slowLink: usb?.isSlowLink ?? false,
                      method: (device as? KalamDevice)?.fastCopies != nil ? "USB debugging (adb)" : "MTP",
                      folder: folder, listedItems: listing.count, listingSeconds: listingSeconds,
                      files: chosen.count, bytes: chosen.reduce(0) { $0 + $1.size }, copySeconds: seconds)
    }

    /// "MacBook Pro (x86_64), macOS 26.0".
    public static var macDescription: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        #if arch(arm64)
        let arch = "Apple silicon"
        #else
        let arch = "Intel"
        #endif
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(String(cString: model)) (\(arch)), macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
