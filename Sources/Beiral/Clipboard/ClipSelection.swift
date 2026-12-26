import Foundation

/// Clipboard panel multiple selection, in paste order. Empty means "only the highlighted card": a single item is
/// not a multiple selection.
struct ClipSelection: Equatable {
    private(set) var ids: [UUID] = []
    private var anchor: UUID?

    var isActive: Bool { !ids.isEmpty }
    /// Position in paste order (1, 2, 3…).
    func number(of id: UUID) -> Int? { ids.firstIndex(of: id).map { $0 + 1 } }

    /// ⌘ click: add or remove. `current` is the highlighted card that starts the selection. Returns the remaining item
    /// when the selection collapses, so it stays highlighted.
    @discardableResult
    mutating func toggle(_ id: UUID, current: UUID?) -> UUID? {
        var list = ids
        if list.isEmpty, let current { list = [current] }
        if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
        anchor = id
        set(list)
        return list.count == 1 ? list[0] : nil
    }

    /// ⇧ click and ⇧ arrows: from the anchor to `id`, in the gesture's traversal order.
    mutating func extend(to id: UUID, in visible: [UUID], current: UUID?) {
        guard let start = anchor.flatMap({ visible.contains($0) ? $0 : nil }) ?? current,
              let from = visible.firstIndex(of: start), let to = visible.firstIndex(of: id) else { return }
        set(from <= to ? Array(visible[from...to]) : visible[to...from].reversed())
        anchor = start
    }

    mutating func all(_ visible: [UUID]) {
        anchor = visible.first
        set(visible)
    }

    /// Cards removed from view by search or deletion leave the selection.
    mutating func keep(_ visible: [UUID]) {
        let on = Set(visible)
        set(ids.filter(on.contains))
    }

    mutating func clear() { (ids, anchor) = ([], nil) }

    private mutating func set(_ list: [UUID]) { ids = list.count > 1 ? list : [] }
}
