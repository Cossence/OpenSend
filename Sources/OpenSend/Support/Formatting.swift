import AppKit
import DeviceKit
import UniformTypeIdentifiers

enum Formatting {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Finder's date style: "Today at 09:41", "Yesterday at 18:02", "2 Nov 2026 at 09:00".
    static func date(_ date: Date?) -> String {
        guard let date else { return "--" }
        return finderStyle(date)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    private static func finderStyle(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    static func itemCount(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count.formatted()) items"
    }
}

extension DeviceItem {
    var sortDate: Date { modified ?? .distantPast }
    var sortSize: Int64 { isFolder ? -1 : size }
    var sizeText: String { isFolder ? "--" : Formatting.size(size) }
    var isImage: Bool { contentType.conforms(to: .image) }
    var isMovie: Bool { contentType.conforms(to: .movie) || contentType.conforms(to: .video) }
}

/// Finder's own file icons, from the system.
@MainActor
enum FileIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for item: DeviceItem) -> NSImage {
        let type = item.contentType
        if let cached = cache[type.identifier] { return cached }
        let image = NSWorkspace.shared.icon(for: type)
        cache[type.identifier] = image
        return image
    }
}
