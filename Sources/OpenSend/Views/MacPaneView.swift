import AppKit
import DeviceKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A file on the Mac, for the side-by-side pane.
struct LocalItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let isFolder: Bool
    let size: Int64
    let modified: Date?
    var id: URL { url }
    var sortDate: Date { modified ?? .distantPast }
    var sortSize: Int64 { isFolder ? -1 : size }
    var kind: String {
        (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription) ?? (isFolder ? "Folder" : "Document")
    }
}

/// The Mac folder shown beside the phone, like the second pane of a dual-pane file manager.
@MainActor
@Observable
final class MacPaneModel {
    private(set) var folder: URL
    private(set) var items: [LocalItem] = []
    /// Set when macOS refused to let OpenSend open this folder.
    private(set) var blocked: MacFolderAccess.Folder?
    var selection: Set<URL> = []
    var sortOrder: [KeyPathComparator<LocalItem>] = [KeyPathComparator(\.name, comparator: .localizedStandard)]
    /// nil: show the folder the same way as the phone side. Set when the user
    /// picks a different view in this pane; "Match Phone" clears it.
    var ownViewMode: ViewMode? = UserDefaults.standard.string(forKey: "macPaneViewMode").flatMap(ViewMode.init(rawValue:)) {
        didSet { UserDefaults.standard.set(ownViewMode?.rawValue, forKey: "macPaneViewMode") }
    }
    private var backStack: [URL] = []
    private var watcher: DispatchSourceFileSystemObject?

    init() {
        let saved = UserDefaults.standard.url(forKey: "macPaneFolder")
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        folder = saved.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? downloads
        reload()
    }

    var visibleItems: [LocalItem] { items.sorted(using: sortOrder) }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoUp: Bool { folder.path != "/" }

    func go(to url: URL, record: Bool = true) {
        if record, url != folder { backStack.append(folder) }
        folder = url
        selection = []
        UserDefaults.standard.set(url, forKey: "macPaneFolder")
        reload()
    }

    func goBack() { if let previous = backStack.popLast() { go(to: previous, record: false) } }
    func goUp() { go(to: folder.deletingLastPathComponent()) }

    func open(_ item: LocalItem) {
        if item.isFolder { go(to: item.url) } else { NSWorkspace.shared.open(item.url) }
    }

    func reload() {
        do {
            items = try Self.listing(folder)
            blocked = nil
            MacFolderAccess.record(folder, error: nil)
        } catch {
            items = []
            MacFolderAccess.record(folder, error: error)
            blocked = MacFolderAccess.isPermissionError(error) ? MacFolderAccess.folder(containing: folder) : nil
        }
        watch()
    }

    nonisolated static func list(_ folder: URL) -> [LocalItem] { (try? listing(folder)) ?? [] }

    nonisolated static func listing(_ folder: URL) throws -> [LocalItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isPackageKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                               options: [.skipsHiddenFiles])
        return urls.map { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return LocalItem(url: url, name: url.lastPathComponent,
                             isFolder: (v?.isDirectory ?? false) && !(v?.isPackage ?? false),
                             size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate)
        }
    }

    /// Refresh by itself when the folder changes, e.g. when a copy from the phone lands.
    private func watch() {
        watcher?.cancel()
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reloadSoon() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private var pendingReload: Task<Void, Never>?
    private func reloadSoon() {
        pendingReload?.cancel()
        pendingReload = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { reload() }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url { go(to: url) }
    }
}

