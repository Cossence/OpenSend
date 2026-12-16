import DeviceKit
import SwiftUI

/// Finder's Column view: one column per folder level, and a preview of the
/// selected file in the last column.
struct ColumnBrowserView: View {
    @Bindable var model: BrowserModel

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(model.columnTrail.enumerated()), id: \.element) { index, path in
                        BrowserColumn(model: model, path: path, index: index)
                            .frame(width: 240)
                        Divider()
                    }
                    if let file = model.selectedItems.first, !file.isFolder, model.selection.count == 1 {
                        FilePreview(model: model, item: file)
                            .frame(width: 280)
                            .id("preview")
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .onChange(of: model.columnTrail) { _, trail in
                withAnimation { scroller.scrollTo(trail.last, anchor: .trailing) }
            }
        }
    }
}

private struct BrowserColumn: View {
    let model: BrowserModel
    let path: String
    let index: Int

    /// The item highlighted in this column: the next folder in the trail, or the selected file.
    private var highlighted: DeviceItem.ID? {
        let trail = model.columnTrail
        guard let storage = model.location?.storage else { return nil }
        if index + 1 < trail.count {
            let next = trail[index + 1]
            return DeviceItem(path: next, name: "", isFolder: true, size: 0, modified: nil, storageID: storage).id
        }
        return model.selection.first
    }

    var body: some View {
        if let items = model.listing(of: path) {
            List(selection: Binding(
                get: { highlighted },
                set: { id in
                    if let id, let item = items.first(where: { $0.id == id }) {
                        model.selectInColumn(item, column: index)
                    }
                }
            )) {
                ForEach(items) { item in
                    HStack(spacing: 6) {
                        ItemIcon(model: model, item: item, size: 16, loadThumbnail: false)
                        ItemName(model: model, item: item)
                        Spacer(minLength: 0)
                        if item.isFolder {
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .tag(item.id)
                    .onDrag { model.dragProvider(for: item) }
                }
            }
            .listStyle(.plain)
            .contextMenu(forSelectionType: DeviceItem.ID.self) { ids in
                ItemContextMenu(model: model, ids: ids)
            } primaryAction: { ids in
                if let item = items.first(where: { ids.contains($0.id) }), !item.isFolder { model.open(item) }
            }
            .dropDestination(for: URL.self) { urls, _ in
                model.dropOnPhone(urls, into: path)
                return true
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The preview Finder shows for a selected file in Column view and the Preview pane.
struct FilePreview: View {
    let model: BrowserModel
    let item: DeviceItem

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ItemIcon(model: model, item: item, size: 180)
                    .padding(.top, 20)
                Text(item.name)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Text("\(item.kind) – \(item.sizeText)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("Modified").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(Formatting.date(item.modified))
                    }
                    GridRow {
                        Text("Where").foregroundStyle(.secondary)
                        Text("\(model.deviceName) › \(model.currentStorage?.name ?? "")\(item.parentPath == "/" ? "" : item.parentPath)")
                            .lineLimit(3)
                    }
                }
                .font(.callout)
                HStack {
                    Button("Open") { model.open(item) }
                    Button("Copy to Downloads") { model.copySelectionToDownloads() }
                }
                .controlSize(.small)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
    }
}
