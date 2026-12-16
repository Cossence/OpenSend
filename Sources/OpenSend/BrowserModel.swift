import AppKit
import DeviceKit
import Observation
import SwiftUI

enum ViewMode: String, CaseIterable, Identifiable {
    case icons, list, columns
    var id: String { rawValue }

    var title: String {
        switch self {
        case .icons: "as Icons"
        case .list: "as List"
        case .columns: "as Columns"
        }
    }

    var symbol: String {
        switch self {
        case .icons: "square.grid.2x2"
        case .list: "list.bullet"
        case .columns: "rectangle.split.3x1"
        }
    }
}

enum ConnectionState: Equatable {
    /// Looking for a phone.
    case searching
    /// No phone yet, or one that needs something from the user.
    case waiting(DeviceError?)
    case connected
}

/// Where the window is looking: a folder on one of the device's storages.
struct Location: Hashable {
    var storage: UInt32
    var path: String
}

/// One window's state, like a Finder window: where it is, what's selected and how it's shown.
@MainActor
@Observable
final class BrowserModel {
    // Connection
    private(set) var state: ConnectionState = .searching
    private(set) var device: (any DeviceService)?
    private(set) var storages: [DeviceStorage] = []
    private(set) var isDemo = false

    // Location and contents
    private(set) var location: Location?
    private(set) var items: [DeviceItem] = []
    private(set) var isLoading = false
    var listings: [Location: [DeviceItem]] = [:]
    private var backStack: [Location] = []
    private var forwardStack: [Location] = []

    // Column view: the folders shown left to right, ending at `location`.
    private(set) var columnTrail: [String] = ["/"]

    // Selection and editing
    var selection: Set<DeviceItem.ID> = []
    var renamingID: DeviceItem.ID?
    var sortOrder: [KeyPathComparator<DeviceItem>] = [KeyPathComparator(\.name, comparator: .localizedStandard)]
    var searchText = ""

    // View options, remembered like Finder remembers them
    var viewMode: ViewMode = ViewMode(rawValue: UserDefaults.standard.string(forKey: "viewMode") ?? "") ?? .icons {
        didSet { UserDefaults.standard.set(viewMode.rawValue, forKey: "viewMode") }
    }
    var iconSize: Double = UserDefaults.standard.object(forKey: "iconSize") as? Double ?? 72 {
        didSet { UserDefaults.standard.set(iconSize, forKey: "iconSize") }
    }
    var showHiddenFiles: Bool = UserDefaults.standard.bool(forKey: "showHiddenFiles") {
        didSet { UserDefaults.standard.set(showHiddenFiles, forKey: "showHiddenFiles") }
    }
    var showPreviewPane = false
    var showPathBar: Bool = UserDefaults.standard.object(forKey: "showPathBar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showPathBar, forKey: "showPathBar") }
    }
    var showStatusBar: Bool = UserDefaults.standard.object(forKey: "showStatusBar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showStatusBar, forKey: "showStatusBar") }
    }

    var showMacPane: Bool = UserDefaults.standard.bool(forKey: "showMacPane") {
        didSet { UserDefaults.standard.set(showMacPane, forKey: "showMacPane") }
    }
    let macPane = MacPaneModel()

    /// Lets the Storage window find the window it belongs to.
    let id = UUID()
    nonisolated(unsafe) static var registry: [UUID: WeakModel] = [:]

    var alert: AlertInfo?
    let transfers = TransferCenter()
    /// Unfinished tasks for the connected phone, waiting for the person to choose Resume.
    var resumeOffer: [ResumableTask] = []
    /// The pane last clicked, for ⌘C and ⌘V.
    var activePane: Pane = .phone
    @ObservationIgnored let thumbnails = ThumbnailLoader()
    let quickLook = QuickLookController()
    private var monitor: USBMonitor?
    private var connectTask: Task<Void, Never>?

    init() {
        quickLook.model = self
        thumbnails.model = self
        Self.registry[id] = WeakModel(self)
    }

