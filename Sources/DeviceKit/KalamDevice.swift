import Foundation

/// An Android phone (or other MTP device) reached through OpenMTP's engine.
public final class KalamDevice: DeviceService, @unchecked Sendable {
    /// Paths seen in listings and their MTP handles, valid for this connection.
    let handles = HandleCache()
    /// Set by the app when "Faster copies over USB debugging" is on and adb found this phone.
    public var fastCopies: ADBBridge?
    /// Why the last USB-debugging copy fell back to MTP, if it did.
    public private(set) var lastFastCopyError: Error?
    /// Memory cards: adb can't reach them by the same paths, so they stay on MTP.
    private(set) var removableStorages: Set<UInt32> = []

    public let info: DeviceInfo
    private let engine: KalamEngine

    private init(info: DeviceInfo, engine: KalamEngine) {
        self.info = info
        self.engine = engine
    }

    /// Whether `kalam.dylib` was found and loaded.
    public static var isEngineAvailable: Bool { KalamEngine.shared.isAvailable }
    public static var engineLoadError: String? { KalamEngine.shared.loadError }

    /// Connects to the one MTP device on USB. Throws `DeviceError` explaining
    /// what the user needs to do when it can't.
    public static func connect() async throws -> KalamDevice {
        let engine = KalamEngine.shared
        guard engine.isAvailable else { throw DeviceError.engineUnavailable(engine.loadError ?? "") }
        let data = try await engine.call("Initialize") as? [String: Any]
        let mtp = data?["mtpDeviceInfo"] as? [String: Any] ?? [:]
        let info = DeviceInfo(
            manufacturer: (mtp["Manufacturer"] as? String ?? "").trimmingCharacters(in: .whitespaces),
            model: (mtp["Model"] as? String ?? "").trimmingCharacters(in: .whitespaces),
            serialNumber: mtp["SerialNumber"] as? String ?? ""
        )
        return KalamDevice(info: info, engine: engine)
    }

