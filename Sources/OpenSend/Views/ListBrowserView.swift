import DeviceKit
import SwiftUI

/// Finder's List view: sortable columns, native row selection and keyboard navigation.
struct ListBrowserView: View {
    @Bindable var model: BrowserModel

    var body: some View {
        Table(of: DeviceItem.self, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                HStack(spacing: 6) {
                    ItemIcon(model: model, item: item, size: 16, loadThumbnail: false)
                    ItemName(model: model, item: item)
                }
            }
            .width(min: 180, ideal: 320)

            TableColumn("Date Modified", value: \.sortDate) { item in
                Text(Formatting.date(item.modified)).foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 170)

            TableColumn("Size", value: \.sortSize) { item in
                Text(item.sizeText).foregroundStyle(.secondary).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 80)

            TableColumn("Kind", value: \.kind) { item in
                Text(item.kind).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 140)
        } rows: {
            ForEach(model.visibleItems) { item in
                TableRow(item)
                    .itemProvider { model.dragProvider(for: item) }
                    .dropDestination(for: URL.self) { urls in
                        if item.isFolder { model.dropOnPhone(urls, into: item.path) }
                    }
            }
        }
        .contextMenu(forSelectionType: DeviceItem.ID.self) { ids in
            ItemContextMenu(model: model, ids: ids)
                .onAppear { model.prepareContextMenu(for: ids) }
        } primaryAction: { ids in
            model.selection = ids
            model.openSelection()
        }
        .alternatingRowBackgrounds(.enabled)
    }
}