    /// Every item this window has listed, for resolving dragged item ids.
    var knownItems: [DeviceItem] {
        var seen = Set<DeviceItem.ID>()
        return listings.values.joined().filter { seen.insert($0.id).inserted }
    }

    /// Forget cached listings after files change on the phone (e.g. a cleanup).
    func invalidate(paths: [String], storage: UInt32) {
        phoneIndex[storage] = nil
        for path in paths {
            listings[Location(storage: storage, path: DevicePath.parent(of: path))] = nil
            listings = listings.filter { !($0.key.storage == storage && $0.key.path.hasPrefix(path)) }
        }
        if let location { Task { await load(location, quietly: true) } }
    }

    // MARK: Connecting

    func start() {
        guard monitor == nil else { return }
        let monitor = USBMonitor { [weak self] in
            Task { @MainActor in self?.usbChanged() }
        }
        monitor.start()
        self.monitor = monitor
        connect()
    }

    private func usbChanged() {
        if isDemo { return }
        if state == .connected {
            // Check the phone is still there by reloading; a failure means it left.
            Task { await reload(quietly: true) }
        } else {
            connect()
        }
    }

    func connect() {
        connectTask?.cancel()
        guard KalamDevice.isEngineAvailable else {
            state = .waiting(.engineUnavailable(KalamDevice.engineLoadError ?? ""))
            return
        }
        if case .waiting = state {} else { state = .searching }
        connectTask = Task {
            var device: KalamDevice?
            do {
                device = try await KalamDevice.connect()
                try await attach(device!, demo: false)
            } catch {
                // Release a half-open session before trying again.
                await device?.disconnect()
                let problem = (error as? DeviceError) ?? .other(error.localizedDescription)
                // Ask macOS what's going on with the phone, to name the cause.
                diagnosis = await Task.detached { PhoneDiagnosis.current() }.value
                state = .waiting(problem == .noDevice ? nil : problem)
                retryWhileWaitingForPhone(problem)
                watchBlocker()
            }
        }
    }

