import Foundation

/// A copy, move or delete that hadn't finished when the phone was unplugged,
/// the copy failed, or OpenSend quit. Kept on disk so it can be offered again
/// (never started by itself) the next time the same phone connects.
public struct ResumableTask: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case copyToMac, moveToMac, backup, copyToPhone, moveToPhone, moveOnPhone, delete
    }

    public var id: UUID
    public var kind: Kind
    /// The phone's serial number (or name), so it's only offered for that phone.
    public var phone: String
    public var title: String
    public var started: Date
    public var storage: UInt32
    /// Phone items involved: sources for copies and moves from the phone, the
    /// items for a delete, or the folders for a backup.
    public var phonePaths: [String]
    /// Mac items involved: sources for copies and moves to the phone.
    public var macPaths: [String]
    /// The Mac folder (copies to the Mac) or phone folder (to the phone, moves on it).
    public var destination: String
    /// Phone names for Mac items that needed a different name (by full Mac path).
    public var renames: [String: String]
    /// Backup only: the label for each folder in phonePaths, e.g. "SD card".
    public var labels: [String]
    /// Why it stopped, in words for people.
    public var reason: String?

    public init(id: UUID = UUID(), kind: Kind, phone: String, title: String, started: Date = Date(),
                storage: UInt32, phonePaths: [String] = [], macPaths: [String] = [], destination: String,
                renames: [String: String] = [:], labels: [String] = [], reason: String? = nil) {
        self.id = id
        self.kind = kind
        self.phone = phone
        self.title = title
        self.started = started
        self.storage = storage
        self.phonePaths = phonePaths
        self.macPaths = macPaths
        self.destination = destination
        self.renames = renames
        self.labels = labels
        self.reason = reason
    }

    /// "Copy", "Move", "Back up", "Delete": for the resume buttons and lists.
    public var verb: String {
        switch kind {
        case .copyToMac, .copyToPhone: return "Copy"
        case .moveToMac, .moveToPhone, .moveOnPhone: return "Move"
        case .backup: return "Back up"
        case .delete: return "Delete"
        }
    }
}

/// The list of unfinished tasks, saved as JSON.
public final class ResumeJournal: @unchecked Sendable {
    public let file: URL
    private let lock = NSLock()
    private var tasks: [ResumableTask]