    public func storages() async throws -> [DeviceStorage] {
        let list = try await engine.call("FetchStorages") as? [[String: Any]] ?? []
        let result: [DeviceStorage] = list.compactMap { entry in
            guard let sid = (entry["Sid"] as? NSNumber)?.uint32Value else { return nil }
            let info = entry["Info"] as? [String: Any] ?? [:]
            let description = (info["StorageDescription"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let type = (info["StorageType"] as? NSNumber)?.intValue ?? 0
            let removable = type == 4 || description.localizedCaseInsensitiveContains("sd")
            return DeviceStorage(
                id: sid,
                name: description.isEmpty ? (removable ? "SD Card" : "Internal Storage") : description,
                capacity: (info["MaxCapability"] as? NSNumber)?.int64Value ?? 0,
                freeSpace: (info["FreeSpaceInBytes"] as? NSNumber)?.int64Value ?? 0,
                isRemovable: removable
            )
        }
        removableStorages = Set(result.filter(\.isRemovable).map(\.id))
        return result
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        // MTP dates are the phone's local time. The engine prints them with a
        // "Z" suffix, but they aren't UTC, so read them in the Mac's time zone
        // (the phone and the Mac are almost always in the same one).
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return f
    }()

    public func contents(of path: String, storage: UInt32) async throws -> [DeviceItem] {
        try await contents(of: path, storage: storage, allProps: false)
    }

    func contents(of path: String, storage: UInt32, allProps: Bool) async throws -> [DeviceItem] {
        // The root has no folder object to batch on, and few items: the walk is quicker there.
        if path == "/" && !allProps {
            let items = try await walk(path, storage: storage, recursive: false)
            handles.remember(items)
            return items
        }
        do {
            let list = try await engine.call("ListFolder", input: [
                "storageId": storage, "fullPath": path, "objectId": handles.get(storage, path), "allProps": allProps,
            ]) as? [[String: Any]] ?? []
            let items = Self.items(from: list, storage: storage)
            handles.remember(items)
            return items
        } catch DeviceError.other {
            // A phone without batch listing: ask about each item instead.
            let items = try await walk(path, storage: storage, recursive: false)
            handles.remember(items)
            return items
        }
    }

    /// The phone's own small preview of a photo or video, saved to `destination`.
    /// Returns false when the phone has none.
    public func thumbnail(of item: DeviceItem, to destination: URL) async -> Bool {
        let id = item.objectID != 0 ? item.objectID : handles.get(item.storageID, item.path)
        guard id != 0 else { return false }
        do {
            _ = try await engine.call("GetThumbnail", input: ["objectId": id, "destination": destination.path])
            return FileManager.default.fileExists(atPath: destination.path)
        } catch {
            return false
        }
    }

    public func allItems(under path: String, storage: UInt32) async throws -> [DeviceItem] {
        let items = try await walk(path, storage: storage, recursive: true)
        handles.remember(items)
        return items
    }

    /// Every item on a storage in one batch request (MTP GetObjectPropList).
    /// Throws if the phone can't do that; then list folder by folder instead.
    /// `mode: "walk"` forces the slow per-file walk, for comparison.
    public func scanStorage(_ storage: UInt32, mode: String = "") async throws -> [DeviceItem] {
        let list = try await engine.call("ScanStorage", input: ["storageId": storage, "mode": mode]) as? [[String: Any]] ?? []
        let items = Self.items(from: list, storage: storage)
        handles.remember(items) // search results and cleanups then copy by handle
        return items
    }

    /// The engine's own path-based download, for comparison in tests.
    func downloadByPath(_ paths: [String], storage: UInt32, to folder: URL) async throws {
        try await engine.transfer("DownloadFiles", input: [
            "storageId": storage, "sources": paths, "destination": folder.path, "preprocessFiles": true,
        ]) { _ in }
    }

    /// The old per-item listing, for comparison in tests.
    func allItemsWalk(_ path: String, storage: UInt32) async throws -> [DeviceItem] {
        try await walk(path, storage: storage, recursive: false)
    }

    private func walk(_ path: String, storage: UInt32, recursive: Bool) async throws -> [DeviceItem] {
        let list = try await engine.call("Walk", input: [
            "storageId": storage,
            "fullPath": path,
            "recursive": recursive,
            "skipDisallowedFiles": false,
            "skipHiddenFiles": false,
        ]) as? [[String: Any]] ?? []
        return Self.items(from: list, storage: storage)
    }

    /// A name from the phone becomes part of a path on the Mac, so one that
    /// could point outside the chosen folder is dropped.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private static func items(from list: [[String: Any]], storage: UInt32) -> [DeviceItem] {
        list.compactMap { f in
            guard let name = f["name"] as? String, let fullPath = f["path"] as? String,
                  isSafeName(name) else { return nil }
            let date = (f["dateAdded"] as? String).flatMap { dateFormatter.date(from: $0) }
            return DeviceItem(
                path: fullPath,
                name: name,
                isFolder: f["isFolder"] as? Bool ?? false,
                size: (f["size"] as? NSNumber)?.int64Value ?? 0,
                // MTP reports 1970 for files without a date; treat that as unknown.
                modified: (date?.timeIntervalSince1970 ?? 0) > 86_400 ? date : nil,
                storageID: storage,
                objectID: (f["objectId"] as? NSNumber)?.uint32Value ?? 0
            )
        }
    }

    private static func progress(from json: String) -> TransferProgress? {
        guard let data = try? KalamEngine.decode(json) as? [String: Any] else { return nil }
        let active = data["activeFileSize"] as? [String: Any] ?? [:]
        let bulk = data["bulkFileSize"] as? [String: Any] ?? [:]
        let bulkTotal = (bulk["total"] as? NSNumber)?.int64Value ?? 0
        return TransferProgress(
            currentFileName: data["name"] as? String ?? "",
            bytesDone: bulkTotal > 0 ? (bulk["sent"] as? NSNumber)?.int64Value ?? 0
                                     : (active["sent"] as? NSNumber)?.int64Value ?? 0,
            bytesTotal: bulkTotal > 0 ? bulkTotal : (active["total"] as? NSNumber)?.int64Value ?? 0,
            filesDone: (data["filesSent"] as? NSNumber)?.intValue ?? 0,
            filesTotal: (data["totalFiles"] as? NSNumber)?.intValue ?? 0,
            speed: (data["speed"] as? NSNumber)?.doubleValue ?? 0
        )
    }

    public func download(_ paths: [String], storage: UInt32, to folder: URL,
                         progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        // Go by object id whenever the phone's handles are known: files from a
        // listing directly, folders by listing their contents first. That's much
        // faster than the engine's lookup by name, and can be stopped between files.
        var files: [(item: DeviceItem, destination: URL)] = []
        var folders: [URL] = []
        var byPath = true
        for path in paths {
            guard let item = handles.item(storage, path), item.objectID != 0 else { byPath = false; break }
            if !item.isFolder {
                files.append((item, folder.appendingPathComponent(item.name)))
                continue
            }
            let top = folder.appendingPathComponent(item.name, isDirectory: true)
            folders.append(top)
            let inside = try await allItems(under: path, storage: storage)
            guard inside.allSatisfy({ $0.objectID != 0 }) else { byPath = false; break }
            for child in inside {
                let relative = String(child.path.dropFirst(path.count + 1))
                let target = top.appendingPathComponent(relative)
                if child.isFolder { folders.append(target) } else { files.append((child, target)) }
            }
        }
        if byPath {
            for url in folders { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            guard !files.isEmpty else { return }
            // Faster over USB debugging, when turned on (internal storage only).
            if let adb = fastCopies, !removableStorages.contains(storage) {
                do {
                    try await adb.pull(files.map { ADBBridge.File(path: $0.item.path, size: $0.item.size, destination: $0.destination) },
                                       progress: progress)
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // adb went away (debugging turned off, cable moved): carry on over MTP.
                    lastFastCopyError = error
                }
            }
            try await engine.transfer("DownloadObjects", input: [
                "files": files.map { file -> [String: Any] in [
                    "objectId": file.item.objectID,
                    "path": file.item.path,
                    "size": file.item.size,
                    "modified": Int64(file.item.modified?.timeIntervalSince1970 ?? 0),
                    "destination": file.destination.path,
                ] },
            ]) { json in
                if let p = Self.progress(from: json) { progress(p) }
            }
            return
        }
        try await engine.transfer("DownloadFiles", input: [
            "storageId": storage,
            "sources": paths,
            "destination": folder.path,
            "preprocessFiles": true,
        ]) { json in
            if let p = Self.progress(from: json) { progress(p) }
        }
    }

    public func upload(_ files: [URL], to path: String, storage: UInt32, renames: [String: String],
                       progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        // Into the folder's known handle, one file at a time (can be stopped
        // between files). The engine looks the folder up if the handle isn't known.
        try await engine.transfer("UploadObjects", input: [
            "storageId": storage,
            "parentId": path == "/" ? 0 : handles.get(storage, path),
            "destination": path,
            "files": files.map { ["source": $0.path, "name": renames[$0.path] ?? $0.lastPathComponent] },
            "renames": renames,
        ]) { json in
            if let p = Self.progress(from: json) { progress(p) }
        }
    }

    public func makeFolder(at path: String, storage: UInt32) async throws {
        _ = try await engine.call("MakeDirectory", input: ["storageId": storage, "fullPath": path])
    }

    public func rename(_ path: String, to newName: String, storage: UInt32) async throws {
        handles.forget(storage, path)
        _ = try await engine.call("RenameFile", input: ["storageId": storage, "fullPath": path, "newFileName": newName])
    }

    public func delete(_ paths: [String], storage: UInt32) async throws {
        for path in paths { handles.forget(storage, path) }
        _ = try await engine.call("DeleteFile", input: ["storageId": storage, "Files": paths])
    }

    public func move(_ paths: [String], storage: UInt32, into folder: String) async throws {
        // Handles for what's moving; the engine looks up any it doesn't get.
        _ = try await engine.call("MoveObjects", input: [
            "storageId": storage,
            "objects": paths.map { ["path": $0, "objectId": handles.get(storage, $0)] },
            "parentId": folder == "/" ? 0 : handles.get(storage, folder),
            "destination": folder,
        ])
        for path in paths { handles.forget(storage, path) }
    }

    public func exists(_ paths: [String], storage: UInt32) async throws -> Set<String> {
        let list = try await engine.call("FileExists", input: ["storageId": storage, "Files": paths]) as? [[String: Any]] ?? []
        return Set(list.compactMap { ($0["exists"] as? Bool == true) ? $0["fullpath"] as? String : nil })
    }

    public func disconnect() async {
        _ = try? await engine.call("Dispose")
    }
}

/// Remembers each path's MTP handle so the engine can skip its slow lookup
/// by name (which asks the phone about every item in every folder on the way).
final class HandleCache: @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: DeviceItem] = [:]

    func get(_ storage: UInt32, _ path: String) -> UInt32 {
        item(storage, path)?.objectID ?? 0
    }

    func item(_ storage: UInt32, _ path: String) -> DeviceItem? {
        lock.lock(); defer { lock.unlock() }
        return map["\(storage):\(path)"]
    }

    func remember(_ items: [DeviceItem]) {
        lock.lock(); defer { lock.unlock() }
        for item in items where item.objectID != 0 { map[item.id] = item }
    }

    func forget(_ storage: UInt32, _ path: String) {
        lock.lock(); defer { lock.unlock() }
        map["\(storage):\(path)"] = nil
        map = map.filter { !$0.key.hasPrefix("\(storage):\(path)/") }
    }
}
