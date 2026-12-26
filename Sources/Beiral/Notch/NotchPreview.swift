import Foundation

/// What to show in the notch while a setting changes. Otherwise the effect is invisible: the notch is closed while
/// Settings is in front.
enum NotchPreview: Equatable {
    /// The closed notch, as it is.
    case closed
    /// The closed notch with side content (sample content if empty).
    case closedSides
    /// An area with its own dimensions.
    case area(Workspace)
    /// Any area using the general width.
    case generalWidth
    /// Open as it is (height, padding, glass).
    case open

    /// The area to show; `nil` means the closed notch.
    func workspace(current: Workspace, isOpen: Bool, _ d: UserDefaults = .standard) -> Workspace? {
        switch self {
        case .closed, .closedSides: return nil
        case .area(let ws): return ws
        // Calendar grows with events, so it would not show the selected height.
        case .open: return isOpen && current != .calendar ? current : .nook
        case .generalWidth:
            func fits(_ ws: Workspace) -> Bool { ws != .nook && ws.widthCells == nil && ws.isAvailable(d) }
            if isOpen && fits(current) { return current }
            return [.capture, .agents, .messages].first(where: fits) ?? .widgets
        }
    }
}
