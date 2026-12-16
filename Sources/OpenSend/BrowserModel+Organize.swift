import AppKit
import DeviceKit

enum SearchScope: String, Hashable {
    case folder, phone
}

/// Moving, favourites and searching the whole phone.
extension BrowserModel {
    // MARK: Favourites

    func favouritesKey(for device: any DeviceService) -> String {
        device.info.serialNumber.isEmpty ? device.info.displayName : device.info.serialNumber
    }

    func saveFavourites() {
        guard let device else { return }
        favourites.save(phone: favouritesKey(for: device))
    }

    func isFavourite(_ item: DeviceItem) -> Bool {
        favourites.contains(item.storageID, item.path)
    }

    /// Finder's File ▸ Add to Sidebar (⌃⌘T), for phone folders.
    func toggleFavourite(_ item: DeviceItem) {
        guard item.isFolder else { return }
        if isFavourite(item) { favourites.remove(item.storageID, item.path) } else { favourites.add(item.storageID, item.path) }
        saveFavourites()
    }

    func addSelectionToSidebar() {
        for item in selectedItems where item.isFolder && !isFavourite(item) { favourites.add(item.storageID, item.path) }
        saveFavourites()
    }

    func open(_ favourite: Favourite) {
        Task {
            guard let device else { return }
            // A folder deleted or renamed outside the app: say so and unpin it.
            if favourite.path != "/" {
                let found = (try? await device.exists([favourite.path], storage: favourite.storageID)) ?? [favourite.path]
                if !found.contains(favourite.path) {
                    favourites.remove(favourite.storageID, favourite.path)
                    saveFavourites()
                    alert = AlertInfo(title: "“\(favourite.name)” can’t be found.",
                                      message: "It may have been renamed or deleted on the phone, so it was removed from the sidebar.")
                    return
                }
            }
            showingStorage = false
            await go(to: Location(storage: favourite.storageID, path: favourite.path))
        }
    }

    // MARK: Search the whole phone

    var isSearchingPhone: Bool {
        searchScope == .phone && !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Called when the search text or scope changes.
    func searchChanged() {
        guard isSearchingPhone, let storage = location?.storage else {
            phoneResults = []
            return
        }
        if let index = phoneIndex[storage] {
            phoneResults = PhoneSearch.matches(index, query: searchText, includeHidden: showHiddenFiles)
            return
        }
        guard !isIndexing, let device else { return }
        isIndexing = true
        Task {
            defer { isIndexing = false }
            do {
                let all: [DeviceItem]
                if let kalam = device as? KalamDevice, let fast = try? await kalam.scanStorage(storage) {
                    all = fast // one batch request: about 30 s for 30,000 files
                } else {
                    all = try await device.allItems(under: "/", storage: storage)
                }
                phoneIndex[storage] = all
                searchChanged()
            } catch {
                show(error)
            }
        }
    }

    /// For a search result: open its folder with it selected.
    func showInEnclosingFolder(_ item: DeviceItem) {
        searchText = ""
        searchScope = .folder
        phoneResults = []
        Task { await go(to: Location(storage: item.storageID, path: item.parentPath), select: item.id) }
    }

    // MARK: Moving within the phone

    func chooseFolderAndMoveSelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        moveCandidates = items
    }

    /// Moves items into a phone folder, asking about name clashes like Finder.
    func move(_ items: [DeviceItem], into folder: String) {
        guard let device, let storage = items.first?.storageID else { return }
        let moving: [DeviceItem]
        do {
            moving = try MovePlan.itemsToMove(items.filter { $0.storageID == storage }, into: folder)
        } catch MovePlan.Problem.intoItself(let name) {
            alert = AlertInfo(title: "“\(name)” can’t be moved into itself.", message: "Choose a different folder.")
            return
        } catch { show(error); return }
        guard !moving.isEmpty else { return }
        let record = ResumableTask(kind: .moveOnPhone, phone: TransferCenter.phoneKey(device),
                                   title: moving.count == 1 ? "Moving “\(moving[0].name)”" : "Moving \(moving.count) items",
                                   storage: storage, phonePaths: moving.map(\.path), destination: folder)
        Task {
            do {
                let there = try await device.contents(of: folder, storage: storage)
                guard let decisions = ConflictResolver.resolve(names: moving.map(\.name), existing: Set(there.map(\.name))) else { return }
                let replace = moving.filter { decisions[$0.name] == .replace }.map { DevicePath.join(folder, $0.name) }
                if !replace.isEmpty { try await device.delete(replace, storage: storage) }
                var taken = Set(there.map(\.name)).union(moving.map(\.name))
                var renames: [(String, String)] = []
                let direct = moving.filter { decisions[$0.name] != .skip && decisions[$0.name] != .keepBoth }
                var tracked = record
                tracked.phonePaths = direct.map(\.path)
                if !direct.isEmpty { transfers.journal.add(tracked) }
                if !direct.isEmpty { try await device.move(direct.map(\.path), storage: storage, into: folder) }
                transfers.journal.remove(record.id)
                // Keep Both: rename in place first, then move.
                for item in moving where decisions[item.name] == .keepBoth {
                    let name = DevicePath.uniqueName(for: item.name, existing: taken)
                    taken.insert(name)
                    try await device.rename(item.path, to: name, storage: storage)
                    try await device.move([DevicePath.join(item.parentPath, name)], storage: storage, into: folder)
                    renames.append((item.path, DevicePath.join(folder, name)))
                }
                for item in direct { favourites.pathChanged(storage, from: item.path, to: DevicePath.join(folder, item.name)) }
                for (old, new) in renames { favourites.pathChanged(storage, from: old, to: new) }
                saveFavourites()
                invalidate(paths: moving.map(\.path) + [DevicePath.join(folder, "x")], storage: storage)
                phoneResults = []
                selection = []
            } catch {
                transfers.journal.update(record.id) { $0.reason = TransferMath.friendlyMessage(for: error, toMac: false) }
                show(error)
                invalidate(paths: moving.map(\.path), storage: storage)
            }
        }
    }

