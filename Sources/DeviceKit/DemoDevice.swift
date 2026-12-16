import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Sample phone for development and tests; not part of release builds.
#if DEBUG

/// A pretend phone backed by a folder on the Mac, so the app can be designed
/// and tested without a real device. Transfers are slowed down a little so
/// progress is visible.
public final class DemoDevice: DeviceService, @unchecked Sendable {
    public let info = DeviceInfo(manufacturer: "Google", model: "Demo Phone")
    private let root: URL
    private let fm = FileManager.default
    private let storageFolders: [UInt32: String] = [65537: "Internal shared storage", 131073: "SD card"]

    /// Slows listings and copies down like a real USB phone. Tests turn it off.
    public var simulatesUSB = true

    /// - Parameter root: where the pretend phone's files live; tests pass their own folder.
    public init(root: URL? = nil) throws {
        self.root = root ?? fm.temporaryDirectory.appendingPathComponent("OpenSend Demo Phone", isDirectory: true)
        if !fm.fileExists(atPath: self.root.path) {
            try seed()
        }
    }

    private func url(_ path: String, storage: UInt32) throws -> URL {
        guard let folder = storageFolders[storage] else { throw DeviceError.notFound }
        let base = root.appendingPathComponent(folder, isDirectory: true)
        let clean = path.split(separator: "/").filter { $0 != ".." }.joined(separator: "/")
        return clean.isEmpty ? base : base.appendingPathComponent(clean)
    }

    public func storages() async throws -> [DeviceStorage] {
        [
            DeviceStorage(id: 65537, name: "Internal shared storage", capacity: 128_000_000_000, freeSpace: 46_200_000_000, isRemovable: false),
            DeviceStorage(id: 131073, name: "SD card", capacity: 64_000_000_000, freeSpace: 51_700_000_000, isRemovable: true),
        ]
    }

