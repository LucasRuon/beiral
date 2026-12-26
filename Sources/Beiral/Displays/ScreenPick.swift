import Foundation

/// Choose a display by mouse position in a multiple-display setup.
enum ScreenPick {
    /// Index of the display containing the point. Include the top edge (the mouse at the top has `y == maxY`); a point
    /// outside all displays uses the nearest one.
    static func index(of p: CGPoint, in frames: [CGRect]) -> Int? {
        func distance(_ r: CGRect) -> CGFloat {
            hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
        }
        if let i = frames.firstIndex(where: { $0.contains(p) }) { return i }
        return frames.indices.min { distance(frames[$0]) < distance(frames[$1]) }
    }
}