    // MARK: Moving between the Mac and the phone

    /// "Move to Mac…": asks where, then moves.
    func chooseFolderAndMoveSelectionToMac() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Move"
        panel.message = items.count == 1 ? "Choose where to move “\(items[0].name)”." : "Choose where to move \(items.count) items."
        if panel.runModal() == .OK, let url = panel.url { moveToMac(items, destination: url) }
    }

    /// Copies to the Mac, then deletes from the phone only what arrived whole.
    func moveToMac(_ items: [DeviceItem], destination: URL, confirm: Bool = true) {
        guard let device, !items.isEmpty else { return }
        if confirm {
        let alert = NSAlert()
        alert.messageText = items.count == 1 ? "Move “\(items[0].name)” to “\(destination.lastPathComponent)”?"
                                             : "Move \(items.count) items to “\(destination.lastPathComponent)”?"
        alert.informativeText = "They’re copied to your Mac first. Only items that arrive complete are then deleted from the phone."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let record = UUID()
        transfers.download(items, from: device, to: destination, move: true, resumeID: record) { [weak self] done in
            Task { @MainActor in
                await self?.deleteFromPhoneIfArrived(items, at: destination)
                if done { self?.transfers.journal.remove(record) }
            }
        }
    }

    private func deleteFromPhoneIfArrived(_ items: [DeviceItem], at destination: URL) async {
        guard let device else { return }
        var inside: [String: [DeviceItem]] = [:]
        for folder in items where folder.isFolder {
            inside[folder.path] = try? await device.allItems(under: folder.path, storage: folder.storageID)
        }
        let safe = MoveCheck.arrivedOnMac(items, at: destination, inside: inside)
        guard !safe.isEmpty else { return }
        do {
            for (storage, group) in Dictionary(grouping: safe, by: \.storageID) {
                try await device.delete(group.map(\.path), storage: storage)
                for item in group { favourites.deleted(storage, item.path) }
                invalidate(paths: group.map(\.path), storage: storage)
            }
            saveFavourites()
            if safe.count < items.count {
                alert = AlertInfo(title: "Some items were kept on the phone.",
                                  message: "\(items.count - safe.count) didn’t arrive complete, so they weren’t deleted. Use Try Again in Copies.")
            }
        } catch { show(error) }
    }

    /// Copies Mac files to the phone, then moves the originals to the Trash once they're there whole.
    func moveToPhone(_ urls: [URL], into folder: String? = nil) {
        guard let device, let location else { return }
        let target = Location(storage: location.storage, path: folder ?? location.path)
        let record = UUID()
        transfers.upload(urls, with: device, to: target, move: true, resumeID: record) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                defer { self.transfers.journal.remove(record) }
                self.listings[target] = nil
                guard let there = try? await device.contents(of: target.path, storage: target.storage) else { return }
                var inside: [String: [DeviceItem]] = [:]
                for item in there where item.isFolder && urls.contains(where: { $0.lastPathComponent == item.name }) {
                    inside[item.path] = try? await device.allItems(under: item.path, storage: target.storage)
                }
                let safe = MoveCheck.arrivedOnPhone(urls, phoneFolder: there, destination: target.path, inside: inside)
                for url in safe { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                if self.location == target { await self.load(target, quietly: true) }
            }
        }
    }
}

/// The "Faster copies over USB debugging" setting.
enum FastCopies {
    static let key = "fasterCopiesOverADB"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
}

extension BrowserModel {
    /// Looks for the phone over adb when the setting is on; copies fall back to MTP when it isn't found.
    func setUpFastCopies() async {
        guard let kalam = device as? KalamDevice else { return }
        guard FastCopies.isOn else { kalam.fastCopies = nil; fastCopyStatus = nil; return }
        let (bridge, status) = await ADBBridge.connect(mtpSerial: kalam.info.serialNumber)
        kalam.fastCopies = bridge
        fastCopyStatus = status
    }
}