    public static var defaultFile: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("OpenSend/Unfinished.json")
    }

    public init(file: URL = ResumeJournal.defaultFile) {
        self.file = file
        let data = try? Data(contentsOf: file)
        tasks = data.flatMap { try? JSONDecoder.journal.decode([ResumableTask].self, from: $0) } ?? []
    }

    public var all: [ResumableTask] { lock.withLock { tasks } }

    /// Unfinished tasks for one phone, oldest first.
    public func pending(phone: String) -> [ResumableTask] {
        all.filter { $0.phone == phone }.sorted { $0.started < $1.started }
    }

    public func add(_ task: ResumableTask) {
        lock.withLock {
            tasks.removeAll { $0.id == task.id }
            tasks.append(task)
        }
        save()
    }

    public func update(_ id: UUID, _ change: (inout ResumableTask) -> Void) {
        lock.withLock {
            if let i = tasks.firstIndex(where: { $0.id == id }) { change(&tasks[i]) }
        }
        save()
    }

    public func remove(_ id: UUID) {
        lock.withLock { tasks.removeAll { $0.id == id } }
        save()
    }

    public func removeAll(phone: String) {
        lock.withLock { tasks.removeAll { $0.phone == phone } }
        save()
    }

    private func save() {
        let snapshot = all
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if snapshot.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else if let data = try? JSONEncoder.journal.encode(snapshot) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

private extension JSONEncoder {
    static var journal: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

private extension JSONDecoder {
    static var journal: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// Carries on an unfinished task: works out what's still to do by looking at
/// both sides, so nothing already done is done twice, then does only that.
/// A file that was cut short is copied again from the start (MTP can't add to
/// half a file), and only items that arrived whole are ever deleted.
public enum ResumeRunner {
    public struct Outcome: Equatable, Sendable {
        /// Files copied (or items moved or deleted) this time.
        public var done: Int
        /// Files or items that were already done before.
        public var alreadyDone: Int
    }

    // MARK: What's left

    /// Phone → Mac: every file under the sources that isn't on the Mac yet with
    /// the same size, at the same place relative to the destination.
    public static func remainingToMac(_ sources: [DeviceItem], inside: [String: [DeviceItem]],
                                      destination: URL) -> PhotoBackup.Plan {
        var plan = PhotoBackup.Plan(toCopy: [], alreadyBackedUp: 0, bytesToCopy: 0, bytesAlreadyBackedUp: 0, replacing: 0)
        for source in sources {
            let files: [(DeviceItem, String)]
            if source.isFolder {
                files = (inside[source.path] ?? []).filter { !$0.isFolder }.map { item in
                    (item, source.name + "/" + String(item.path.dropFirst(source.path.count + 1)))
                }
            } else {
                files = [(source, source.name)]
            }
            for (item, relative) in files {
                let size = macSize(destination.appendingPathComponent(relative))
                if size == item.size {
                    plan.alreadyBackedUp += 1
                    plan.bytesAlreadyBackedUp += item.size
                    continue
                }
                if size != nil { plan.replacing += 1 }
                plan.toCopy.append(PhotoBackup.Entry(item: item, relativePath: relative))
                plan.bytesToCopy += item.size
            }
        }
        plan.toCopy.sort { $0.relativePath < $1.relativePath }
        return plan
    }

    /// A Mac file still to send, with where it goes on the phone.
    public struct Upload: Equatable, Sendable {
        public var file: URL
        /// Phone folder it goes into.
        public var folder: String
        public var name: String
    }

    /// Mac → phone: every file under the sources that the phone doesn't have yet
    /// with the same size (by its phone name), plus the folders to create first.
    /// `onPhone` maps phone paths to sizes for what's already there.
    public static func remainingToPhone(_ sources: [URL], destination: String, renames: [String: String],
                                        onPhone: [String: Int64]) -> (folders: [String], files: [Upload], alreadyDone: Int) {
        var folders: [String] = []
        var files: [Upload] = []
        var already = 0
        let fm = FileManager.default
        func phoneName(_ url: URL) -> String { renames[url.path] ?? url.lastPathComponent }
        func visit(_ url: URL, into folder: String) {
            let name = phoneName(url)
            let path = DevicePath.join(folder, name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
            if isDir.boolValue {
                if onPhone[path] == nil { folders.append(path) }
                let children = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                where !UploadFilter.skips(child) {
                    visit(child, into: path)
                }
            } else if onPhone[path] == macSize(url) {
                already += 1
            } else {
                files.append(Upload(file: url, folder: folder, name: name))
            }
        }
        for source in sources { visit(source, into: destination) }
        return (folders, files, already)
    }

    static func macSize(_ url: URL) -> Int64? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { return nil }
        return Int64(v.fileSize ?? 0)
    }

    // MARK: Doing it

    /// Carries on `task` with `device` (which must be the same phone).
    public static func run(_ task: ResumableTask, device: any DeviceService,
                           progress: @escaping @Sendable (TransferProgress) -> Void) async throws -> Outcome {
        let storage = task.storage
        switch task.kind {
        case .copyToMac, .moveToMac:
            let destination = URL(fileURLWithPath: task.destination)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let sources = try await items(at: task.phonePaths, storage: storage, device: device)
            var inside: [String: [DeviceItem]] = [:]
            for folder in sources where folder.isFolder {
                inside[folder.path] = try await device.allItems(under: folder.path, storage: storage)
            }
            let plan = remainingToMac(sources, inside: inside, destination: destination)
            if !plan.toCopy.isEmpty {
                try await PhotoBackup.run(plan, device: device, destination: destination, progress: progress)
            }
            // Recreate empty folders too, so the Mac copy matches.
            for folder in sources where folder.isFolder {
                for sub in inside[folder.path] ?? [] where sub.isFolder {
                    let rel = folder.name + "/" + String(sub.path.dropFirst(folder.path.count + 1))
                    try? FileManager.default.createDirectory(at: destination.appendingPathComponent(rel), withIntermediateDirectories: true)
                }
                try? FileManager.default.createDirectory(at: destination.appendingPathComponent(folder.name), withIntermediateDirectories: true)
            }
            if task.kind == .moveToMac {
                let check = remainingToMac(sources, inside: inside, destination: destination)
                guard check.toCopy.isEmpty else { throw DeviceError.other("Some files didn’t arrive complete, so nothing was deleted from the phone.") }
                if !sources.isEmpty { try await device.delete(sources.map(\.path), storage: storage) }
            }
            return Outcome(done: plan.toCopy.count, alreadyDone: plan.alreadyBackedUp)

        case .backup:
            let sources = zip(task.phonePaths, task.labels + Array(repeating: "", count: max(0, task.phonePaths.count - task.labels.count)))
                .map { PhotoBackup.Source(storageID: storage, path: $0.0, label: $0.1) }
            let destination = URL(fileURLWithPath: task.destination)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let plan = try await PhotoBackup.plan(sources: sources, device: device, destination: destination)
            if !plan.toCopy.isEmpty {
                try await PhotoBackup.run(plan, device: device, destination: destination, progress: progress)
            }
            return Outcome(done: plan.toCopy.count, alreadyDone: plan.alreadyBackedUp)

        case .copyToPhone, .moveToPhone:
            let sources = task.macPaths.map { URL(fileURLWithPath: $0) }
            var onPhone: [String: Int64] = [:]
            let there = (try? await device.contents(of: task.destination, storage: storage)) ?? []
            for item in there { onPhone[item.path] = item.isFolder ? -1 : item.size }
            for source in sources {
                let path = DevicePath.join(task.destination, task.renames[source.path] ?? source.lastPathComponent)
                if onPhone[path] == -1, let all = try? await device.allItems(under: path, storage: storage) {
                    for item in all { onPhone[item.path] = item.isFolder ? -1 : item.size }
                }
            }
            let left = remainingToPhone(sources, destination: task.destination, renames: task.renames, onPhone: onPhone)
            for folder in left.folders { try await device.makeFolder(at: folder, storage: storage) }
            let total = left.files.reduce(Int64(0)) { $0 + (macSize($1.file) ?? 0) }
            var sent: Int64 = 0
            var count = 0
            for (folder, group) in Dictionary(grouping: left.files, by: \.folder).sorted(by: { $0.key < $1.key }) {
                try Task.checkCancellation()
                // Replace cut-short copies: a different size means it didn't finish.
                let stale = group.map { DevicePath.join(folder, $0.name) }.filter { onPhone[$0] != nil }
                if !stale.isEmpty { try await device.delete(stale, storage: storage) }
                let renames = Dictionary(group.map { ($0.file.path, $0.name) }, uniquingKeysWith: { a, _ in a })
                let base = sent, done = count
                try await device.upload(group.map(\.file), to: folder, storage: storage, renames: renames) { p in
                    var p = p
                    p.bytesDone = base + p.bytesDone
                    p.bytesTotal = total
                    p.filesDone = done + p.filesDone
                    p.filesTotal = left.files.count
                    progress(p)
                }
                sent += group.reduce(Int64(0)) { $0 + (macSize($1.file) ?? 0) }
                count += group.count
            }
            if task.kind == .moveToPhone {
                // Only originals whose every file is now on the phone go to the Trash.
                var after: [String: Int64] = [:]
                for item in (try? await device.contents(of: task.destination, storage: storage)) ?? [] {
                    after[item.path] = item.isFolder ? -1 : item.size
                    if item.isFolder, let all = try? await device.allItems(under: item.path, storage: storage) {
                        for sub in all { after[sub.path] = sub.isFolder ? -1 : sub.size }
                    }
                }
                for source in sources where remainingToPhone([source], destination: task.destination, renames: task.renames, onPhone: after).files.isEmpty
                    && remainingToPhone([source], destination: task.destination, renames: task.renames, onPhone: after).folders.isEmpty {
                    try? FileManager.default.trashItem(at: source, resultingItemURL: nil)
                }
            }
            return Outcome(done: left.files.count, alreadyDone: left.alreadyDone)

        case .moveOnPhone:
            let still = try await device.exists(task.phonePaths, storage: storage)
            let toMove = task.phonePaths.filter { still.contains($0) }
            if !toMove.isEmpty {
                _ = try await device.contents(of: task.destination, storage: storage)
                try await device.move(toMove, storage: storage, into: task.destination)
            }
            return Outcome(done: toMove.count, alreadyDone: task.phonePaths.count - toMove.count)

        case .delete:
            let still = try await device.exists(task.phonePaths, storage: storage)
            let toDelete = task.phonePaths.filter { still.contains($0) }
            if !toDelete.isEmpty { try await device.delete(toDelete, storage: storage) }
            return Outcome(done: toDelete.count, alreadyDone: task.phonePaths.count - toDelete.count)
        }
    }

    /// The phone items at these paths (those that still exist).
    static func items(at paths: [String], storage: UInt32, device: any DeviceService) async throws -> [DeviceItem] {
        var result: [DeviceItem] = []
        for (parent, group) in Dictionary(grouping: paths, by: { DevicePath.parent(of: $0) }) {
            let listing = (try? await device.contents(of: parent, storage: storage)) ?? []
            let wanted = Set(group)
            result += listing.filter { wanted.contains($0.path) }
        }
        return result.sorted { $0.path < $1.path }
    }
}

/// Files never sent to the phone: Finder's own bookkeeping files and links.
public enum UploadFilter {
    public static func skips(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name == ".DS_Store" || name == ".localized" || name.hasPrefix("._") { return true }
        return (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }
}
