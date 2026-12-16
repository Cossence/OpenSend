import AppKit
import DeviceKit
import QuickLookThumbnailing

/// Photo and video thumbnails for the icon view.
///
/// Uses the small preview the phone already keeps for each photo and video
/// (about 40 KB, ~30 ms) instead of fetching the whole file. Each icon asks for
/// its own thumbnail, so a new thumbnail redraws only that icon, and a request
/// is dropped as soon as the icon scrolls away or the folder changes.
@MainActor
final class ThumbnailLoader {
    weak var model: BrowserModel?
    private let memory = NSCache<NSString, NSImage>()
    /// Requests run one at a time, newest first, so what's on screen now wins.
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var busy = false

    init() { memory.countLimit = 2_000 }

    /// Already in memory: drawn on the first frame with no flicker.
    func cached(_ item: DeviceItem) -> NSImage? { memory.object(forKey: key(item)) }

    func thumbnail(for item: DeviceItem) async -> NSImage? {
        guard !item.isFolder, item.isImage || item.isMovie else { return nil }
        if let image = cached(item) { return image }
        if let image = await loadFromDisk(item) { return remember(image, for: item) }
        await turn()
        defer { next() }
        guard !Task.isCancelled, let model, let device = model.device else { return nil }
        let url = thumbURL(item, device.info)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let kalam = device as? KalamDevice, await kalam.thumbnail(of: item, to: url) {
            LocalCache.markFresh(url, for: item)
            if let image = NSImage(contentsOf: url) { return remember(image, for: item) }
        }
        // No phone thumbnail: make one from the file, if it's small enough to fetch quickly.
        guard item.size <= 25_000_000, model.transfers.activeJobs.isEmpty, !Task.isCancelled,
              let copy = try? await model.localCopy(of: item) else { return nil }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: copy, size: CGSize(width: 256, height: 256),
                                                   scale: scale, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        return remember(rep.nsImage, for: item)
    }

    private func key(_ item: DeviceItem) -> NSString { "\(item.id)|\(item.size)|\(item.modified?.timeIntervalSince1970 ?? 0)" as NSString }

    private func remember(_ image: NSImage, for item: DeviceItem) -> NSImage {
        memory.setObject(image, forKey: key(item))
        return image
    }

    private func thumbURL(_ item: DeviceItem, _ info: DeviceInfo) -> URL {
        LocalCache.folder(for: item, device: info).appendingPathComponent(".thumbs").appendingPathComponent(item.name + ".jpg")
    }

    /// Thumbnails saved on an earlier visit, read off the main thread.
    private func loadFromDisk(_ item: DeviceItem) async -> NSImage? {
        guard let info = model?.device?.info else { return nil }
        let url = thumbURL(item, info)
        guard LocalCache.isFresh(url, for: item) else { return nil }
        return await Task.detached(priority: .userInitiated) { NSImage(contentsOf: url) }.value
    }

    private func turn() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func next() {
        if waiting.isEmpty { busy = false } else { waiting.removeLast().resume() }
    }
}