    public func contents(of path: String, storage: UInt32) async throws -> [DeviceItem] {
        let folder = try url(path, storage: storage)
        guard fm.fileExists(atPath: folder.path) else { throw DeviceError.notFound }
        if simulatesUSB { try await Task.sleep(for: .milliseconds(120)) } // MTP listings aren't instant.
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys).map { u in
            let v = try u.resourceValues(forKeys: Set(keys))
            return DeviceItem(
                path: DevicePath.join(path, u.lastPathComponent),
                name: u.lastPathComponent,
                isFolder: v.isDirectory ?? false,
                size: Int64(v.fileSize ?? 0),
                modified: v.contentModificationDate,
                storageID: storage
            )
        }
    }

    private func allFiles(in url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        guard isDir.boolValue else { return [url] }
        let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])
        return (e?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    private func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Copies `sources` into `destination`, reporting progress as if over USB.
    private func copy(_ sources: [URL], into destination: URL,
                      progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        let files = sources.flatMap(allFiles)
        let total = files.reduce(0) { $0 + size($1) }
        var done: Int64 = 0
        var count = 0
        for source in sources {
            let target = destination.appendingPathComponent(source.lastPathComponent)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            for file in allFiles(in: source) {
                try Task.checkCancellation()
                // Simulate about 30 MB/s, with a floor so small files still show progress.
                let seconds = max(0.12, Double(size(file)) / 30_000_000)
                if simulatesUSB { try await Task.sleep(for: .seconds(seconds)) }
                done += size(file)
                count += 1
                progress(TransferProgress(currentFileName: file.lastPathComponent, bytesDone: done,
                                          bytesTotal: total, filesDone: count, filesTotal: files.count, speed: 30))
            }
            try fm.copyItem(at: source, to: target)
        }
    }

    public func download(_ paths: [String], storage: UInt32, to folder: URL,
                         progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        try await copy(try paths.map { try url($0, storage: storage) }, into: folder, progress: progress)
    }

    public func upload(_ files: [URL], to path: String, storage: UInt32, renames: [String: String],
                       progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        let target = try url(path, storage: storage)
        try await copy(files, into: target, progress: progress)
        guard !renames.isEmpty else { return }
        // Apply new names: deepest first, so parents are renamed after their contents.
        for source in files {
            let copied = target.appendingPathComponent(source.lastPathComponent)
            var nested: [(URL, String)] = []
            if let e = fm.enumerator(at: source, includingPropertiesForKeys: nil) {
                while let child = e.nextObject() as? URL {
                    let key = child.resolvingSymlinksInPath().path
                    if let name = renames[child.path] ?? renames[key] {
                        let relative = String(key.dropFirst(source.resolvingSymlinksInPath().path.count + 1))
                        nested.append((copied.appendingPathComponent(relative), name))
                    }
                }
            }
            for (url, name) in nested.sorted(by: { $0.0.path.count > $1.0.path.count }) {
                try fm.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
            }
            if let name = renames[source.path], name != source.lastPathComponent {
                try fm.moveItem(at: copied, to: target.appendingPathComponent(name))
            }
        }
    }

    public func makeFolder(at path: String, storage: UInt32) async throws {
        try fm.createDirectory(at: try url(path, storage: storage), withIntermediateDirectories: true)
    }

    public func rename(_ path: String, to newName: String, storage: UInt32) async throws {
        let source = try url(path, storage: storage)
        let target = source.deletingLastPathComponent().appendingPathComponent(newName)
        guard !fm.fileExists(atPath: target.path) else { throw DeviceError.other("The name “\(newName)” is already taken.") }
        try fm.moveItem(at: source, to: target)
    }

    public func delete(_ paths: [String], storage: UInt32) async throws {
        for p in paths { try fm.removeItem(at: try url(p, storage: storage)) }
    }

    public func move(_ paths: [String], storage: UInt32, into folder: String) async throws {
        let target = try url(folder, storage: storage)
        for path in paths {
            let source = try url(path, storage: storage)
            let destination = target.appendingPathComponent(source.lastPathComponent)
            guard !fm.fileExists(atPath: destination.path) else {
                throw DeviceError.other("An item named “\(source.lastPathComponent)” already exists in that folder.")
            }
            try fm.moveItem(at: source, to: destination)
        }
    }

    public func exists(_ paths: [String], storage: UInt32) async throws -> Set<String> {
        Set(try paths.filter { fm.fileExists(atPath: try url($0, storage: storage).path) })
    }

    public func disconnect() async {}

    // MARK: Sample content

    private func seed() throws {
        let phone = root.appendingPathComponent("Internal shared storage")
        let sd = root.appendingPathComponent("SD card")
        for folder in ["Alarms", "Android", "Audiobooks", "DCIM/Camera", "Documents", "Download", "Movies",
                       "Music", "Notifications", "Pictures/Screenshots", "Podcasts", "Recordings", "Ringtones"] {
            try fm.createDirectory(at: phone.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: sd.appendingPathComponent("DCIM/Camera"), withIntermediateDirectories: true)

        let cal = Calendar(identifier: .gregorian)
        let start = cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9))!
        for i in 0..<36 {
            let date = start.addingTimeInterval(Double(i) * 37_000)
            let stamp = Self.stamp(date)
            let name = "IMG_\(stamp).jpg"
            let file = phone.appendingPathComponent("DCIM/Camera/\(name)")
            try Self.landscapeJPEG(seed: i, width: 1600, height: 1200).write(to: file)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        for i in 0..<8 {
            let date = start.addingTimeInterval(Double(i) * 90_000 + 5000)
            let file = phone.appendingPathComponent("Pictures/Screenshots/Screenshot_\(Self.stamp(date)).png")
            try Self.screenshotPNG(seed: i).write(to: file)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        for i in 0..<6 {
            let date = start.addingTimeInterval(Double(i) * 120_000)
            let file = sd.appendingPathComponent("DCIM/Camera/IMG_\(Self.stamp(date)).jpg")
            try Self.landscapeJPEG(seed: 50 + i, width: 1600, height: 1200).write(to: file)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        try Self.pdf(title: "Boarding pass", lines: ["Flight 214", "Gate B12", "Seat 18A"])
            .write(to: phone.appendingPathComponent("Download/Boarding pass.pdf"))
        try Self.pdf(title: "Lease agreement", lines: ["Page 1 of 1", "Sample document for the demo phone."])
            .write(to: phone.appendingPathComponent("Documents/Lease agreement.pdf"))
        try "Milk\nEggs\nCoffee beans\nBasil\n".write(to: phone.appendingPathComponent("Documents/Shopping list.txt"), atomically: true, encoding: .utf8)
        try "Notes from the demo phone.\n".write(to: phone.appendingPathComponent("Download/notes.txt"), atomically: true, encoding: .utf8)
        try Data().write(to: phone.appendingPathComponent(".nomedia"))
    }

    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: date)
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double = 0.85) -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// A simple drawn landscape: sky, sun and two ranges of hills.
    static func landscapeJPEG(seed: Int, width: Int, height: Int) -> Data {
        var rng = SeededRandom(seed: UInt64(seed + 1))
        let ctx = context(width, height)
        let w = CGFloat(width), h = CGFloat(height)
        let hue = rng.next() * 0.6
        func color(_ hShift: Double, _ s: Double, _ b: Double) -> CGColor {
            let c = hsb(hue + hShift, s, b)
            return CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        }
        let sky = CGGradient(colorsSpace: nil, colors: [color(0.5, 0.35, 0.95), color(0.55, 0.5, 0.75)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h), options: [])
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.95, blue: 0.8, alpha: 0.9))
        let sun = CGFloat(rng.next()) * w * 0.6 + w * 0.2
        ctx.fillEllipse(in: CGRect(x: sun, y: h * 0.62, width: w * 0.09, height: w * 0.09))
        for (layer, (base, shade)) in [(0.52, 0.55), (0.32, 0.38)].enumerated() {
            ctx.setFillColor(color(0.2 + Double(layer) * 0.05, 0.45, shade))
            ctx.move(to: CGPoint(x: 0, y: 0))
            var x: CGFloat = 0
            ctx.addLine(to: CGPoint(x: 0, y: h * CGFloat(base)))
            while x < w {
                x += w * CGFloat(0.08 + rng.next() * 0.12)
                ctx.addLine(to: CGPoint(x: min(x, w), y: h * CGFloat(base + (rng.next() - 0.5) * 0.18)))
            }
            ctx.addLine(to: CGPoint(x: w, y: 0))
            ctx.fillPath()
        }
        return encode(ctx.makeImage()!, as: .jpeg)
    }

    static func screenshotPNG(seed: Int) -> Data {
        var rng = SeededRandom(seed: UInt64(seed + 100))
        let ctx = context(540, 1170)
        ctx.setFillColor(CGColor(gray: 0.97, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 540, height: 1170))
        let c = hsb(rng.next(), 0.5, 0.8)
        ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 1030, width: 540, height: 140))
        ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
        for row in 0..<9 {
            let y = 960 - CGFloat(row) * 100
            ctx.fill(CGRect(x: 32, y: y, width: 72, height: 72))
            ctx.fill(CGRect(x: 124, y: y + 40, width: CGFloat(200 + rng.next() * 180), height: 18))
            ctx.fill(CGRect(x: 124, y: y + 8, width: CGFloat(120 + rng.next() * 120), height: 14))
        }
        return encode(ctx.makeImage()!, as: .png)
    }

    static func pdf(title: String, lines: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 72, y: 680, width: 300, height: 28))
        ctx.setFillColor(CGColor(gray: 0.8, alpha: 1))
        for i in 0..<(lines.count + 8) {
            ctx.fill(CGRect(x: 72, y: 620 - CGFloat(i) * 28, width: CGFloat(380 - (i % 3) * 60), height: 10))
        }
        ctx.endPDFPage()
        ctx.closePDF()
        _ = title
        return data as Data
    }

    private static func hsb(_ h: Double, _ s: Double, _ b: Double) -> (CGFloat, CGFloat, CGFloat) {
        let h = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let i = Int(h), f = h - Double(i)
        let p = b * (1 - s), q = b * (1 - s * f), t = b * (1 - s * (1 - f))
        let rgb: (Double, Double, Double) = [(b, t, p), (q, b, p), (p, b, t), (p, q, b), (t, p, b), (b, p, q)][i % 6]
        return (CGFloat(rgb.0), CGFloat(rgb.1), CGFloat(rgb.2))
    }
}

/// Deterministic random numbers, so the demo phone looks the same every time.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}
#endif
