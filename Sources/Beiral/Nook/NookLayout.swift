import SwiftUI

/// Items allowed in the Home row. Terminal and Prompter stay in the Widgets area: they need the entire notch.
enum NookItem: String, CaseIterable, Identifiable {
    case media, calendar, notes, todos, pomodoro, timers, clipboard, mirror, pulse, shortcuts, tray, volume, usage, weather
    var id: String { rawValue }

    /// The corresponding widget (media and Shelf are not widgets that can be enabled or disabled).
    var widget: WidgetKind? { WidgetKind(rawValue: rawValue) }

    init?(widget: WidgetKind) { self.init(rawValue: widget.rawValue) }

    var title: String {
        switch self {
        case .media: String(localized: "Now playing")
        case .tray: String(localized: "Shelf")
        default: widget?.title ?? rawValue
        }
    }
    var symbol: String {
        switch self {
        case .media: "music.note"
        case .tray: "tray.fill"
        default: widget?.symbol ?? "square"
        }
    }

    /// Width in cells.
    var cells: Int {
        switch self {
        case .mirror: 2
        case .pulse, .shortcuts, .tray, .usage: 4
        case .media, .calendar, .notes, .todos, .pomodoro, .timers, .clipboard, .volume, .weather: 5
        }
    }
    var width: CGFloat { CGFloat(cells) * NookLayout.cell }
}

/// Stateless row calculations.
enum NookLayout {
    static let cell: CGFloat = 54
    static let spacing: CGFloat = 12
    /// Side margins of the open notch content (both sides combined).
    static var margins: CGFloat { 2 * (Tunable.contentMargin.value() + 10) }
    /// Minimum open notch width: fits the area menu on one side and buttons on the other.
    static let minNotchWidth: CGFloat = 640
    /// The default Home layout.
    static let defaults: [NookItem] = [.media, .pulse, .pomodoro, .todos]
    /// The default through version 0.43: existing users who have not customized Home keep it.
    static let previousDefaults: [NookItem] = [.media, .calendar, .todos, .pomodoro]

    static func width(of items: [NookItem]) -> CGFloat {
        items.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(items.count - 1, 0))
    }

    /// How far the row can shrink to fit: anything smaller is unreadable.
    static let minScale: CGFloat = 0.55

    /// Row scale in a space narrower than the row (1 when it fits).
    static func scale(for items: [NookItem], available: CGFloat) -> CGFloat {
        let wanted = width(of: items)
        // The tolerance covers the reverse calculation from the minimum width.
        guard wanted > available + 0.5 else { return 1 }
        return max(available / wanted, minScale)
    }

    /// The row does not fit even at its smallest size: scroll horizontally instead.
    static func scrolls(_ items: [NookItem], available: CGFloat) -> Bool { width(of: items) * minScale > available + 0.5 }

    /// The smallest notch that fits the row without clipping anything.
    static func minWidth(for items: [NookItem]) -> CGFloat {
        max((width(of: items) * minScale + margins).rounded(.up), minNotchWidth)
    }

    /// Open notch width: the selected width (`chosen`; the row shrinks to fit), or the row width if unset. Never
    /// exceeds `limit`. `headerFloor` is the header's required width, whether a width is selected or not.
    static func notchWidth(for items: [NookItem], limit: CGFloat, minimum: CGFloat = minNotchWidth,
                           chosen: CGFloat? = nil, headerFloor: CGFloat = 0) -> CGFloat {
        let wanted = chosen.map { max($0, minWidth(for: items)) } ?? max(width(of: items) + margins, minimum)
        return min(max(wanted, headerFloor, minNotchWidth), max(limit, minNotchWidth))
    }

    /// Width control range: from the smallest width that fits the row to the screen's available width. If even the
    /// smallest does not fit, both endpoints are equal and there is nothing to choose.
    static func sliderRange(for items: [NookItem], limit: CGFloat, bounds: ClosedRange<Double>) -> ClosedRange<Double> {
        let high = min(Double(max(limit, minNotchWidth)), bounds.upperBound)
        return min(Double(minWidth(for: items)), high)...high
    }

    /// Rounds to the step while preserving range endpoints that are not multiples of it.
    static func snap(_ v: Double, to step: Double, in range: ClosedRange<Double>) -> Double {
        // Near an endpoint, use the nearest one: in a short range, the two tolerances overlap.
        let toLow = v - range.lowerBound, toHigh = range.upperBound - v
        if min(toLow, toHigh) <= step / 2 { return toHigh <= toLow ? range.upperBound : range.lowerBound }
        return min(max((v / step).rounded() * step, range.lowerBound), range.upperBound)
    }

    /// Width of areas outside Home. Shelf and Music have their own width in cells (`cells`); others use the general
    /// width. `headerFloor` is the header width needed to keep content out from under the camera.
    static func areaWidth(cells: Double?, general: CGFloat, headerFloor: CGFloat, limit: CGFloat) -> CGFloat {
        let wanted = cells.map { CGFloat($0) * cell + margins } ?? max(general, minNotchWidth)
        return min(max(wanted, headerFloor), max(limit, minNotchWidth))
    }

    /// Both header sides have equal width to keep the camera in the center gap: use the fuller side (`side`).
    static func headerFloor(side: CGFloat, notch: CGFloat) -> CGFloat {
        side > 0 ? 2 * (side + 24) + notch + 20 : 0
    }

    /// How much to stretch each widget when the row is narrower than the notch.
    static func stretch(for items: [NookItem], available: CGFloat) -> CGFloat {
        let cells = items.reduce(0) { $0 + $1.width }
        guard cells > 0 else { return 1 }
        return max((available - (width(of: items) - cells)) / cells, 1)
    }

    /// Reads the saved order: use defaults if absent; remove unknown and duplicate names.
    static func parse(_ saved: [String]?) -> [NookItem] {
        guard let saved else { return defaults }
        var seen = Set<NookItem>()
        return saved.compactMap(NookItem.init(rawValue:)).filter { seen.insert($0).inserted }
    }

    /// The row during a drag: the widget leaves its position and reappears at the drop location if over the notch.
    static func preview(_ items: [NookItem], drag: NookDrag?) -> [NookItem] {
        // A gallery card outside the notch leaves the row unchanged, even if the widget is already in it.
        guard let drag, drag.fromRow || drag.index != nil else { return items }
        var row = items.filter { $0 != drag.item }
        if let i = drag.index { row.insert(drag.item, at: min(max(i, 0), row.count)) }
        return row
    }

    /// Insertion position: after all frames whose centers are to the left of the cursor.
    static func insertIndex(midXs: [CGFloat], x: CGFloat) -> Int { midXs.filter { $0 < x }.count }

    /// The cursor is over the notch (with some tolerance), so dropping adds the widget to the row.
    static func isDropZone(_ point: CGPoint, notch: CGRect) -> Bool {
        !notch.isEmpty && notch.insetBy(dx: -40, dy: -30).contains(point)
    }

    /// Moves `item` to `index` among visible items without changing hidden items' positions.
    static func move(_ item: NookItem, to index: Int, in items: [NookItem], visible: (NookItem) -> Bool) -> [NookItem] {
        guard items.contains(item) else { return items }
        var rest = items.filter { $0 != item }
        let shown = rest.filter(visible)
        if index < shown.count, let at = rest.firstIndex(of: shown[max(index, 0)]) {
            rest.insert(item, at: at)
        } else if let last = shown.last, let at = rest.firstIndex(of: last) {
            rest.insert(item, at: at + 1)
        } else {
            rest.append(item)
        }
        return rest
    }
}