struct MacPaneView: View {
    let model: BrowserModel
    @Bindable var pane: MacPaneModel
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch mode {
                case .icons: MacIconGrid(model: model, pane: pane)
                case .list: listView
                case .columns: MacColumnsView(pane: pane)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.opensendDeviceItem, .fileURL], isTargeted: $targeted) { providers in
                model.dropOnMac(providers, into: pane.folder)
            }
            .overlay {
                if let blocked = pane.blocked {
                    ContentUnavailableView {
                        Label("OpenSend isn’t allowed to open \(blocked.rawValue)", systemImage: "lock")
                    } description: {
                        Text("You chose Don’t Allow when macOS asked. You can change this in System Settings, under Privacy & Security ▸ Files & Folders.")
                    } actions: {
                        Button("Open System Settings") { PrivacySettings.open(.filesAndFolders) }
                    }
                    .background(.background)
                }
            }
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 3).padding(2)
                }
            }
            Divider()
            Text(pane.items.isEmpty ? "Drag files here from your phone" : "\(Formatting.itemCount(pane.items.count)) · Drag files between your phone and this folder")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
        }
    }

    private var mode: ViewMode { pane.ownViewMode ?? model.viewMode }

    private var listView: some View {
            Table(of: LocalItem.self, selection: $pane.selection, sortOrder: $pane.sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                HStack(spacing: 6) {
                    Image(nsImage: LocalIcons.icon(item.url))
                        .resizable().frame(width: 16, height: 16)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 160, ideal: 260)
            TableColumn("Date Modified", value: \.sortDate) { item in
                Text(Formatting.date(item.modified)).foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150)
            TableColumn("Size", value: \.sortSize) { item in
                Text(item.isFolder ? "--" : Formatting.size(item.size)).foregroundStyle(.secondary).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 56, ideal: 72)
        } rows: {
            ForEach(pane.visibleItems) { item in
                TableRow(item)
                    .itemProvider { NSItemProvider(contentsOf: item.url) }
            }
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            if urls.isEmpty {
                Button("Choose Folder…") { pane.chooseFolder() }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([pane.folder]) }
            } else {
                Button("Open") { urls.forEach { NSWorkspace.shared.open($0) } }
                Button("Copy to “\(model.title)” on \(model.deviceName)") { model.upload(Array(urls)) }
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                Button("Move to Trash") {
                    for url in urls { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                }
            }
        } primaryAction: { urls in
            for url in urls { if let item = pane.items.first(where: { $0.url == url }) { pane.open(item) } }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { pane.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!pane.canGoBack)
                .accessibilityLabel("Back")
                .help("Back")
            Button { pane.goUp() } label: { Image(systemName: "chevron.up") }
                .disabled(!pane.canGoUp)
                .accessibilityLabel("Enclosing folder")
                .help("Enclosing folder")
            // Like clicking a Finder window's title: jump to any enclosing folder.
            Menu {
                ForEach(ancestors, id: \.self) { url in
                    Button {
                        pane.go(to: url)
                    } label: {
                        Label { Text(FileManager.default.displayName(atPath: url.path)) } icon: {
                            Image(nsImage: LocalIcons.icon(url))
                        }
                    }
                }
                Divider()
                Button("Choose Folder…") { pane.chooseFolder() }
            } label: {
                Label {
                    Text(FileManager.default.displayName(atPath: pane.folder.path)).fontWeight(.semibold)
                } icon: {
                    Image(nsImage: LocalIcons.icon(pane.folder))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            if pane.ownViewMode != nil {
                Button("Match Phone") { pane.ownViewMode = nil }
                    .font(.caption)
                    .help("Show this folder the same way as the phone side again")
            }
            Picker("View", selection: Binding(
                get: { mode },
                set: { pane.ownViewMode = $0 == model.viewMode ? nil : $0 }
            )) {
                ForEach(ViewMode.allCases) { m in
                    Image(systemName: m.symbol).help("Show \(m.title)").tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help(pane.ownViewMode == nil ? "Showing items like the phone side. Pick a view to change just this pane." : "This pane has its own view")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    private var ancestors: [URL] {
        var result: [URL] = []
        var url = pane.folder.deletingLastPathComponent()
        while url.path != "/" {
            result.append(url)
            url = url.deletingLastPathComponent()
        }
        return result
    }
}

extension UTType {
    /// Marks drags that start on the phone, so a drop on the Mac pane becomes a
    /// queued copy (with progress and the replace dialog) rather than a plain file drop.
    static let opensendDeviceItem = UTType(importedAs: "com.cossence.opensend.device-item")
}

extension BrowserModel {
    /// Handles a drop on the Mac pane: phone files are copied with the transfer
    /// queue; files from Finder are copied with the Finder-style replace dialog.
    func dropOnMac(_ providers: [NSItemProvider], into folder: URL) -> Bool {
        let fromPhone = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.opensendDeviceItem.identifier) }
        if !fromPhone.isEmpty {
            let group = DispatchGroup()
            let lock = NSLock()
            var ids: [String] = []
            for provider in fromPhone {
                group.enter()
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.opensendDeviceItem.identifier) { data, _ in
                    if let data, let text = String(data: data, encoding: .utf8) {
                        // One drag can carry the whole selection, one id per line.
                        lock.lock(); ids.append(contentsOf: text.split(separator: "\n").map(String.init)); lock.unlock()
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                MainActor.assumeIsolated {
                    let wanted = Set(ids)
                    let items = self.knownItems.filter { wanted.contains($0.id) }
                    self.dropFromPhone(items, into: folder)
                }
            }
            return true
        }
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                    guard let decision = ConflictResolver.resolve(names: [url.lastPathComponent], existing: names) else { return }
                    var name = url.lastPathComponent
                    if decision[name] == .keepBoth { name = DevicePath.uniqueName(for: name, existing: names) }
                    let target = folder.appendingPathComponent(name)
                    if decision[url.lastPathComponent] == .replace { try? FileManager.default.trashItem(at: target, resultingItemURL: nil) }
                    try? FileManager.default.copyItem(at: url, to: target)
                }
            }
        }
        return true
    }
}
