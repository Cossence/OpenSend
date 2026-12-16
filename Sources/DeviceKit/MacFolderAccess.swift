import Foundation

/// Remembers what macOS answered when OpenSend first opened each protected Mac
/// folder, so Settings can show it and the Mac pane can explain a refusal.
/// (macOS itself keeps the real permission; apps can't grant it themselves.)
public enum MacFolderAccess {
    public enum Folder: String, CaseIterable, Sendable {
        case desktop = "Desktop", documents = "Documents", downloads = "Downloads"

        public var url: URL {
            let fm = FileManager.default
            switch self {
            case .desktop: return fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]
            case .documents: return fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            case .downloads: return fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            }
        }
    }

    public enum Status: String, Sendable {
        case notAskedYet, allowed, notAllowed
    }

    /// The protected folder `url` is in (or is), if any.
    public static func folder(containing url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Folder? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        for folder in Folder.allCases {
            let root = home.appendingPathComponent(folder.rawValue).standardizedFileURL.resolvingSymlinksInPath().path
            if path == root || path.hasPrefix(root + "/") { return folder }
        }
        return nil
    }

    /// True for the error macOS gives when the person said Don't Allow.
    public static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EPERM) || ns.code == Int(EACCES) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionError(underlying) }
        return false
    }

    public static func status(_ folder: Folder, in defaults: UserDefaults = .standard) -> Status {
        defaults.string(forKey: key(folder)).flatMap(Status.init(rawValue:)) ?? .notAskedYet
    }

    /// Notes the result of opening `url` (nil error means it opened).
    public static func record(_ url: URL, error: Error?, in defaults: UserDefaults = .standard,
                              home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        guard let folder = folder(containing: url, home: home) else { return }
        if let error {
            if isPermissionError(error) { defaults.set(Status.notAllowed.rawValue, forKey: key(folder)) }
        } else {
            defaults.set(Status.allowed.rawValue, forKey: key(folder))
        }
    }

    /// Whether OpenSend has Full Disk Access (checked without asking anything).
    public static var hasFullDiskAccess: Bool {
        let probe = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
        return (try? FileHandle(forReadingFrom: probe))?.closeFile() != nil
    }

    static func key(_ folder: Folder) -> String { "folderAccess." + folder.rawValue }
}
