import Foundation
import UniformTypeIdentifiers

/// A connected device, such as an Android phone.
public struct DeviceInfo: Sendable, Hashable {
    public var manufacturer: String
    public var model: String
    public var serialNumber: String

    public init(manufacturer: String, model: String, serialNumber: String = "") {
        self.manufacturer = manufacturer
        self.model = model
        self.serialNumber = serialNumber
    }

    /// The name shown in the sidebar, e.g. "Pixel 8".
    public var displayName: String {
        model.isEmpty ? (manufacturer.isEmpty ? "Phone" : manufacturer) : model
    }
}

/// A storage area on the device: internal storage or an SD card.
public struct DeviceStorage: Sendable, Hashable, Identifiable {
    public var id: UInt32
    public var name: String
    public var capacity: Int64
    public var freeSpace: Int64
    public var isRemovable: Bool

    public init(id: UInt32, name: String, capacity: Int64, freeSpace: Int64, isRemovable: Bool) {
        self.id = id
        self.name = name
        self.capacity = capacity
        self.freeSpace = freeSpace
        self.isRemovable = isRemovable
    }
}

/// A file or folder on the device.
public struct DeviceItem: Sendable, Hashable, Identifiable, Codable {
    /// The full path on the device, e.g. "/DCIM/Camera/IMG_0001.jpg".
    public var path: String
    public var name: String
    public var isFolder: Bool
    public var size: Int64
    public var modified: Date?
    public var storageID: UInt32
    /// The phone's MTP handle for this item, when known (0 otherwise). Lets the
    /// engine reach the item directly instead of searching for its path.
    public var objectID: UInt32 = 0

    public var id: String { "\(storageID):\(path)" }

    public init(path: String, name: String, isFolder: Bool, size: Int64, modified: Date?, storageID: UInt32, objectID: UInt32 = 0) {
        self.path = path
        self.name = name
        self.isFolder = isFolder
        self.size = size
        self.modified = modified
        self.storageID = storageID
        self.objectID = objectID
    }

    public var parentPath: String { DevicePath.parent(of: path) }

    public var contentType: UTType {
        if isFolder { return .folder }
        let ext = (name as NSString).pathExtension
        return UTType(filenameExtension: ext) ?? .data
    }

    /// Finder's "Kind" column text, e.g. "JPEG image".
    public var kind: String {
        contentType.localizedDescription ?? (isFolder ? "Folder" : "Document")
    }

    public var isHidden: Bool { name.hasPrefix(".") }
}

/// Progress of a copy, reported while files move.
public struct TransferProgress: Sendable {
    public var currentFileName: String
    public var bytesDone: Int64
    /// Zero when the total isn't known yet.
    public var bytesTotal: Int64
    public var filesDone: Int
    public var filesTotal: Int
    /// Megabytes per second.
    public var speed: Double

    public init(currentFileName: String, bytesDone: Int64, bytesTotal: Int64, filesDone: Int, filesTotal: Int, speed: Double) {
        self.currentFileName = currentFileName
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.filesDone = filesDone
        self.filesTotal = filesTotal
        self.speed = speed
    }

    public var fraction: Double? {
        bytesTotal > 0 ? min(1, Double(bytesDone) / Double(bytesTotal)) : nil
    }
}

/// Why talking to the device failed, in terms the interface can act on.
public enum DeviceError: Error, Sendable, Equatable {
    /// No phone in File transfer mode is connected.
    case noDevice
    /// The phone is locked.
    case deviceLocked
    /// The phone is asking "Allow access to phone data?".
    case allowAccessNeeded
    /// Another app (Image Capture, Photos, Android File Transfer…) holds the USB connection.
    case deviceBusy
    /// More than one phone is connected.
    case multipleDevices
    /// The phone was unplugged or changed during an operation.
    case disconnected
    case storageFull
    case notFound
    case permissionDenied
    /// The engine library isn't built or couldn't be loaded.
    case engineUnavailable(String)
    case other(String)

