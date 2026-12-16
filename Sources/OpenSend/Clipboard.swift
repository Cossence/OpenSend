import AppKit
import DeviceKit

/// ⌘C / ⌘V / ⌥⌘V for phone and Mac items, like Finder. Copied phone items can
/// also be pasted in Finder: each file is fetched from the phone when Finder asks.
extension BrowserModel {
    enum Pane { case phone, mac }

    private static let phoneType = NSPasteboard.PasteboardType(PhoneClipboard.type)

    /// ⌘A in the pane last used.
    func selectAllItems() {
        if activePane == .mac && showMacPane {
            macPane.selection = Set(macPane.items.map(\.url))
        } else {
            selection = Set(visibleItems.map(\.id))
        }
    }

    /// What ⌘C would copy right now.
    var canCopy: Bool {
        activePane == .mac && showMacPane ? !macPane.selection.isEmpty : !selection.isEmpty
    }

    var canPaste: Bool {
        let pb = NSPasteboard.general
        return pb.data(forType: Self.phoneType) != nil || pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    func copyToClipboard() {
        let pb = NSPasteboard.general
        if activePane == .mac && showMacPane {
            let urls = Array(macPane.selection)
            guard !urls.isEmpty else { return }
            pb.clearContents()
            pb.writeObjects(urls as [NSURL])
            return
        }
        let items = selectedItems
        guard let device, let storage = items.first?.storageID else { return }
        let sameStorage = items.filter { $0.storageID == storage }
        let clip = PhoneClipboard(phone: TransferCenter.phoneKey(device), storage: storage, paths: sameStorage.map(\.path))
        pb.clearContents()
        PhoneFileProvider.active = []
        let pbItems = sameStorage.enumerated().map { index, item -> NSPasteboardItem in
            let pbItem = NSPasteboardItem()
            if index == 0 { pbItem.setData(clip.encoded(), forType: Self.phoneType) }
            pbItem.setString(item.name, forType: .string)
            let provider = PhoneFileProvider(item: item, device: device)
            PhoneFileProvider.active.append(provider)
            pbItem.setDataProvider(provider, forTypes: [.fileURL])
            return pbItem
        }
        pb.writeObjects(pbItems)
    }

    /// ⌘V (copy) or ⌥⌘V (move) into the folder of the pane last used.
    func pasteFromClipboard(move isMoving: Bool) {
        let pb = NSPasteboard.general
        let clip = PhoneClipboard.decode(pb.data(forType: Self.phoneType))
        let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { !$0.path.hasPrefix(LocalCache.root.path) } // our own fetched copies
        let target: PasteAction.Target
        if activePane == .mac && showMacPane {
            target = .mac(macPane.folder)
        } else {
            guard let device, let location else { return }
            target = .phone(phone: TransferCenter.phoneKey(device), storage: location.storage, folder: location.path)
        }
        switch PasteAction.decide(phoneItems: clip, files: files, target: target, move: isMoving) {
        case .copyOnPhone(let paths, let storage, let folder):
            Task { copyWithinPhone(await phoneItems(paths, storage: storage), into: folder) }
        case .moveOnPhone(let paths, let storage, let folder):
            Task { move(await phoneItems(paths, storage: storage), into: folder) }
        case .copyToMac(let paths, let storage, let url):
            Task { copyToMac(await phoneItems(paths, storage: storage), destination: url) }
        case .moveToMac(let paths, let storage, let url):
            Task { moveToMac(await phoneItems(paths, storage: storage), destination: url) }
        case .copyToPhone(let urls, let folder):
            upload(urls, into: folder)
        case .moveToPhone(let urls, let folder):
            moveToPhone(urls, into: folder)
        case .copyOnMac(let urls, let url), .moveOnMac(let urls, let url):
            Task.detached {
                do { try MacCopy.paste(urls, into: url, move: isMoving) } catch {
                    await MainActor.run { self.show(error) }
                }
            }
        case .cannot(let why):
            alert = AlertInfo(title: "Can’t paste here.", message: why)
        }
    }

    /// The phone items at these paths, from what's been listed, else asked from the phone.
    func phoneItems(_ paths: [String], storage: UInt32) async -> [DeviceItem] {
        guard let device else { return [] }
        var found: [DeviceItem] = []
        for (parent, group) in Dictionary(grouping: paths, by: { DevicePath.parent(of: $0) }) {
            let location = Location(storage: storage, path: parent)
            var listing = listings[location] ?? []
            if listing.isEmpty { listing = (try? await device.contents(of: parent, storage: storage)) ?? [] }
            found += listing.filter { group.contains($0.path) }
        }
        return found
    }

    /// Copies phone items into another phone folder: through a temporary Mac
    /// folder (MTP has no reliable copy on the phone itself), asking about clashes.
    func copyWithinPhone(_ items: [DeviceItem], into folder: String) {
        guard let device, let location, !items.isEmpty else { return }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("OpenSend-paste-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let target = Location(storage: location.storage, path: folder)
        transfers.download(items, from: device, to: temp) { [weak self] done in
            guard let self else { return }
            guard done else { try? FileManager.default.removeItem(at: temp); return }
            let urls = items.map { temp.appendingPathComponent($0.name) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            // Same folder: Finder's "name copy" naming.
            if items.allSatisfy({ $0.parentPath == folder && $0.storageID == target.storage }) {
                let names = Set(self.listings[target]?.map(\.name) ?? items.map(\.name))
                for url in urls {
                    let ext = url.pathExtension, stem = url.deletingPathExtension().lastPathComponent
                    var n = 1, name: String
                    repeat {
                        let suffix = n == 1 ? " copy" : " copy \(n)"
                        name = ext.isEmpty ? stem + suffix : "\(stem)\(suffix).\(ext)"
                        n += 1
                    } while names.contains(name)
                    try? FileManager.default.moveItem(at: url, to: temp.appendingPathComponent(name))
                }
            }
            let ready = ((try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent != ".DS_Store" }
            self.transfers.upload(ready, with: device, to: target) { [weak self] in
                try? FileManager.default.removeItem(at: temp)
                self?.listings[target] = nil
                if self?.location == target { Task { await self?.load(target, quietly: true) } }
            }
        }
    }
}

/// Fetches one phone item into the cache when Finder pastes it.
final class PhoneFileProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    /// Kept alive while their items are on the clipboard.
    @MainActor static var active: [PhoneFileProvider] = []

    let item: DeviceItem
    let device: any DeviceService

    init(item: DeviceItem, device: any DeviceService) {
        self.item = item
        self.device = device
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item pbItem: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .fileURL else { return }
        let folder = LocalCache.root.appendingPathComponent("Clipboard/\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let done = DispatchSemaphore(value: 0)
        let item = item, device = device
        // Finder waits for the data; the phone copy runs off the main thread.
        Task.detached {
            try? await device.download([item.path], storage: item.storageID, to: folder) { _ in }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 3600)
        let url = folder.appendingPathComponent(item.name)
        if FileManager.default.fileExists(atPath: url.path) {
            pbItem.setString(url.absoluteString, forType: .fileURL)
        }
    }
}
