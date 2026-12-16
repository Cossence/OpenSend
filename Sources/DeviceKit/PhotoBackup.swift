import Foundation

/// One-click backup of the phone's photos and videos to a folder on the Mac.
///
/// It copies only what isn't backed up yet, keeps the phone's folder layout and
/// dates, and running it again after a disconnect carries on where it stopped:
/// a file counts as backed up when a file of the same size is at its place.
public enum PhotoBackup {
    /// Phone folders that hold photos and videos.
    public static let defaultFolders = ["/DCIM", "/Pictures", "/Movies"]

    /// File extensions worth backing up from those folders.
    static let mediaExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "dng", "raw", "arw", "cr2", "cr3", "nef", "orf", "rw2",
        "mp4", "mov", "m4v", "3gp", "3g2", "mkv", "webm", "avi", "mts", "m2ts",
    ]

    /// A folder on the phone to back up.
    public struct Source: Sendable, Hashable {
        public var storageID: UInt32
        public var path: String
        /// Prefix inside the backup folder, e.g. "SD card" for a memory card; empty for the phone.
        public var label: String
        public init(storageID: UInt32, path: String, label: String = "") {
            self.storageID = storageID
            self.path = path
            self.label = label
        }
    }

    public struct Entry: Sendable, Hashable {
        public var item: DeviceItem
        /// Path inside the backup folder, e.g. "DCIM/Camera/IMG_1.jpg".
        public var relativePath: String
    }

    public struct Plan: Sendable {
        /// Files still to copy, oldest folder first.
        public var toCopy: [Entry]
        /// Files already in the backup folder.
        public var alreadyBackedUp: Int
        public var bytesToCopy: Int64
        public var bytesAlreadyBackedUp: Int64
        /// Files copied before but changed or cut short since (size differs): copied again.
        public var replacing: Int

        public var isUpToDate: Bool { toCopy.isEmpty }
    }

    public struct Result: Sendable, Equatable {
        public var copied: Int
        public var bytesCopied: Int64
    }

    // MARK: Choosing files

    /// True for photos and videos that aren't hidden, trashed or thumbnail caches.
    public static func isMedia(_ item: DeviceItem) -> Bool {
        guard !item.isFolder else { return false }
        // Hidden anywhere in the path: .thumbnails, .trashed-…, .pending-…, .nomedia folders.
        if item.path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return false }
        return mediaExtensions.contains((item.name as NSString).pathExtension.lowercased())
    }

    /// Where a phone file goes inside the backup folder.
    public static func relativePath(of item: DeviceItem, label: String) -> String {
        let trimmed = item.path.hasPrefix("/") ? String(item.path.dropFirst()) : item.path
        return label.isEmpty ? trimmed : label + "/" + trimmed
    }

    /// Works out what to copy. `existing` returns the file at a path inside the
    /// backup folder (its size and date), or nil if there's none. A file is
    /// backed up when its size and date match, the same test the copy
    /// conflicts use (dates within 2 seconds).
    public static func plan(items: [(item: DeviceItem, label: String)],
                            existing: (String) -> ConflictFile?) -> Plan {
        var plan = Plan(toCopy: [], alreadyBackedUp: 0, bytesToCopy: 0, bytesAlreadyBackedUp: 0, replacing: 0)
        // Mac folders ignore case, phones don't: IMG.JPG and img.jpg must not land on one file.
        var taken = Set<String>()
        let sorted = items.filter { isMedia($0.item) }.sorted { $0.item.path < $1.item.path }
        for (item, label) in sorted {
            var relative = relativePath(of: item, label: label)
            if taken.contains(relative.lowercased()) {
                let folder = (relative as NSString).deletingLastPathComponent
                let base = (item.name as NSString).deletingPathExtension
                let ext = (item.name as NSString).pathExtension
                var number = 2
                repeat {
                    let name = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
                    relative = folder.isEmpty ? name : folder + "/" + name
                    number += 1
                } while taken.contains(relative.lowercased())
            }
            taken.insert(relative.lowercased())
            if let found = existing(relative) {
                let phoneFile = ConflictFile(name: found.name, size: item.size, modified: item.modified)
                if ConflictPlan.isSameFile(phoneFile, found) {
                    plan.alreadyBackedUp += 1
                    plan.bytesAlreadyBackedUp += item.size
                    continue
                }
                plan.replacing += 1
            }
            plan.toCopy.append(Entry(item: item, relativePath: relative))
            plan.bytesToCopy += item.size
        }
        return plan
    }

    /// Lists the source folders on the phone and compares them with the backup folder.
    public static func plan(sources: [Source], device: any DeviceService, destination: URL) async throws -> Plan {
        var items: [(DeviceItem, String)] = []
        for source in sources {
            try Task.checkCancellation()
            do {
                items += try await device.allItems(under: source.path, storage: source.storageID).map { ($0, source.label) }
            } catch DeviceError.notFound {
                continue // e.g. no Movies folder on this phone
            }
        }
        return plan(items: items) { relative in
            let url = destination.appendingPathComponent(relative)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { return nil }
            return ConflictFile(name: url.lastPathComponent, size: Int64(values.fileSize ?? 0),
                                modified: values.contentModificationDate)
        }
    }

    // MARK: Copying

    /// Copies the plan's files. Files that finished before a failure or Stop
    /// are kept, so running the backup again copies only the rest.
    @discardableResult
    public static func run(_ plan: Plan, device: any DeviceService, destination: URL,
                           progress: @escaping @Sendable (TransferProgress) -> Void) async throws -> Result {
        let fm = FileManager.default
        let staging = destination.appendingPathComponent(".OpenSend-incoming", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let totalBytes = plan.bytesToCopy
        let totalFiles = plan.toCopy.count
        var result = Result(copied: 0, bytesCopied: 0)

        // Copy in batches that share a phone folder and storage: one engine call each.
        var batches: [[Entry]] = []
        for entry in plan.toCopy {
            if let last = batches.last?.last, last.item.parentPath == entry.item.parentPath,
               last.item.storageID == entry.item.storageID, batches[batches.count - 1].count < 200 {
                batches[batches.count - 1].append(entry)
            } else {
                batches.append([entry])
            }
        }

        for batch in batches {
            try Task.checkCancellation()
            // Names must be unique in the staging folder; batches share a phone folder, so they are.
            let baseBytes = result.bytesCopied
            let baseFiles = result.copied
            var failure: Error?
            do {
                try await device.download(batch.map(\.item.path), storage: batch[0].item.storageID, to: staging) { p in
                    progress(TransferProgress(currentFileName: p.currentFileName,
                                              bytesDone: baseBytes + p.bytesDone, bytesTotal: totalBytes,
                                              filesDone: baseFiles + p.filesDone, filesTotal: totalFiles, speed: p.speed))
                }
            } catch {
                failure = error
            }
            // Move every complete file into place, even after a failure.
            for entry in batch {
                let staged = staging.appendingPathComponent(entry.item.name)
                guard let size = (try? staged.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { continue }
                guard Int64(size) == entry.item.size else { try? fm.removeItem(at: staged); continue }
                let target = destination.appendingPathComponent(entry.relativePath)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: target.path) {
                    // An older or cut-short copy: keep it in the Trash rather than delete it.
                    if (try? fm.trashItem(at: target, resultingItemURL: nil)) == nil { try fm.removeItem(at: target) }
                }
                try fm.moveItem(at: staged, to: target)
                if let modified = entry.item.modified {
                    try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
                }
                result.copied += 1
                result.bytesCopied += entry.item.size
            }
            if let failure { throw failure }
        }
        return result
    }

    /// Free space on the Mac volume that holds `folder`.
    public static func freeSpace(at folder: URL) -> Int64? {
        var url = folder
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
    }
}
