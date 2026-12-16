import Foundation
import UniformTypeIdentifiers

/// What's using space on a phone, and what could safely go. Built from a full
/// listing of one storage; pure logic, so it's easy to test.
public struct StorageReport: Sendable {
    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case photos = "Photos"
        case videos = "Videos"
        case audio = "Audio"
        case documents = "Documents"
        case apps = "Apps & Games"
        case appData = "App Data"
        case archives = "Archives"
        case other = "Other"
        public var id: String { rawValue }

        public var symbol: String {
            switch self {
            case .photos: "photo"
            case .videos: "film"
            case .audio: "music.note"
            case .documents: "doc.text"
            case .apps: "app.badge"
            case .appData: "square.stack.3d.up"
            case .archives: "archivebox"
            case .other: "ellipsis.circle"
            }
        }
    }

    public struct Usage: Sendable {
        public var bytes: Int64 = 0
        public var count = 0
    }

    public struct Suggestion: Sendable, Identifiable {
        public enum Kind: String, Sendable, CaseIterable {
            case appCaches, thumbnails, trash, installers, duplicates, largeFiles, oldDownloads, screenshots, whatsAppSent, emptyFolders
        }
        public var kind: Kind
        public var title: String
        public var detail: String
        public var symbol: String
        /// Safe items are regenerated or already deleted; the rest need a look first.
        public var isSafe: Bool
        public var items: [DeviceItem]
        public var id: Kind { kind }
        public var bytes: Int64 { items.reduce(0) { $0 + $1.size } }
    }

    /// A folder and how much its contents take, for the "largest folders" tree.
    public final class FolderNode: @unchecked Sendable, Identifiable {
        public let path: String
        public let name: String
        public internal(set) var bytes: Int64 = 0
        public internal(set) var fileCount = 0
        public internal(set) var children: [FolderNode] = []
        public var id: String { path }
        /// For SwiftUI's OutlineGroup: nil means no disclosure triangle.
        public var childrenOrNil: [FolderNode]? { children.isEmpty ? nil : children }
        init(path: String) {
            self.path = path
            self.name = DevicePath.name(of: path)
        }
    }

    public let capacity: Int64
    public let freeSpace: Int64
    public let usage: [Category: Usage]
    public let suggestions: [Suggestion]
    public let root: FolderNode
    public let files: [DeviceItem]

    /// Space the listing accounts for.
    public var listedBytes: Int64 { usage.values.reduce(0) { $0 + $1.bytes } }
    /// Space in use that the listing can't see: Android, apps' private data and system files.
    public var systemBytes: Int64 { max(0, capacity - freeSpace - listedBytes) }

    public func files(in category: Category) -> [DeviceItem] {
        files.filter { Self.category(of: $0) == category }
    }

    // MARK: Building

    public init(items: [DeviceItem], capacity: Int64, freeSpace: Int64, now: Date = Date()) {
        self.capacity = capacity
        self.freeSpace = freeSpace
        let files = items.filter { !$0.isFolder }
        self.files = files

        var usage: [Category: Usage] = [:]
        for file in files {
            usage[Self.category(of: file), default: Usage()].bytes += file.size
            usage[Self.category(of: file), default: Usage()].count += 1
        }
        self.usage = usage
        self.root = Self.tree(files: files, folders: items.filter(\.isFolder))
        self.suggestions = Self.suggestions(files: files, folders: items.filter(\.isFolder), now: now)
            .filter { !$0.items.isEmpty }
    }

    static func category(of file: DeviceItem) -> Category {
        let path = file.path.lowercased()
        let ext = (file.name as NSString).pathExtension.lowercased()
        if path.hasPrefix("/android/data/") { return .appData }
        if path.hasPrefix("/android/obb/") || ["apk", "xapk", "apks", "apkm", "obb"].contains(ext) { return .apps }
        let type = file.contentType
        if type.conforms(to: .image) { return .photos }
        if type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .audiovisualContent) && !type.conforms(to: .audio) { return .videos }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) || ["zip", "rar", "7z", "tar", "gz"].contains(ext) { return .archives }
        if type.conforms(to: .pdf) || type.conforms(to: .text) || type.conforms(to: .presentation)
            || type.conforms(to: .spreadsheet) || ["doc", "docx", "odt", "epub", "pages", "numbers", "key"].contains(ext) {
            return .documents
        }
        return .other
    }

    private static func tree(files: [DeviceItem], folders: [DeviceItem]) -> FolderNode {
        let root = FolderNode(path: "/")
        var nodes: [String: FolderNode] = ["/": root]
        func node(_ path: String) -> FolderNode {
            if let existing = nodes[path] { return existing }
            let new = FolderNode(path: path)
            nodes[path] = new
            node(DevicePath.parent(of: path)).children.append(new)
            return new
        }
        for folder in folders { _ = node(folder.path) }
        for file in files {
            var path = DevicePath.parent(of: file.path)
            while true {
                let n = node(path)
                n.bytes += file.size
                n.fileCount += 1
                if path == "/" { break }
                path = DevicePath.parent(of: path)
            }
        }
        func sort(_ n: FolderNode) {
            n.children.sort { $0.bytes > $1.bytes }
            n.children.forEach(sort)
        }
        sort(root)
        return root
    }

    private static func suggestions(files: [DeviceItem], folders: [DeviceItem], now: Date) -> [Suggestion] {
        func lower(_ f: DeviceItem) -> String { f.path.lowercased() }
        // Android's own folder and hidden folders (like Samsung's .seprivate)
        // belong to the system and apps: only the specific rules below touch them.
        let underAndroid = { (f: DeviceItem) in
            lower(f).hasPrefix("/android/") || f.path.split(separator: "/").contains { $0.hasPrefix(".") }
        }
        var result: [Suggestion] = []

        // Apps' cache folders on shared storage: /Android/data/<app>/cache/…
        let caches = files.filter {
            let parts = lower($0).split(separator: "/")
            return parts.count > 4 && parts[0] == "android" && parts[1] == "data" && parts[3] == "cache"
        }
        result.append(Suggestion(kind: .appCaches, title: "App Caches",
            detail: "Temporary files apps keep on shared storage. Apps download or rebuild them when needed.",
            symbol: "internaldrive.fill", isSafe: true, items: caches))

        let thumbs = files.filter { lower($0).contains("/.thumbnails/") }
        result.append(Suggestion(kind: .thumbnails, title: "Thumbnail Caches",
            detail: "Small previews the Gallery makes for photos and videos. They’re made again when needed.",
            symbol: "photo.stack", isSafe: true, items: thumbs))

        let trash = files.filter { lower($0).hasPrefix("/android/.trash/") || $0.name.hasPrefix(".trashed-") }
        result.append(Suggestion(kind: .trash, title: "Recently Deleted",
            detail: "Items already deleted on the phone, kept in its Trash for 30 days. Removing them here frees the space now.",
            symbol: "trash", isSafe: true, items: trash))

        let installers = files.filter {
            ["apk", "xapk", "apks", "apkm"].contains(($0.name as NSString).pathExtension.lowercased()) && !underAndroid($0)
        }
        result.append(Suggestion(kind: .installers, title: "App Installers",
            detail: "APK files left over from installing apps. Installed apps don’t need them.",
            symbol: "shippingbox", isSafe: false, items: installers))

        // Same name and size in more than one place: keep the oldest copy.
        let groups = Dictionary(grouping: files.filter { $0.size >= 100_000 && !underAndroid($0) }) {
            "\($0.name.lowercased())|\($0.size)"
        }
        let duplicates = groups.values.filter { $0.count > 1 }.flatMap { group in
            group.sorted { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }.dropFirst()
        }
        result.append(Suggestion(kind: .duplicates, title: "Duplicate Files",
            detail: "Files with the same name and size in more than one folder. The oldest copy of each is kept and not listed.",
            symbol: "doc.on.doc", isSafe: false, items: duplicates))

        let large = files.filter { $0.size >= 100_000_000 && !underAndroid($0) }.sorted { $0.size > $1.size }
        result.append(Suggestion(kind: .largeFiles, title: "Large Files",
            detail: "Files of 100 MB or more. Copy them to your Mac first if you want to keep them.",
            symbol: "arrow.up.left.and.arrow.down.right", isSafe: false, items: large))

        let cutoff = now.addingTimeInterval(-180 * 86_400)
        let oldDownloads = files.filter {
            lower($0).hasPrefix("/download/") && !underAndroid($0) && ($0.modified ?? now) < cutoff
        }
        result.append(Suggestion(kind: .oldDownloads, title: "Old Downloads",
            detail: "Files in Download that haven’t changed for 6 months.",
            symbol: "arrow.down.circle", isSafe: false, items: oldDownloads))

        let screenshots = files.filter { lower($0).contains("/screenshots/") && !underAndroid($0) && $0.contentType.conforms(to: .image) }
        result.append(Suggestion(kind: .screenshots, title: "Screenshots",
            detail: "Screenshots pile up quickly. Review them and keep the ones you need.",
            symbol: "camera.viewfinder", isSafe: false, items: screenshots))

        let whatsApp = files.filter {
            let p = lower($0)
            return p.contains("/whatsapp/media/") && (p.contains("/sent/") || p.contains("/.statuses/"))
        }
        result.append(Suggestion(kind: .whatsAppSent, title: "WhatsApp Sent Media",
            detail: "Copies of photos, videos and files you sent, plus saved status updates. The originals stay where they were.",
            symbol: "bubble.left.and.bubble.right", isSafe: false, items: whatsApp))

        // Folders with nothing inside, outside Android/ (apps expect their own folders).
        var hasContent = Set<String>()
        for file in files {
            var path = DevicePath.parent(of: file.path)
            while path != "/" && hasContent.insert(path).inserted { path = DevicePath.parent(of: path) }
        }
        let folderPaths = Set(folders.map(\.path))
        let empty = folders.filter { folder in
            !underAndroid(folder) && !hasContent.contains(folder.path)
                && !folderPaths.contains { $0.hasPrefix(folder.path + "/") && hasContent.contains($0) }
                && !folder.name.hasPrefix(".")
        }
        // Only the outermost empty folder of a chain is listed; deleting it removes the rest.
        let emptyPaths = Set(empty.map(\.path))
        let topEmpty = empty.filter { !emptyPaths.contains(DevicePath.parent(of: $0.path)) }
        result.append(Suggestion(kind: .emptyFolders, title: "Empty Folders",
            detail: "Folders with nothing in them, outside the Android folder.",
            symbol: "folder", isSafe: true, items: topEmpty))

        return result
    }
}