    public var message: String {
        switch self {
        case .noDevice: "No phone is connected."
        case .deviceLocked: "Your phone is locked. Unlock it to continue."
        case .allowAccessNeeded: "Tap Allow on your phone to give this Mac access to its files."
        case .deviceBusy: "Another app is using your phone."
        case .multipleDevices: "More than one phone is connected. Unplug all but one."
        case .disconnected: "The phone was disconnected."
        case .storageFull: "There isn't enough space on the phone."
        case .notFound: "The item can't be found. It may have been moved or deleted on the phone."
        case .permissionDenied: "The phone doesn't allow this change."
        case .engineUnavailable(let detail): "The phone engine isn't available. \(detail)"
        case .other(let detail): detail
        }
    }
}

/// Everything the interface needs from a device. Implementations run one
/// operation at a time, because MTP allows only one request in flight.
public protocol DeviceService: AnyObject, Sendable {
    var info: DeviceInfo { get }

    func storages() async throws -> [DeviceStorage]
    func contents(of path: String, storage: UInt32) async throws -> [DeviceItem]

    /// Copies files or folders from the device into a folder on the Mac.
    func download(_ paths: [String], storage: UInt32, to folder: URL,
                  progress: @escaping @Sendable (TransferProgress) -> Void) async throws
    /// Copies files or folders from the Mac into a folder on the device.
    /// `renames` gives a phone name for any file or folder (top-level or inside
    /// a folder, by its full Mac path) that needs a different name there.
    func upload(_ files: [URL], to path: String, storage: UInt32, renames: [String: String],
                progress: @escaping @Sendable (TransferProgress) -> Void) async throws

    func makeFolder(at path: String, storage: UInt32) async throws
    func rename(_ path: String, to newName: String, storage: UInt32) async throws
    func delete(_ paths: [String], storage: UInt32) async throws
    func exists(_ paths: [String], storage: UInt32) async throws -> Set<String>
    /// Moves items into another folder on the same storage, without copying.
    func move(_ paths: [String], storage: UInt32, into folder: String) async throws

    /// Every file and folder below `path`, at any depth.
    func allItems(under path: String, storage: UInt32) async throws -> [DeviceItem]

    func disconnect() async
}

extension DeviceService {
    /// Uploads keeping every name as it is.
    public func upload(_ files: [URL], to path: String, storage: UInt32,
                       progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        try await upload(files, to: path, storage: storage, renames: [:], progress: progress)
    }

    /// Default: walks folder by folder. Engines that can list a whole tree in
    /// one request override this.
    public func allItems(under path: String, storage: UInt32) async throws -> [DeviceItem] {
        var result: [DeviceItem] = []
        var queue = [path]
        while let folder = queue.popLast() {
            try Task.checkCancellation()
            let items = try await contents(of: folder, storage: storage)
            result += items
            queue += items.filter(\.isFolder).map(\.path)
        }
        return result
    }
}

/// Helpers for device paths, which always use "/" and start at "/".
public enum DevicePath {
    public static func parent(of path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/"), slash != trimmed.startIndex else { return "/" }
        return String(trimmed[..<slash])
    }

    public static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/" + name : folder + "/" + name
    }

    /// The folders from the root down to `path`, e.g. ["/", "/DCIM", "/DCIM/Camera"].
    public static func ancestry(of path: String) -> [String] {
        var result = ["/"]
        var current = ""
        for part in path.split(separator: "/") {
            current += "/" + part
            result.append(current)
        }
        return result
    }

    public static func name(of path: String) -> String {
        path == "/" ? "/" : String(path.split(separator: "/").last ?? "")
    }

    /// Finder's naming for "Keep Both": "photo.jpg" → "photo 2.jpg".
    public static func uniqueName(for name: String, existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !existing.contains(candidate) { return candidate }
            n += 1
        }
    }
}
