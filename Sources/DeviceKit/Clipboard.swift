import Foundation

/// What OpenSend puts on the clipboard when phone items are copied with ⌘C,
/// so pasting in OpenSend knows exactly which phone and items they are.
/// (Finder gets ordinary files as well, fetched from the phone when it pastes.)
public struct PhoneClipboard: Codable, Equatable, Sendable {
    public static let type = "com.cossence.opensend.phone-items"

    public var phone: String
    public var storage: UInt32
    public var paths: [String]

    public init(phone: String, storage: UInt32, paths: [String]) {
        self.phone = phone
        self.storage = storage
        self.paths = paths
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
    public static func decode(_ data: Data?) -> PhoneClipboard? {
        data.flatMap { try? JSONDecoder().decode(PhoneClipboard.self, from: $0) }
    }
}

/// What a paste does, worked out from what's on the clipboard and where it's pasted.
public enum PasteAction: Equatable, Sendable {
    /// Phone items pasted into another folder on the same phone.
    case copyOnPhone(paths: [String], storage: UInt32, into: String)
    case moveOnPhone(paths: [String], storage: UInt32, into: String)
    /// Phone items pasted into a Mac folder.
    case copyToMac(paths: [String], storage: UInt32, into: URL)
    case moveToMac(paths: [String], storage: UInt32, into: URL)
    /// Mac files pasted into a phone folder.
    case copyToPhone(files: [URL], into: String)
    case moveToPhone(files: [URL], into: String)
    /// Mac files pasted into another Mac folder.
    case copyOnMac(files: [URL], into: URL)
    case moveOnMac(files: [URL], into: URL)
    /// Why nothing can be pasted, in words for people.
    case cannot(String)

    public enum Target: Equatable, Sendable {
        case phone(phone: String, storage: UInt32, folder: String)
        case mac(URL)
    }

    /// - Parameter move: ⌥⌘V ("Move Item Here"), like Finder.
    public static func decide(phoneItems: PhoneClipboard?, files: [URL], target: Target, move: Bool) -> PasteAction {
        if let items = phoneItems, !items.paths.isEmpty {
            switch target {
            case .phone(let phone, let storage, let folder):
                guard phone == items.phone else {
                    return .cannot("These items were copied from a different phone. Connect that phone to paste them.")
                }
                guard storage == items.storage else {
                    return move ? .cannot("Items can’t be moved between the phone’s storage and its memory card. Use Paste to copy them instead.")
                                : .copyOnPhone(paths: items.paths, storage: items.storage, into: folder)
                }
                if items.paths.contains(where: { folder == $0 || folder.hasPrefix($0 == "/" ? "/" : $0 + "/") }) {
                    return .cannot("A folder can’t be pasted into itself.")
                }
                if move, items.paths.allSatisfy({ DevicePath.parent(of: $0) == folder }) {
                    return .cannot("The items are already in this folder.")
                }
                return move ? .moveOnPhone(paths: items.paths, storage: storage, into: folder)
                            : .copyOnPhone(paths: items.paths, storage: storage, into: folder)
            case .mac(let url):
                return move ? .moveToMac(paths: items.paths, storage: items.storage, into: url)
                            : .copyToMac(paths: items.paths, storage: items.storage, into: url)
            }
        }
        let files = files.filter(\.isFileURL)
        guard !files.isEmpty else { return .cannot("There’s nothing to paste. Copy some files first.") }
        switch target {
        case .phone(_, _, let folder):
            return move ? .moveToPhone(files: files, into: folder) : .copyToPhone(files: files, into: folder)
        case .mac(let url):
            let target = url.standardizedFileURL.path
            if files.contains(where: { target == $0.standardizedFileURL.path || target.hasPrefix($0.standardizedFileURL.path + "/") }) {
                return .cannot("A folder can’t be pasted into itself.")
            }
            if move, files.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL.path == target }) {
                return .cannot("The items are already in this folder.")
            }
            return move ? .moveOnMac(files: files, into: url) : .copyOnMac(files: files, into: url)
        }
    }
}

/// Finder-style copying between Mac folders: "name 2" when a name is taken.
public enum MacCopy {
    /// Copies (or moves) each file into `folder`; returns where they ended up.
    @discardableResult
    public static func paste(_ files: [URL], into folder: URL, move: Bool) throws -> [URL] {
        let fm = FileManager.default
        var taken = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        var results: [URL] = []
        for file in files {
            let sameFolder = file.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
            if move && sameFolder { continue }
            var name = file.lastPathComponent
            if taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                // Finder: "a copy.txt" for a copy into the same folder, "a 2.txt" otherwise.
                let ext = (name as NSString).pathExtension
                let stem = (name as NSString).deletingPathExtension
                var n = sameFolder ? 1 : 2
                repeat {
                    let suffix = sameFolder ? (n == 1 ? " copy" : " copy \(n)") : " \(n)"
                    name = ext.isEmpty ? stem + suffix : "\(stem)\(suffix).\(ext)"
                    n += 1
                } while taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
            }
            let target = folder.appendingPathComponent(name)
            if move { try fm.moveItem(at: file, to: target) } else { try fm.copyItem(at: file, to: target) }
            taken.insert(name)
            results.append(target)
        }
        return results
    }
}
