import AppKit
import DeviceKit
import SwiftUI

/// Finder's Icon view: icons sized by the status bar slider, labels under them,
/// click / ⌘-click / ⇧-click selection, arrow keys and double-click to open.
struct IconBrowserView: View {
    @Bindable var model: BrowserModel
    @FocusState private var focused: Bool
    @State private var anchor: DeviceItem.ID?
    @State private var columns = 1

    private var cellWidth: CGFloat { max(model.iconSize + 28, 96) }

    var body: some View {
        let items = model.visibleItems
        GeometryReader { geo in
            ScrollViewReader { scroller in
                scrollView(items, height: geo.size.height)
                    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                        move(press.key, in: items, scroller: scroller)
                        return .handled
                    }
                    .onChange(of: geo.size.width) { _, width in updateColumns(width) }
                    .onChange(of: model.iconSize) { _, _ in updateColumns(geo.size.width) }
                    .onAppear { updateColumns(geo.size.width) }
            }
        }
    }

    private func scrollView(_ items: [DeviceItem], height: CGFloat) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth, maximum: cellWidth), spacing: 8)],
                      alignment: .center, spacing: 14) {
                ForEach(items) { item in
                    cell(item, in: items)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
            .selectionArea(selected: { model.selection }, select: { model.selection = $0 },
                           onClick: { focused = true; model.quickLook.selectionChanged() })
        }
        .contextMenu { ItemContextMenu(model: model, ids: []) }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
    }

    private func cell(_ item: DeviceItem, in items: [DeviceItem]) -> some View {
        IconCell(model: model, item: item, selected: model.selection.contains(item.id), width: cellWidth)
            .id(item.id)
            .selectionFrame(item.id)
            .onTapGesture(count: 2) { model.open(item) }
            .simultaneousGesture(TapGesture().onEnded { click(item, in: items) })
            .contextMenu {
                ItemContextMenu(model: model, ids: [item.id])
                    .onAppear { model.prepareContextMenu(for: [item.id]) }
            }
            .onDrag { model.dragProvider(for: item) }
            .dropDestination(for: URL.self) { urls, _ in
                guard item.isFolder else { return false }
                model.dropOnPhone(urls, into: item.path)
                return true
            }
    }

    private func updateColumns(_ width: CGFloat) {
        columns = max(1, Int((width - 32 + 8) / (cellWidth + 8)))
    }

    private func click(_ item: DeviceItem, in items: [DeviceItem]) {
        focused = true
        let flags = NSEvent.modifierFlags
        if model.renamingID != nil && model.renamingID != item.id { model.renamingID = nil }
        var s = Selection(selected: model.selection, anchor: anchor)
        s.click(item.id, in: items.map(\.id), command: flags.contains(.command), shift: flags.contains(.shift))
        model.selection = s.selected
        anchor = s.anchor
        model.quickLook.selectionChanged()
    }

    private func move(_ key: KeyEquivalent, in items: [DeviceItem], scroller: ScrollViewProxy) {
        guard !items.isEmpty else { return }
        let current = items.lastIndex { model.selection.contains($0.id) }
        var index: Int
        if let current {
            switch key {
            case .leftArrow: index = current - 1
            case .rightArrow: index = current + 1
            case .upArrow: index = current - columns
            default: index = current + columns
            }
        } else {
            index = 0
        }
        index = min(max(index, 0), items.count - 1)
        var s = Selection(selected: model.selection, anchor: anchor)
        s.moved(to: items[index].id, in: items.map(\.id), shift: NSEvent.modifierFlags.contains(.shift))
        model.selection = s.selected
        anchor = s.anchor
        scroller.scrollTo(items[index].id)
        model.quickLook.selectionChanged()
    }
}

private struct IconCell: View {
    let model: BrowserModel
    let item: DeviceItem
    let selected: Bool
    let width: CGFloat

    var body: some View {
        VStack(spacing: 4) {
            ItemIcon(model: model, item: item, size: model.iconSize)
                .padding(4)
                .background(selected ? Color.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            ItemName(model: model, item: item, centered: true)
                .font(.system(size: model.iconSize < 40 ? 11 : 12))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4))
                .frame(maxWidth: width - 6)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
