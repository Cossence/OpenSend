import AppKit
import DeviceKit
import Observation

/// Scans one of the phone's storages and cleans up what the user picks.
@MainActor
@Observable
final class StorageModel {
    weak var browser: BrowserModel?
    var storageID: UInt32?
    private(set) var report: StorageReport?
    private(set) var isScanning = false
    private(set) var progress: (done: Int, total: Int, folder: String) = (0, 0, "")
    private(set) var skippedFolders: [String] = []
    private(set) var isDeleting = false
    /// The report on screen is the last scan's, not yet checked against the phone.
    /// Nothing can be deleted from it: the phone may have changed since.
    private(set) var isStale = false
    /// A recommendation or category being reviewed; nil shows the overview.
    var openSection: StoragePage.Section?
    private var allItems: [DeviceItem] = []
    private var scanTask: Task<Void, Never>?

    init(browser: BrowserModel) {
        self.browser = browser
        storageID = browser.location?.storage ?? browser.storages.first?.id
    }

    var storages: [DeviceStorage] { browser?.storages ?? [] }
    var storage: DeviceStorage? { storages.first { $0.id == storageID } }
    var deviceName: String { browser?.deviceName ?? "Phone" }

    /// Files found so far and when the scan began, for the live scanning screen.
    private(set) var filesFound = 0
    private(set) var scanStarted = Date()
    /// A report of what's been found so far, refreshed while scanning.
    private(set) var liveReport: StorageReport?

    func scan() {
        guard let device = browser?.device, let storageID else { return }
        scanTask?.cancel()
        isScanning = true
        skippedFolders = []
        filesFound = 0
        liveReport = nil
        scanStarted = Date()
        // Show the last analysis of this storage at once, and check it behind.
        report = nil
        let cache = cacheURL
        isStale = true
        progress = (0, 0, "")
        scanTask = Task {
            defer { isScanning = false }
            if let storage, let (items, last) = await Task.detached(operation: {
                Self.cached(cache).map { ($0, StorageReport(items: $0, capacity: storage.capacity, freeSpace: storage.freeSpace)) }
            }).value, !Task.isCancelled {
                allItems = items
                report = last
            }
            do {
                // Fast path: the whole phone in one or a few batch requests.
                if let kalam = device as? KalamDevice,
                   let items = try? await kalam.scanStorage(storageID), !items.isEmpty {
                    try Task.checkCancellation()
                    allItems = items
                } else {
                    try Task.checkCancellation()
                    allItems = try await scanFolderByFolder(device, storageID)
                }
                isStale = false
                await rebuild(refreshSpace: true)
                NSSound(named: "Glass")?.play()
            } catch is CancellationError {
            } catch {
                browser?.show(error)
            }
        }
    }

    /// For phones without batch listing: two levels first, then each folder in
    /// its own request, so progress moves and the browser can work in between.
    private func scanFolderByFolder(_ device: any DeviceService, _ storageID: UInt32) async throws -> [DeviceItem] {
        let top = try await device.contents(of: "/", storage: storageID)
        var items = top
        var work: [DeviceItem] = []
        for folder in top where folder.isFolder {
            let children = (try? await device.contents(of: folder.path, storage: storageID)) ?? []
            items += children
            for child in children where child.isFolder {
                let lower = child.path.lowercased()
                if lower == "/android/data" || lower == "/android/media" {
                    let apps = (try? await device.contents(of: child.path, storage: storageID)) ?? []
                    items += apps
                    work += apps.filter(\.isFolder)
                } else {
                    work.append(child)
                }
            }
        }
        var lastUpdate = Date.distantPast
        for (index, folder) in work.enumerated() {
            try Task.checkCancellation()
            progress = (index, work.count, folder.path.split(separator: "/").prefix(3).joined(separator: " › "))
            do {
                items += try await device.allItems(under: folder.path, storage: storageID)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                skippedFolders.append(folder.path)
            }
            filesFound = items.count
            if Date().timeIntervalSince(lastUpdate) > 0.6, let storage {
                liveReport = StorageReport(items: items, capacity: storage.capacity, freeSpace: storage.freeSpace)
                lastUpdate = Date()
            }
        }
        progress = (work.count, work.count, "")
        return items
    }