    /// While the phone is locked or asking "Allow access?", keep checking so
    /// the files appear as soon as the user taps Allow, with no button to press.
    private func retryWhileWaitingForPhone(_ problem: DeviceError) {
        guard problem == .allowAccessNeeded || problem == .deviceLocked || problem == .deviceBusy else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            if case .waiting(let current) = state, current == problem, !isDemo { connect() }
        }
    }

    /// What macOS reports about the phone while it can't be opened.
    var diagnosis: PhoneDiagnosis = .noPhone

    /// While another app holds the phone, check every 1.5 s (a cheap registry
    /// read, no USB traffic) and connect as soon as it lets go.
    private func watchBlocker() {
        guard case .blocked = diagnosis else { return }
        blockerWatch?.cancel()
        blockerWatch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard case .waiting = state, !isDemo else { return }
                let now = await Task.detached { PhoneDiagnosis.current() }.value
                if case .blocked = now { diagnosis = now; continue }
                diagnosis = now
                connect()
                return
            }
        }
    }
    @ObservationIgnored private var blockerWatch: Task<Void, Never>?

    /// Quits the program holding the phone, then connects.
    func quitBlocker(_ blocker: USBBlocker) {
        blockerWatch?.cancel()
        state = .searching
        connectTask?.cancel()
        connectTask = Task {
            // macOS restarts Image Capture's helper (ptpcamerad) the moment the
            // phone is free, so stop it and claim the phone straight away, a
            // few times if it wins the race.
            for attempt in 0..<4 {
                let now = await Task.detached { PhoneDiagnosis.current() }.value
                if case .blocked(_, let holder) = now { Self.stop(holder) } else if attempt > 0 { break }
                for _ in 0..<20 { // up to 1 s for it to let go
                    try? await Task.sleep(for: .milliseconds(50))
                    if case .blocked = await Task.detached(operation: { PhoneDiagnosis.current() }).value { continue }
                    break
                }
                if let device = try? await KalamDevice.connect() {
                    do {
                        try await attach(device, demo: false)
                        return
                    } catch {
                        await device.disconnect()
                    }
                }
            }
            diagnosis = await Task.detached { PhoneDiagnosis.current() }.value
            state = .waiting(.deviceBusy)
            if case .blocked(_, let holder) = diagnosis {
                alert = AlertInfo(title: "\(holder.displayName) keeps taking the phone back.",
                                  message: "macOS restarts it as soon as it’s stopped. Unplug the phone, plug it in again, and choose Try Again. If it still happens, in Image Capture select the phone and set “Connecting this phone opens” to No application.")
            }
            watchBlocker()
        }
    }

    /// Asks the app or helper holding the phone to quit.
    private static func stop(_ blocker: USBBlocker) {
        if let app = NSRunningApplication(processIdentifier: blocker.pid), app.activationPolicy != .prohibited {
            app.terminate()
        } else {
            kill(blocker.pid, SIGTERM)
        }
    }

    /// "Try Again": shows that it's trying, then connects.
    func tryAgain() {
        state = .searching
        connect()
    }

    #if DEBUG
    func openDemoPhone() {
        Task {
            do {
                try await attach(try DemoDevice(), demo: true)
            } catch {
                show(error)
            }
        }
    }
    #endif

    private func attach(_ device: any DeviceService, demo: Bool) async throws {
        let storages = try await device.storages()
        guard let first = storages.first else { throw DeviceError.allowAccessNeeded }
        self.device = device
        self.storages = storages
        self.isDemo = demo
        storageModel = StorageModel(browser: self)
        listings = [:]
        phoneIndex = [:]
        phoneResults = []
        favourites = FavouriteList.load(phone: favouritesKey(for: device))
        backStack = []
        forwardStack = []
        state = .connected
        // Unfinished tasks from last time: offered, never started by themselves.
        resumeOffer = transfers.journal.pending(phone: TransferCenter.phoneKey(device))
            .filter { task in !transfers.activeJobs.contains { $0.resumable?.id == task.id } }
        await go(to: Location(storage: first.id, path: "/"), recordHistory: false)
        await setUpFastCopies()
    }

    func eject() {
        let device = device
        Task { await device?.disconnect() }
        detach(.noDevice)
    }

    private func detach(_ reason: DeviceError?) {
        quickLook.close()
        device = nil
        storages = []
        location = nil
        items = []
        selection = []
        listings = [:]
        phoneIndex = [:]
        phoneResults = []
        isDemo = false
        state = .waiting(reason == .noDevice ? nil : reason)
    }

    var deviceName: String { device?.info.displayName ?? "Phone" }

    func updateStorages(_ fresh: [DeviceStorage]) { if !fresh.isEmpty { storages = fresh } }

    /// The Storage page's state. Recreated for each phone that connects.
    @ObservationIgnored lazy var storageModel = StorageModel(browser: self)
    /// Showing the Storage page instead of files.
    var showingStorage = false
    /// The "Back Up Photos & Videos" sheet.
    var showingBackup = false
    /// Help ▸ Test Connection Speed.
    var showingSpeedTest = false

    // Organising (see BrowserModel+Organize.swift)
    /// Phone folders pinned to the sidebar, for this phone.
    var favourites = FavouriteList()
    /// Searching this folder or the whole phone.
    var searchScope: SearchScope = .folder
    /// Every item on each storage, for searching the whole phone. Built on first search.
    @ObservationIgnored var phoneIndex: [UInt32: [DeviceItem]] = [:]
    var isIndexing = false
    /// Results of searching the whole phone, shown instead of the folder.
    var phoneResults: [DeviceItem] = []
    /// Items waiting for "Move to…" to pick a folder.
    var moveCandidates: [DeviceItem]?
    /// Whether adb found this phone, when "Faster copies over USB debugging" is on.
    var fastCopyStatus: ADBBridge.Status?

    var currentStorage: DeviceStorage? {
        storages.first { $0.id == location?.storage }
    }

    // MARK: Navigation

    var canGoBack: Bool { showingStorage || !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { (location?.path ?? "/") != "/" }

    var title: String {
        if showingStorage { return "Storage" }
        guard let location else { return deviceName }
        return location.path == "/" ? (currentStorage?.name ?? deviceName) : DevicePath.name(of: location.path)
    }

    func go(to new: Location, recordHistory: Bool = true, select: DeviceItem.ID? = nil) async {
        if recordHistory, let location, location != new {
            backStack.append(location)
            forwardStack.removeAll()
        }
        location = new
        showingStorage = false
        searchText = ""
        renamingID = nil
        selection = select.map { [$0] } ?? []
        if viewMode != .columns || !columnTrail.contains(new.path) || columnTrail.first != "/" {
            columnTrail = DevicePath.ancestry(of: new.path)
        }
        // Like Finder: switch to the new folder straight away rather than
        // leaving the old one on screen while the phone answers.
        items = listings[new] ?? []
        await load(new)
    }

    func open(storage: DeviceStorage) {
        Task { await go(to: Location(storage: storage.id, path: "/")) }
    }

    func goBack() {
        // On the Storage page, Back leaves a list first, then the page itself.
        if showingStorage {
            if storageModel.openSection != nil { storageModel.openSection = nil } else { showingStorage = false }
            return
        }
        guard let previous = backStack.popLast(), let location else { return }
        forwardStack.append(location)
        Task { await go(to: previous, recordHistory: false) }
    }

    func goForward() {
        guard let next = forwardStack.popLast(), let location else { return }
        backStack.append(location)
        Task { await go(to: next, recordHistory: false) }
    }

    /// ⌘↑: go to the enclosing folder and select the folder you came from.
    func goUp() {
        guard let location, canGoUp else { return }
        let from = DeviceItem(path: location.path, name: "", isFolder: true, size: 0, modified: nil, storageID: location.storage)
        Task { await go(to: Location(storage: location.storage, path: DevicePath.parent(of: location.path)), select: from.id) }
    }

    func goToFolder(_ path: String) {
        guard let location else { return }
        Task { await go(to: Location(storage: location.storage, path: path)) }
    }

    /// Double-click or ⌘↓: open a folder in place, or a file in its default Mac app.
    func open(_ item: DeviceItem) {
        if item.isFolder {
            Task { await go(to: Location(storage: item.storageID, path: item.path)) }
        } else {
            Task {
                do {
                    let url = try await localCopy(of: item)
                    NSWorkspace.shared.open(url)
                } catch { show(error) }
            }
        }
    }

    func openSelection() {
        selectedItems.forEach(open)
    }

    func reload(quietly: Bool = false) async {
        guard let location else { return }
        listings[location] = nil
        do {
            storages = try await device?.storages() ?? storages
        } catch let error as DeviceError where error == .disconnected || error == .noDevice {
            detach(nil)
            connect()
            return
        } catch {}
        await load(location, quietly: quietly)
    }

    func load(_ location: Location, quietly: Bool = false) async {
        if let cached = listings[location] {
            if self.location == location { items = cached }
            return
        }
        guard let device else { return }
        // Show the spinner only if the phone is slow to answer, so quick
        // folders open without a flash.
        let spinner = quietly ? nil : Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { isLoading = true }
        }
        defer { spinner?.cancel(); isLoading = false }
        do {
            let result = try await device.contents(of: location.path, storage: location.storage)
            listings[location] = result
            if self.location == location {
                items = result
                selection = selection.filter { id in result.contains { $0.id == id } }
            }
        } catch let error as DeviceError where error == .disconnected || error == .noDevice {
            detach(nil)
            connect()
        } catch {
            if !quietly { show(error) }
        }
    }

    /// Contents of a folder for the column view, loading it if needed.
    func listing(of path: String) -> [DeviceItem]? {
        guard let storage = location?.storage else { return nil }
        let key = Location(storage: storage, path: path)
        if let cached = listings[key] { return filtered(cached) }
        Task { await load(key, quietly: true); }
        return nil
    }

    /// Column view: clicking an item in column `index`.
    func selectInColumn(_ item: DeviceItem, column index: Int) {
        guard let location else { return }
        columnTrail = Array(columnTrail.prefix(index + 1))
        if item.isFolder {
            columnTrail.append(item.path)
            self.location = Location(storage: location.storage, path: item.path)
            selection = [item.id]
            Task { await load(Location(storage: location.storage, path: item.path), quietly: true) }
        } else {
            self.location = Location(storage: location.storage, path: columnTrail.last ?? "/")
            items = listings[self.location!] ?? items
            selection = [item.id]
        }
    }

    // MARK: Contents as shown

    private func filtered(_ list: [DeviceItem]) -> [DeviceItem] {
        var result = showHiddenFiles ? list : list.filter { !$0.isHidden }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(query) }
        }
        return result.sorted(using: sortOrder)
    }

    /// Filtered and sorted once per change, not on every redraw (selection
    /// clicks redraw the view; re-sorting hundreds of names each time is slow).
    var visibleItems: [DeviceItem] {
        if isSearchingPhone { return phoneResults.sorted(using: sortOrder) }
        let inputs = VisibleInputs(items: items, hidden: showHiddenFiles, search: searchText, sort: sortOrder.description)
        if let memo = visibleMemo, memo.inputs == inputs { return memo.result }
        let result = filtered(items)
        visibleMemo = (inputs, result)
        return result
    }
    @ObservationIgnored private var visibleMemo: (inputs: VisibleInputs, result: [DeviceItem])?

    private struct VisibleInputs: Equatable {
        let items: [DeviceItem]
        let hidden: Bool
        let search: String
        let sort: String
    }

    var selectedItems: [DeviceItem] {
        let all = Array(listings.values.joined()) + (isSearchingPhone ? phoneResults : [])
        var seen = Set<DeviceItem.ID>()
        return all.filter { selection.contains($0.id) && seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Files

    /// Downloads one file into the cache (if needed) and returns its local URL,
    /// for Quick Look, thumbnails, opening and dragging.
    func localCopy(of item: DeviceItem) async throws -> URL {
        guard let device else { throw DeviceError.noDevice }
        let folder = LocalCache.folder(for: item, device: device.info)
        let url = folder.appendingPathComponent(item.name, isDirectory: item.isFolder)
        if LocalCache.isFresh(url, for: item) {
            LocalCache.touch(url)
            return url
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await device.download([item.path], storage: item.storageID, to: folder) { _ in }
        LocalCache.markFresh(url, for: item)
        LocalCache.touch(url)
        LocalCache.trimSoon()
        return url
    }

    /// Copies items to a folder on the Mac, asking about name clashes like Finder does.
    func copyToMac(_ items: [DeviceItem], destination: URL) {
        guard let device, !items.isEmpty else { return }
        transfers.download(items, from: device, to: destination)
    }

    func copySelectionToDownloads() {
        copyToMac(selectedItems, destination: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
    }

    /// "Copy to…": asks where, with the standard folder picker.
    func chooseFolderAndCopySelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Copy"
        panel.message = items.count == 1 ? "Choose where to copy “\(items[0].name)”." : "Choose where to copy \(items.count) items."
        if panel.runModal() == .OK, let url = panel.url {
            copyToMac(items, destination: url)
        }
    }

    /// Files dropped from Finder, or chosen with "Copy from Mac…".
    func upload(_ urls: [URL], into folder: String? = nil) {
        guard let device, let location else { return }
        // Ignore drags that started in this app (they point into our own cache).
        let urls = urls.filter { !$0.path.hasPrefix(LocalCache.root.path) }
        guard !urls.isEmpty else { return }
        let target = Location(storage: location.storage, path: folder ?? location.path)
        transfers.upload(urls, with: device, to: target) { [weak self] in
            guard let self else { return }
            listings[target] = nil
            if self.location == target { Task { await self.load(target, quietly: true) } }
        }
    }

    func chooseFilesToUpload() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Copy to \(deviceName)"
        if panel.runModal() == .OK { upload(panel.urls) }
    }

    /// ⇧⌘N: creates "untitled folder" and starts renaming it, as Finder does.
    func newFolder() {
        guard let device, let location else { return }
        let name = DevicePath.uniqueName(for: "untitled folder", existing: Set(items.map(\.name)))
        let path = DevicePath.join(location.path, name)
        Task {
            do {
                try await device.makeFolder(at: path, storage: location.storage)
                listings[location] = nil
                await load(location, quietly: true)
                let id = DeviceItem(path: path, name: name, isFolder: true, size: 0, modified: nil, storageID: location.storage).id
                selection = [id]
                renamingID = id
            } catch { show(error) }
        }
    }

    func beginRename() {
        guard selection.count == 1 else { return }
        renamingID = selection.first
    }

    func commitRename(_ item: DeviceItem, to newName: String) {
        renamingID = nil
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let device, !name.isEmpty, name != item.name else { return }
        if let problem = AndroidNames.problem(with: name) {
            alert = AlertInfo(title: "The name “\(name)” can’t be used.", message: problem + " Try “\(AndroidNames.safe(name))”.")
            return
        }
        // Android's storage ignores case: "Photos" and "photos" clash (renaming one item's case is fine).
        if items.contains(where: { $0.id != item.id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            alert = AlertInfo(title: "The name “\(name)” is already taken.", message: "Please choose a different name.")
            return
        }
        Task {
            do {
                try await device.rename(item.path, to: name, storage: item.storageID)
                favourites.pathChanged(item.storageID, from: item.path, to: DevicePath.join(item.parentPath, name))
                saveFavourites()
                phoneIndex[item.storageID] = nil
                let parent = Location(storage: item.storageID, path: item.parentPath)
                listings[parent] = nil
                await load(parent, quietly: true)
                selection = [DeviceItem(path: DevicePath.join(item.parentPath, name), name: name, isFolder: item.isFolder,
                                        size: 0, modified: nil, storageID: item.storageID).id]
            } catch { show(error) }
        }
    }

    /// ⌘⌫. Phones have no Trash, so this asks first, like deleting on a network volume.
    func deleteSelection() {
        let targets = selectedItems
        guard let device, !targets.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = targets.count == 1
            ? "Are you sure you want to delete “\(targets[0].name)”?"
            : "Are you sure you want to delete the \(targets.count) selected items?"
        alert.informativeText = "This item will be deleted immediately. You can’t undo this action."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let records = Dictionary(grouping: targets, by: \.storageID).map { storage, group in
            ResumableTask(kind: .delete, phone: TransferCenter.phoneKey(device),
                          title: group.count == 1 ? "Deleting “\(group[0].name)”" : "Deleting \(group.count) items",
                          storage: storage, phonePaths: group.map(\.path), destination: "/")
        }
        for record in records { transfers.journal.add(record) }
        Task {
            do {
                for (storage, group) in Dictionary(grouping: targets, by: \.storageID) {
                    try await device.delete(group.map(\.path), storage: storage)
                    for record in records where record.storage == storage { transfers.journal.remove(record.id) }
                    for item in group { favourites.deleted(storage, item.path) }
                    phoneIndex[storage] = nil
                }
                saveFavourites()
                phoneResults.removeAll { item in targets.contains { $0.id == item.id } }
                for parent in Set(targets.map { Location(storage: $0.storageID, path: $0.parentPath) }) {
                    listings[parent] = nil
                }
                selection = []
                if let location { await load(location, quietly: true) }
            } catch {
                let reason = TransferMath.friendlyMessage(for: error, toMac: false)
                for record in records { transfers.journal.update(record.id) { $0.reason = reason } }
                show(error)
            }
        }
    }

    func revealCopiesInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: Errors

    func show(_ error: Error) {
        if let error = error as? DeviceError {
            alert = AlertInfo(title: "The operation can’t be completed.", message: error.message)
        } else {
            alert = AlertInfo(title: "The operation can’t be completed.", message: error.localizedDescription)
        }
    }
}

struct AlertInfo: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// Files fetched from the device for Quick Look, thumbnails, opening and dragging.
/// Copies of phone files made for Quick Look, opening, dragging and
/// thumbnails, in ~/Library/Caches/OpenSend. Nothing is ever written to the phone.
/// Kept under `limit`: the files used longest ago are removed first.
enum LocalCache {
    static let root: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("OpenSend", isDirectory: true)

    static let limit: Int64 = 1_000_000_000

    /// Marks a copy as just used. (The modification date is the phone's own date,
    /// so the access date records use.)
    static func touch(_ url: URL) {
        var values = URLResourceValues()
        values.contentAccessDate = Date()
        var url = url
        try? url.setResourceValues(values)
    }

    private static let trimQueue = DispatchQueue(label: "OpenSend.cache-trim", qos: .utility)
    nonisolated(unsafe) private static var trimPending = false

    /// Trims in the background, at most once per burst of new copies.
    static func trimSoon() {
        trimQueue.async {
            guard !trimPending else { return }
            trimPending = true
            trimQueue.asyncAfter(deadline: .now() + 2) {
                trimPending = false
                trim()
            }
        }
    }

    static func trim(to maxBytes: Int64 = limit) {
        let files = entries()
        var total = files.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }
        for file in files.sorted(by: { $0.used < $1.used }) {
            guard total > maxBytes else { break }
            if (try? FileManager.default.removeItem(at: file.url)) != nil { total -= file.size }
        }
    }

    static func size() -> Int64 { entries().reduce(0) { $0 + $1.size } }

    private static func entries() -> [(url: URL, size: Int64, used: Date)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .contentAccessDateKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        var result: [(URL, Int64, Date)] = []
        for case let url as URL in walker {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            result.append((url, Int64(v.totalFileAllocatedSize ?? 0),
                           v.contentAccessDate ?? v.contentModificationDate ?? .distantPast))
        }
        return result
    }

    static func folder(for item: DeviceItem, device: DeviceInfo) -> URL {
        let deviceFolder = (device.serialNumber.isEmpty ? device.displayName : device.serialNumber)
            .replacingOccurrences(of: "/", with: "-")
        var url = root.appendingPathComponent(deviceFolder).appendingPathComponent(String(item.storageID))
        for part in item.parentPath.split(separator: "/") { url.appendPathComponent(String(part)) }
        return url
    }

    /// A cached copy is reused only while the device reports the same size and date.
    static func isFresh(_ url: URL, for item: DeviceItem) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var buffer = [UInt8](repeating: 0, count: 128)
        let length = getxattr(url.path, attribute, &buffer, buffer.count, 0, 0)
        guard length > 0 else { return false }
        return String(decoding: buffer.prefix(length), as: UTF8.self) == signature(item)
    }

    /// Records the device's size and date on the cached copy itself.
    static func markFresh(_ url: URL, for item: DeviceItem) {
        let value = Array(signature(item).utf8)
        setxattr(url.path, attribute, value, value.count, 0, 0)
    }

    private static let attribute = "com.opensend.source"
    private static func signature(_ item: DeviceItem) -> String {
        "\(item.size)-\(item.modified?.timeIntervalSince1970 ?? 0)"
    }
}

final class WeakModel {
    weak var model: BrowserModel?
    init(_ model: BrowserModel) { self.model = model }
}
