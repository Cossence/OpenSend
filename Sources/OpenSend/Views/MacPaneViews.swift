import AppKit
import DeviceKit
import QuickLookThumbnailing
import SwiftUI

/// A Mac file's icon, replaced by a Quick Look thumbnail once one is ready,
/// the way Finder shows photos and documents.
/// System icons for Mac files, looked up once per path (asking the system on every redraw is slow).
@MainActor enum LocalIcons {
    private static let cache = NSCache<NSString, NSImage>()
    static func icon(_ url: URL) -> NSImage {
        if let image = cache.object(forKey: url.path as NSString) { return image }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: url.path as NSString)
        return image
    }
    static func isFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return v?.isDirectory == true && v?.isPackage != true
    }
}

struct LocalIcon: View {
    let url: URL
    let size: CGFloat
    @State private var thumbnail: NSImage?

    var body: some View {
        Image(nsImage: thumbnail ?? LocalIcons.icon(url))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .task(id: "\(url.path)|\(Int(size))") {
                thumbnail = nil
                // Never for folders: a folder thumbnail makes macOS look inside,
                // which for Desktop, Documents and Downloads asks for permission
                // before the person has even opened them. Finder shows plain icons too.
                guard size >= 32, !LocalIcons.isFolder(url) else { return }
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                                           scale: scale, representationTypes: .thumbnail)
                if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    thumbnail = rep.nsImage
                }
            }
    }
}

/// Icon view of a Mac folder, sized by the same slider as the phone side.
struct MacIconGrid: View {
    let model: BrowserModel
    @Bindable var pane: MacPaneModel
    @State private var anchor: URL?

    private var size: CGFloat { model.iconSize }
    private var cellWidth: CGFloat { max(size + 28, 96) }

    var body: some View {
        let items = pane.visibleItems
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth, maximum: cellWidth), spacing: 8)], spacing: 14) {
                ForEach(items) { item in
                    cell(item, items)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 400, alignment: .top)
            .selectionArea(selected: { pane.selection }, select: { pane.selection = $0 })
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) { model.activePane = .mac; model.quickLook.toggle(); return .handled }
        .onKeyPress(.return) { model.activePane = .mac; model.renameActiveSelection(); return .handled }
    }

    private func cell(_ item: LocalItem, _ items: [LocalItem]) -> some View {
        let selected = pane.selection.contains(item.url)
        return VStack(spacing: 4) {
            LocalIcon(url: item.url, size: size)
                .padding(4)
                .background(selected ? Color.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            Text(item.name)
                .font(.system(size: size < 40 ? 11 : 12))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4))
                .frame(maxWidth: cellWidth - 6)
        }
        .frame(width: cellWidth)
        .contentShape(Rectangle())
        .selectionFrame(item.url)
        .onTapGesture(count: 2) { pane.open(item) }
        .simultaneousGesture(TapGesture().onEnded { click(item, items) })
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .contextMenu { MacItemMenu(model: model, pane: pane, urls: pane.selection.contains(item.url) ? pane.selection : [item.url]) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func click(_ item: LocalItem, _ items: [LocalItem]) {
        let flags = NSEvent.modifierFlags
        var s = Selection(selected: pane.selection, anchor: anchor)
        s.click(item.url, in: items.map(\.url), command: flags.contains(.command), shift: flags.contains(.shift))
        pane.selection = s.selected
        anchor = s.anchor
    }
}

/// Column view of a Mac folder: each selected folder opens in the next column.
struct MacColumnsView: View {
    @Bindable var pane: MacPaneModel
    @State private var trail: [URL] = []          // folders opened to the right of pane.folder
    @State private var selected: [URL: URL] = [:]  // the item picked in each column
    @State private var contents: [URL: [LocalItem]] = [:]  // each column's items, read once

    private func items(_ folder: URL) -> [LocalItem] {
        contents[folder] ?? []
    }

    private func load(_ folder: URL) {
        guard contents[folder] == nil else { return }
        Task.detached(priority: .userInitiated) {
            let list = MacPaneModel.list(folder).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            await MainActor.run { contents[folder] = list }
        }
    }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(([pane.folder] + trail).enumerated()), id: \.element) { index, folder in
                        column(folder, index: index)
                        Divider()
                    }
                    if let last = ([pane.folder] + trail).last, let file = selected[last],
                       !(items(last).first { $0.url == file }?.isFolder ?? true) {
                        VStack(spacing: 10) {
                            LocalIcon(url: file, size: 128)
                            Text(file.lastPathComponent).font(.headline).multilineTextAlignment(.center)
                        }
                        .padding()
                        .frame(width: 240)
                        .id("preview")
                    }
                }
            }
            .onChange(of: trail) { _, _ in withAnimation { scroller.scrollTo(trail.last ?? pane.folder, anchor: .trailing) } }
        }
        .onChange(of: pane.folder) { _, _ in trail = []; selected = [:]; contents = [:] }
    }

    private func column(_ folder: URL, index: Int) -> some View {
        List(items(folder),
             selection: Binding(
                get: { selected[folder] },
                set: { url in pick(url, in: folder, index: index) })) { item in
            HStack(spacing: 6) {
                LocalIcon(url: item.url, size: 16)
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                if item.isFolder { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
            }
            .tag(item.url)
            .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        }
        .listStyle(.plain)
        .frame(width: 220)
        .id(folder)
        .onAppear { load(folder) }
    }

    private func pick(_ url: URL?, in folder: URL, index: Int) {
        selected[folder] = url
        trail = Array(trail.prefix(index))
        guard let url else { pane.selection = []; return }
        pane.selection = [url]
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
           !NSWorkspace.shared.isFilePackage(atPath: url.path) {
            trail.append(url)
        }
    }
}

struct MacItemMenu: View {
    let model: BrowserModel
    let pane: MacPaneModel
    let urls: Set<URL>

    var body: some View {
        Button("Open") { urls.forEach { NSWorkspace.shared.open($0) } }
        Button("Copy to “\(model.title)” on \(model.deviceName)") { model.upload(Array(urls)) }
        Button("Move to “\(model.title)” on \(model.deviceName)") { model.moveToPhone(Array(urls)) }
            .help("Copies to the phone, then moves the originals to the Trash once they’ve arrived complete")
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
        Button("Move to Trash") {
            for url in urls { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        }
    }
}