    func cancelScan() { scanTask?.cancel() }

    private func rebuild(refreshSpace: Bool) async {
        if refreshSpace, let fresh = try? await browser?.device?.storages() {
            browser?.updateStorages(fresh)
        }
        guard let storage else { return }
        // Sorting tens of thousands of files and saving them takes seconds:
        // off the main thread, so the scanning ring keeps moving.
        let items = allItems, capacity = storage.capacity, free = storage.freeSpace
        let url = isStale ? nil : cacheURL
        report = await Task.detached(priority: .userInitiated) {
            StorageReport(items: items, capacity: capacity, freeSpace: free)
        }.value
        guard let url else { return }
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(items) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Where this phone's last analysis is kept; nil for a phone with no serial number.
    private var cacheURL: URL? {
        guard let serial = browser?.device?.info.serialNumber, !serial.isEmpty, let storageID else { return nil }
        let name = serial.filter { $0.isLetter || $0.isNumber }
        return URL.applicationSupportDirectory.appending(path: "OpenSend/scans/\(name)-\(storageID).json")
    }

    private nonisolated static func cached(_ url: URL?) -> [DeviceItem]? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([DeviceItem].self, from: data)
    }

    /// Deletes for good, after the user confirms. Phones have no undo over USB.
    func delete(_ items: [DeviceItem]) {
        guard let device = browser?.device, let storageID, !items.isEmpty, !isStale else { return }
        let total = items.reduce(0) { $0 + $1.size }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = items.count == 1
            ? "Delete “\(items[0].name)” from \(deviceName)?"
            : "Delete \(items.count.formatted()) items (\(Formatting.size(total))) from \(deviceName)?"
        alert.informativeText = "They’ll be deleted immediately. You can’t undo this action."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        isDeleting = true
        Task {
            defer { isDeleting = false }
            let paths = items.map(\.path)
            var failed = false
            // In batches, so one bad file doesn't stop the rest.
            for start in stride(from: 0, to: paths.count, by: 100) {
                let batch = Array(paths[start..<min(start + 100, paths.count)])
                do { try await device.delete(batch, storage: storageID) } catch { failed = true }
            }
            let removed = Set(paths)
            allItems.removeAll { item in removed.contains(item.path) || removed.contains { item.path.hasPrefix($0 + "/") } }
            browser?.invalidate(paths: paths, storage: storageID)
            await rebuild(refreshSpace: true)
            if failed {
                browser?.alert = AlertInfo(title: "Some items couldn’t be deleted.",
                                           message: "The phone refused some of them. Try again, or delete them on the phone.")
            }
        }
    }

    /// Copies the items to a Mac folder the user chooses, then deletes them from the phone.
    func backUpThenDelete(_ items: [DeviceItem]) {
        guard let browser, let device = browser.device, !items.isEmpty, !isStale else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Copy, Then Delete"
        panel.message = "Choose where to keep \(items.count.formatted()) items. They’re deleted from the phone only after they’ve all been copied."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        browser.transfers.download(items, from: device, to: folder) { [weak self] success in
            guard success, let self, let device = self.browser?.device, let storageID = self.storageID else { return }
            Task {
                try? await device.delete(items.map(\.path), storage: storageID)
                let removed = Set(items.map(\.path))
                self.allItems.removeAll { removed.contains($0.path) }
                self.browser?.invalidate(paths: Array(removed), storage: storageID)
                await self.rebuild(refreshSpace: true)
            }
        }
    }

    func showInBrowser(_ path: String) {
        guard let browser, let storageID else { return }
        Task { await browser.go(to: Location(storage: storageID, path: path)) }
    }
}
