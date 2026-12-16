import AppKit
import DeviceKit
import SwiftUI

/// Where each item sits in an icon grid, for drag-to-select.
struct ItemFramesKey: PreferenceKey {
    static let defaultValue: [AnyHashable: CGRect] = [:]
    static func reduce(value: inout [AnyHashable: CGRect], nextValue: () -> [AnyHashable: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    /// Reports this item's frame to the surrounding `selectionArea`.
    func selectionFrame(_ id: some Hashable) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: ItemFramesKey.self, value: [AnyHashable(id): g.frame(in: .named(SelectionArea<Int>.space))])
        })
    }

    /// Finder's empty-space behaviour: click to deselect, drag to draw a
    /// selection box (⌘ or ⇧ adds to the selection).
    func selectionArea<ID: Hashable>(selected: @escaping () -> Set<ID>, select: @escaping (Set<ID>) -> Void,
                                     onClick: @escaping () -> Void = {}) -> some View {
        modifier(SelectionArea<ID>(selected: selected, select: select, onClick: onClick))
    }
}

struct SelectionArea<ID: Hashable>: ViewModifier {
    static var space: String { "selectionArea" }
    let selected: () -> Set<ID>
    let select: (Set<ID>) -> Void
    let onClick: () -> Void

    @State private var frames: [AnyHashable: CGRect] = [:]
    @State private var start: CGPoint?
    @State private var band: CGRect?
    @State private var before: Set<ID> = []
    @State private var additive = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(ItemFramesKey.self) { frames = $0 }
            .overlay(alignment: .topLeading) {
                if let band {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.15))
                        .overlay(Rectangle().strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1))
                        .frame(width: band.width, height: band.height)
                        .offset(x: band.minX, y: band.minY)
                        .allowsHitTesting(false)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                    .onChanged { value in
                        if start == nil {
                            // Drags that begin on an item move the item instead.
                            guard !frames.values.contains(where: { $0.contains(value.startLocation) }) else { return }
                            start = value.startLocation
                            before = selected()
                            let flags = NSEvent.modifierFlags
                            additive = flags.contains(.command) || flags.contains(.shift)
                        }
                        guard let start else { return }
                        let rect = Selection<ID>.rect(from: start, to: value.location)
                        guard rect.width > 3 || rect.height > 3 else { return }
                        band = rect
                        var typed: [ID: CGRect] = [:]
                        for (key, frame) in frames { if let id = key.base as? ID { typed[id] = frame } }
                        select(Selection.band(rect, frames: typed, before: before, additive: additive))
                    }
                    .onEnded { _ in
                        if start != nil && band == nil {
                            if !additive { select([]) }
                            onClick()
                        }
                        start = nil
                        band = nil
                    }
            )
    }
}
