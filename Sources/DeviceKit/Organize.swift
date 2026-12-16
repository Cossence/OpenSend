import Foundation

// MARK: Moving within the phone

public enum MovePlan {
    public enum Problem: Error, Equatable, Sendable {
        /// A folder can't go inside itself.
        case intoItself(String)
    }

    /// The items that actually need moving into `folder`: drops ones already
    /// there, and items inside another item being moved (they travel with it).
    /// Throws if a folder would move into itself or its own subfolder.
    public static func itemsToMove(_ items: [DeviceItem], into folder: String) throws -> [DeviceItem] {
        for item in items where item.isFolder {
            if folder == item.path || folder.hasPrefix(item.path + "/") { throw Problem.intoItself(item.name) }
        }
        let folders = items.filter(\.isFolder).map(\.path)
        return items.filter { item in
            item.parentPath != folder && !folders.contains { item.path.hasPrefix($0 + "/") }
        }
    }
}

// MARK: Searching the whole phone

public enum PhoneSearch {
    /// Items whose names contain every word of `query`, ignoring case and
    /// accents. Names that start with the query come first, then shorter paths.
    public static func matches(_ items: [DeviceItem], query: String, includeHidden: Bool = false, limit: Int = 2000) -> [DeviceItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        guard !words.isEmpty else { return [] }
        let whole = fold(query.trimmingCharacters(in: .whitespaces))
        var hits: [(item: DeviceItem, rank: Int)] = []
        for item in items {
            if !includeHidden, item.path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            let name = fold(item.name)
            guard words.allSatisfy(name.contains) else { continue }
            let rank = name == whole ? 0 : name.hasPrefix(whole) ? 1 : 2
            hits.append((item, rank))
        }
        hits.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            let da = a.item.path.filter { $0 == "/" }.count, db = b.item.path.filter { $0 == "/" }.count
            if da != db { return da < db }
            return a.item.path.localizedStandardCompare(b.item.path) == .orderedAscending
        }
        return hits.prefix(limit).map(\.item)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

// MARK: Favourite phone folders

public struct Favourite: Codable, Hashable, Sendable {
    public var storageID: UInt32
    public var path: String
    public var name: String { path == "/" ? "Phone" : DevicePath.name(of: path) }
    public init(storageID: UInt32, path: String) {
        self.storageID = storageID
        self.path = path
    }
}

/// Folders pinned to the sidebar, kept per phone.
public struct FavouriteList: Codable, Equatable, Sendable {
    public private(set) var items: [Favourite] = []
    public init(items: [Favourite] = []) { self.items = items }

    public func contains(_ storage: UInt32, _ path: String) -> Bool {
        items.contains(Favourite(storageID: storage, path: path))
    }

    public mutating func add(_ storage: UInt32, _ path: String) {
        guard !contains(storage, path) else { return }
        items.append(Favourite(storageID: storage, path: path))
    }

    public mutating func remove(_ storage: UInt32, _ path: String) {
        items.removeAll { $0 == Favourite(storageID: storage, path: path) }
    }

    /// Keeps favourites pointing at the folder after it's renamed or moved.
    public mutating func pathChanged(_ storage: UInt32, from old: String, to new: String) {
        items = items.map { fav in
            guard fav.storageID == storage else { return fav }
            if fav.path == old { return Favourite(storageID: storage, path: new) }
            if fav.path.hasPrefix(old + "/") { return Favourite(storageID: storage, path: new + fav.path.dropFirst(old.count)) }
            return fav
        }
        var seen = Set<Favourite>()
        items = items.filter { seen.insert($0).inserted }
    }

    /// Drops favourites inside a deleted folder.
    public mutating func deleted(_ storage: UInt32, _ path: String) {
        items.removeAll { $0.storageID == storage && ($0.path == path || $0.path.hasPrefix(path + "/")) }
    }

    public mutating func move(from source: IndexSet, to destination: Int) {
        var copy = items
        let moving = source.map { copy[$0] }
        for index in source.sorted(by: >) { copy.remove(at: index) }
        let insertAt = destination - source.filter { $0 < destination }.count
        copy.insert(contentsOf: moving, at: max(0, min(insertAt, copy.count)))
        items = copy
    }

    // Stored in UserDefaults as JSON, one entry per phone.
    public static func load(from defaults: UserDefaults = .standard, phone: String) -> FavouriteList {
        guard let data = defaults.data(forKey: "favourites-" + phone),
              let list = try? JSONDecoder().decode(FavouriteList.self, from: data) else { return FavouriteList() }
        return list
    }

    public func save(to defaults: UserDefaults = .standard, phone: String) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "favourites-" + phone)
    }
}

// MARK: Moving between the Mac and the phone

public enum MoveCheck {
    /// Phone items that arrived whole on the Mac (same size; for folders,
    /// every file inside at the same size), so their originals can be deleted.
    /// `inside` gives each folder's contents on the phone.
    public static func arrivedOnMac(_ items: [DeviceItem], at destination: URL, inside: [String: [DeviceItem]]) -> [DeviceItem] {
        items.filter { item in
            let local = destination.appendingPathComponent(item.name)
            guard item.isFolder else { return size(local) == item.size }
            guard isFolder(local), let contents = inside[item.path] else { return false }
            return contents.allSatisfy { child in
                let relative = String(child.path.dropFirst(item.path.count + 1))
                let url = local.appendingPathComponent(relative)
                return child.isFolder ? isFolder(url) : size(url) == child.size
            }
        }
    }

    /// Mac files that arrived whole on the phone (same name and size; folders
    /// by every file inside), so the originals can go to the Trash.
    /// `phoneFolder` lists the destination; `inside` lists a phone folder's contents by path.
    public static func arrivedOnPhone(_ urls: [URL], phoneFolder: [DeviceItem], destination: String,
                                      inside: [String: [DeviceItem]]) -> [URL] {
        let byName = Dictionary(phoneFolder.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        return urls.filter { url in
            guard let there = byName[url.lastPathComponent] else { return false }
            if !isFolder(url) { return !there.isFolder && size(url) == there.size }
            guard there.isFolder, let contents = inside[there.path] else { return false }
            let sizes = Dictionary(contents.map { (String($0.path.dropFirst(there.path.count + 1)), $0) }, uniquingKeysWith: { a, _ in a })
            // Resolve links on both sides: /var/… is listed as /private/var/….
            let base = url.resolvingSymlinksInPath().path
            let local = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
            while let file = local?.nextObject() as? URL {
                let name = file.lastPathComponent
                if name == ".DS_Store" || name == ".localized" || name.hasPrefix("._") { continue }
                let relative = String(file.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
                guard let remote = sizes[relative] else { return false }
                if !isFolder(file), size(file) != remote.size { return false }
            }
            return true
        }
    }

    static func size(_ url: URL) -> Int64? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { return nil }
        return Int64(v.fileSize ?? 0)
    }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }
}