/// A widget being dragged in edit mode.
struct NookDrag: Equatable {
    let item: NookItem
    /// From the row (dropping outside removes it) or the gallery (dropping outside does nothing).
    let fromRow: Bool
    /// The drop position; `nil` when the cursor is outside the notch.
    var index: Int?

    /// The row frame for `item` is just the drop placeholder for the dragged widget.
    func isPlaceholder(_ item: NookItem) -> Bool { item == self.item && (fromRow || index != nil) }
}

/// Which widgets are in the Home row, and in what order.
@MainActor
final class NookStore: ObservableObject {
    static let shared = NookStore()

    private let defaults: UserDefaults
    @Published private(set) var items: [NookItem]
    @Published var dividers: Bool { didSet { defaults.set(dividers, forKey: Pref.nookDividers) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = NookLayout.parse(defaults.stringArray(forKey: Pref.nookItems))
        dividers = defaults.object(forKey: Pref.nookDividers) as? Bool ?? true
    }

    private func isOn(_ item: NookItem) -> Bool {
        if let module = Self.module(of: item), !module.isOn(defaults) { return false }
        return item.widget.map { defaults.bool(forKey: $0.prefKey) } ?? true
    }

    /// The widget that disappears with its module (preserving its row position).
    static func module(of item: NookItem) -> AppModule? {
        switch item {
        case .tray: .tray
        case .clipboard: .clipboard
        default: nil
        }
    }

    /// Enabling or disabling a module changes the row without changing the saved layout.
    func modulesChanged() { objectWillChange.send() }

    /// Visible items: a widget disabled in Settings keeps its position but is not shown.
    var visible: [NookItem] { items.filter(isOn) }
    /// Items still available to add.
    var missing: [NookItem] { NookItem.allCases.filter { !visible.contains($0) } }
    /// Enabled widgets outside the row: shown in the Widgets area.
    var outside: [WidgetKind] {
        WidgetKind.allCases.filter { k in
            defaults.bool(forKey: k.prefKey) && !(NookItem(widget: k).map(items.contains) ?? false)
                && !(k == .clipboard && !AppModule.clipboard.isOn(defaults))
                // They already have their own entries in the area menu.
                && !(k == .terminal && Workspace.terminal.isAvailable(defaults))
                && !(k == .calendar && Workspace.calendar.isAvailable(defaults))
        }
    }

    private func save(_ new: [NookItem]) {
        items = new
        defaults.set(new.map(\.rawValue), forKey: Pref.nookItems)
    }

    /// Appends to the row (and enables the widget if disabled).
    func add(_ item: NookItem) {
        if let k = item.widget { defaults.set(true, forKey: k.prefKey) }
        save(items.filter { $0 != item } + [item])
    }
    /// Removes from the row. The widget stays enabled and moves to the Widgets area.
    func remove(_ item: NookItem) { save(items.filter { $0 != item }) }
    func move(_ item: NookItem, to index: Int) { save(NookLayout.move(item, to: index, in: items, visible: isOn)) }
    /// End of a drag: insert (or move) at the drop position; dropping outside removes items dragged from the row.
    func drop(_ drag: NookDrag) {
        guard let index = drag.index else {
            if drag.fromRow { remove(drag.item) }
            return
        }
        if !visible.contains(drag.item) { add(drag.item) }
        move(drag.item, to: index)
    }
    func restoreDefaults() {
        for k in NookLayout.defaults.compactMap(\.widget) { defaults.set(true, forKey: k.prefKey) }
        save(NookLayout.defaults)
        dividers = true
    }
}
