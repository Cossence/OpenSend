import Foundation

/// The numbers and words shown for a copy in progress, kept apart from the UI so they can be tested.
public enum TransferMath {
    /// Seconds left, from the average speed so far. Nil until there's enough to go on.
    public static func remainingSeconds(done: Int64, total: Int64, elapsed: TimeInterval) -> TimeInterval? {
        guard total > 0, done > 0, elapsed >= 2, done <= total else { return nil }
        let remaining = elapsed / Double(done) * Double(total - done)
        return remaining.isFinite ? remaining : nil
    }

    /// "About 40 seconds", "About 3 minutes", "About 2 hours, 5 minutes".
    public static func describeRemaining(_ seconds: TimeInterval) -> String {
        let s = max(1, seconds.rounded())
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = s >= 3600 ? [.hour, .minute] : s >= 60 ? [.minute] : [.second]
        f.maximumUnitCount = s >= 3600 ? 2 : 1
        // Round minutes up so "About 1 minute" isn't shown for 1 min 50 s.
        let value = s >= 60 && s < 3600 ? (s / 60).rounded(.up) * 60 : s
        return "About " + (f.string(from: value) ?? "")
    }

    public static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "1.2 GB of 3.4 GB · 12 of 50 files — About 40 seconds", like Finder's copy window.
    public static func describe(_ p: TransferProgress, elapsed: TimeInterval) -> String {
        guard p.bytesTotal > 0 else { return p.filesTotal > 1 ? "Preparing \(p.filesTotal) files…" : "Preparing…" }
        var text = "\(size(p.bytesDone)) of \(size(p.bytesTotal))"
        if p.filesTotal > 1 {
            text += " · \(min(p.filesDone + 1, p.filesTotal)) of \(p.filesTotal) files"
        }
        if let left = remainingSeconds(done: p.bytesDone, total: p.bytesTotal, elapsed: elapsed) {
            text += " — " + describeRemaining(left)
        }
        return text
    }

    /// Names on the phone that already hold an identical copy (same size), so
    /// "Try Again" can skip them without asking.
    public static func alreadyThere(local: [(name: String, size: Int64)], remote: [DeviceItem]) -> Set<String> {
        let sizes = Dictionary(remote.filter { !$0.isFolder }.map { ($0.name, $0.size) }, uniquingKeysWith: { a, _ in a })
        return Set(local.filter { sizes[$0.name] == $0.size }.map(\.name))
    }

    /// How many bytes short the destination is, or nil if it fits. Keeps 100 MB spare.
    public static func shortfall(needed: Int64, free: Int64?, reserve: Int64 = 100_000_000) -> Int64? {
        guard let free, needed > 0 else { return nil }
        let short = needed + reserve - free
        return short > 0 ? short : nil
    }

    /// A clear sentence for errors people hit while copying.
    public static func friendlyMessage(for error: Error, toMac: Bool) -> String {
        if let device = error as? DeviceError {
            switch device {
            case .storageFull: return "The phone is full. Free up space on it, then try again."
            case .disconnected, .noDevice: return "The phone was disconnected. Reconnect it and choose Try Again; files that finished are kept."
            case .deviceLocked, .allowAccessNeeded: return "The phone stopped allowing access. Unlock it, tap Allow, then choose Try Again."
            default: return device.message
            }
        }
        let ns = error as NSError
        let diskFull = (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC))
            || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || ns.localizedDescription.localizedCaseInsensitiveContains("no space left")
        if diskFull {
            return toMac ? "Your Mac is out of space. Free up space, then choose Try Again." : "The phone is full. Free up space on it, then try again."
        }
        return ns.localizedDescription
    }
}
