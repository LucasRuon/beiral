import Foundation

/// A timeline segment. Times always refer to the original video.
struct TimelinePiece: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var removed = false

    var duration: Double { end - start }
}

/// Trim, split, remove, and restore segments. Nothing here modifies the file.
struct EditTimeline: Equatable {
    /// The smallest piece a split or trim can leave.
    static let minimumPiece = 0.15

    private(set) var pieces: [TimelinePiece]
    private(set) var trimStart = 0.0
    private(set) var trimEnd: Double

    init(duration: Double) {
        let duration = max(0.1, duration)
        pieces = [TimelinePiece(start: 0, end: duration)]
        trimEnd = duration
    }

    var duration: Double { pieces.last?.end ?? 0 }
    var isTrimmed: Bool { trimStart > 0.001 || trimEnd < duration - 0.001 }
    var hasEdits: Bool { isTrimmed || pieces.count > 1 || pieces.contains { $0.removed } }

    func piece(at t: Double) -> TimelinePiece? {
        pieces.first { t >= $0.start && t < $0.end } ?? (t >= duration ? pieces.last : nil)
    }

    func piece(id: UUID?) -> TimelinePiece? { pieces.first { $0.id == id } }

    /// Splits at `t`; returns the right piece, or `nil` if too close to an edge.
    @discardableResult
    mutating func split(at t: Double) -> UUID? {
        guard let i = pieces.firstIndex(where: { t > $0.start + Self.minimumPiece && t < $0.end - Self.minimumPiece }) else { return nil }
        let left = pieces[i]
        let right = TimelinePiece(start: t, end: left.end, removed: left.removed)
        pieces[i].end = t
        pieces.insert(right, at: i + 1)
        return right.id
    }

    mutating func toggleRemoved(id: UUID) {
        guard let i = pieces.firstIndex(where: { $0.id == id }) else { return }
        pieces[i].removed.toggle()
    }

    mutating func trim(start: Double) { trimStart = min(max(0, start), trimEnd - Self.minimumPiece) }
    mutating func trim(end: Double) { trimEnd = max(min(duration, end), trimStart + Self.minimumPiece) }

    /// Restores the entire video.
    mutating func reset() {
        // The first segment retains its identity: undoing everything matches the initially opened state.
        var first = pieces[0]
        first.end = duration
        first.removed = false
        pieces = [first]
        trimStart = 0
        trimEnd = first.end
    }

    /// What remains in the final video, with adjacent ranges merged.
    var keptRanges: [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for p in pieces where !p.removed {
            let lo = max(p.start, trimStart), hi = min(p.end, trimEnd)
            guard hi - lo > 0.001 else { continue }
            if let last = result.last, abs(last.upperBound - lo) < 0.001 {
                result[result.count - 1] = last.lowerBound...hi
            } else {
                result.append(lo...hi)
            }
        }
        return result
    }

    var finalDuration: Double { keptRanges.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    /// For the preview: where to jump if `t` is outside the kept ranges; `nil` if `t` is kept. After the last segment,
    /// returns the full duration.
    func skipTarget(from t: Double) -> Double? {
        let kept = keptRanges
        // The player returns frame-rounded times: a fraction before the boundary already counts as the segment.
        if kept.contains(where: { t >= $0.lowerBound - 0.02 && t < $0.upperBound }) { return nil }
        return kept.first { $0.lowerBound > t }?.lowerBound ?? duration
    }
}
