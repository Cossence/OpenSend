import CoreGraphics

/// Finder's selection rules, shared by the phone and Mac icon views.
public struct Selection<ID: Hashable> {
    public var selected: Set<ID>
    /// Where ⇧-click and ⇧-arrow ranges start from.
    public var anchor: ID?

    public init(selected: Set<ID> = [], anchor: ID? = nil) {
        self.selected = selected
        self.anchor = anchor
    }

    /// A click on an item. ⌘ adds or removes it; ⇧ selects everything from
    /// the anchor to it (⌘⇧ adds that range to what's selected); a plain click
    /// selects just it. Clicking an already-selected item without keys keeps
    /// the selection, so several items can be dragged together.
    public mutating func click(_ id: ID, in order: [ID], command: Bool, shift: Bool, keepIfSelected: Bool = false) {
        if shift, let anchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) {
            let range = Set(order[min(a, b)...max(a, b)])
            selected = command ? selected.union(range) : range
        } else if command {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            anchor = id
        } else if keepIfSelected && selected.contains(id) {
            anchor = id
        } else {
            selected = [id]
            anchor = id
        }
    }

    /// An arrow key moved to `id`; with ⇧ the range from the anchor is selected.
    public mutating func moved(to id: ID, in order: [ID], shift: Bool) {
        if shift, anchor != nil {
            click(id, in: order, command: false, shift: true)
        } else {
            selected = [id]
            anchor = id
        }
    }

    /// Drag-to-select: items whose frame touches `rect`. With ⌘ or ⇧ held,
    /// they're toggled against what was selected when the drag began (Finder).
    public static func band(_ rect: CGRect, frames: [ID: CGRect], before: Set<ID>, additive: Bool) -> Set<ID> {
        guard rect.width > 0 || rect.height > 0 else { return additive ? before : [] }
        let inside = Set(frames.filter { $0.value.intersects(rect) }.map(\.key))
        return additive ? before.symmetricDifference(inside) : inside
    }

    /// The rectangle between where a drag started and where it is now.
    public static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
