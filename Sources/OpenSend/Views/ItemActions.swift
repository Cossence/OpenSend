import AppKit
import DeviceKit
import SwiftUI
import UniformTypeIdentifiers

/// The right-click menu Finder shows for files, adapted to a phone.
struct ItemContextMenu: View {
    let model: BrowserModel
    let ids: Set<DeviceItem.ID>

    var body: some View {
        if ids.isEmpty {
            Button("New Folder") { model.newFolder() }
            Button("Copy from Mac…") { model.chooseFilesToUpload() }
            Divider()
            Button("Show View Options") { model.showPreviewPane.toggle() }
        } else {
            let count = model.selection.count
            Button("Open") { model.openSelection() }
            Divider()
            if model.showMacPane {
                Button("Copy to “\(FileManager.default.displayName(atPath: model.macPane.folder.path))”") {
                    model.copyToMac(model.selectedItems, destination: model.macPane.folder)
                }
            }
            Button("Copy to Downloads") { model.copySelectionToDownloads() }
            Button("Copy to…") { model.chooseFolderAndCopySelection() }
            Divider()
            Button("Move to Folder on Phone…") { model.chooseFolderAndMoveSelection() }
            if model.showMacPane {
                Button("Move to “\(FileManager.default.displayName(atPath: model.macPane.folder.path))”") {
                    model.moveToMac(model.selectedItems, destination: model.macPane.folder)
                }
            }
            Button("Move to Mac…") { model.chooseFolderAndMoveSelectionToMac() }
            Divider()
            let folders = model.selectedItems.filter(\.isFolder)
            if !folders.isEmpty {
                if folders.allSatisfy(model.isFavourite) {
                    Button("Remove from Sidebar") { folders.forEach(model.toggleFavourite) }
                } else {
                    Button("Add to Sidebar") { model.addSelectionToSidebar() }
                }
            }
            if model.isSearchingPhone, count == 1, let item = model.selectedItems.first {
                Button("Show in Enclosing Folder") { model.showInEnclosingFolder(item) }
            }
            Divider()
            Button("Delete…") { model.deleteSelection() }
            Divider()
            Button("Get Info") { model.showPreviewPane = true }
            if count == 1 { Button("Rename") { model.beginRename() } }
            Button(count == 1 ? "Quick Look" : "Quick Look \(count) Items") { model.quickLook.open() }
            Divider()
            Button("New Folder") { model.newFolder() }
        }
    }
}

extension BrowserModel {
    /// Right-clicking an unselected item selects it first, as in Finder.
    func prepareContextMenu(for ids: Set<DeviceItem.ID>) {
        if !ids.isSubset(of: selection) { selection = ids }
    }

    /// Lets a file be dragged to Finder, the Desktop or any app. The file is
    /// fetched from the phone when it's dropped.
    func dragProvider(for item: DeviceItem) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = item.name
        // In-app marker: a drop on the Mac pane copies through the transfer queue.
        // Dragging a selected item drags the whole selection within OpenSend.
        let ids = selection.contains(item.id) ? [item.id] + selection.filter { $0 != item.id }.sorted() : [item.id]
        provider.registerDataRepresentation(forTypeIdentifier: UTType.opensendDeviceItem.identifier, visibility: .ownProcess) { completion in
            completion(Data(ids.joined(separator: "\n").utf8), nil)
            return nil
        }
        let type = item.isFolder ? UTType.folder : item.contentType
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            let progress = Progress(totalUnitCount: 1)
            Task { @MainActor in
                do {
                    let url = try await self.localCopy(of: item)
                    progress.completedUnitCount = 1
                    completion(url, true, nil)
                } catch {
                    completion(nil, false, error)
                }
            }
            return progress
        }
        return provider
    }
}

/// An item's name that turns into a text field while renaming.
struct ItemName: View {
    let model: BrowserModel
    let item: DeviceItem
    var centered = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        if model.renamingID == item.id {
            TextField("Name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(centered ? .center : .leading)
                .focused($focused)
                .onAppear {
                    draft = item.name
                    focused = true
                }
                .onSubmit { model.commitRename(item, to: draft) }
                .onExitCommand { model.renamingID = nil }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused, model.renamingID == item.id { model.commitRename(item, to: draft) }
                }
        } else {
            Text(item.name)
                .lineLimit(centered ? 2 : 1)
                .truncationMode(.middle)
                .multilineTextAlignment(centered ? .center : .leading)
        }
    }
}

/// The item's picture: a thumbnail for photos once it's ready, otherwise Finder's icon.
struct ItemIcon: View {
    let model: BrowserModel
    let item: DeviceItem
    let size: CGFloat
    var loadThumbnail = true
    @State private var thumbnail: NSImage?

    var body: some View {
        Group {
            if let thumb = thumbnail ?? model.thumbnails.cached(item) {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: max(2, size / 40)))
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
            } else {
                Image(nsImage: FileIcons.icon(for: item))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        // Cancelled automatically when the icon scrolls away or the folder changes.
        .task(id: item.id) {
            guard loadThumbnail, size >= 32, thumbnail == nil else { return }
            thumbnail = await model.thumbnails.thumbnail(for: item)
        }
        .accessibilityHidden(true)
    }
}
