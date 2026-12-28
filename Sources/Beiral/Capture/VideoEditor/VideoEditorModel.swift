@preconcurrency import AVFoundation
import Combine

/// Video editing state without UI: cuts, zooms, export settings, and undo.
@MainActor
final class VideoEditorModel: ObservableObject {
    /// What gets undone.
    struct Edit: Equatable {
        var timeline: EditTimeline
        var zoom: [ZoomSegment] = []
    }

    let url: URL
    let events: StudioEvents?
    @Published private(set) var edit = Edit(timeline: EditTimeline(duration: 1))
    @Published private(set) var loaded = false
    @Published private(set) var hasAudio = false
    @Published var resolution = VideoResolution.original
    @Published var muted = false
    @Published var playhead = 0.0
    @Published var selectedPiece: UUID?
    @Published var selectedZoom: UUID?
    /// What is currently being exported.
    @Published var busy: String? { didSet { export = busy.map { _ in UUID() } } }
    /// Tells one export from the next, even of the same format.
    private(set) var export: UUID?
    @Published private(set) var message: String?

    private var undoStack: [Edit] = []
    private var redoStack: [Edit] = []
    /// What has already been exported: closing with no further changes needs no prompt.
    private var exported = Edit(timeline: EditTimeline(duration: 1))
    /// An ongoing gesture counts as a single undo step.
    private var gesture: Edit?

    var timeline: EditTimeline { edit.timeline }
    var zoom: [ZoomSegment] { edit.zoom }
    var duration: Double { edit.timeline.duration }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isDirty: Bool { loaded && edit != exported }

    /// What quitting would lose: cuts and zooms not yet exported, or the export in progress.
    struct Pending: Equatable {
        var edit: Edit
        var export: UUID?
    }
    var pending: Pending? { isDirty || busy != nil ? Pending(edit: edit, export: export) : nil }

    init(url: URL, events: StudioEvents?) {
        self.url = url
        self.events = events
    }

    func load() async throws {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw CaptureError.encodingFailed }
        let length = try await video.load(.timeRange).end.seconds
        hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
        edit = Edit(timeline: EditTimeline(duration: length))
        exported = edit
        loaded = true
    }

    // MARK: Undo

    private func change(_ body: (inout Edit) -> Void) {
        var next = edit
        body(&next)
        guard next != edit else { return }
        if gesture == nil { push(edit) }
        edit = next
    }

    private func push(_ previous: Edit) {
        undoStack.append(previous)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []
    }

    func beginGesture() { if gesture == nil { gesture = edit } }

    func endGesture() {
        if let before = gesture, before != edit { push(before) }
        gesture = nil
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(edit)
        edit = previous
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(edit)
        edit = next
    }

    // MARK: Cuts

    func split() {
        var id: UUID?
        change { id = $0.timeline.split(at: playhead) }
        guard let id else { return say(String(localized: "Move the playhead inside a segment to split it.")) }
        selectedPiece = id
        selectedZoom = nil
    }

    /// The selected segment, or the one under the playhead if none is selected.
    var targetPiece: TimelinePiece? { timeline.piece(id: selectedPiece) ?? timeline.piece(at: playhead) }

    func toggleRemoved() {
        guard let piece = targetPiece else { return }
        if !piece.removed {
            var test = timeline
            test.toggleRemoved(id: piece.id)
            guard !test.keptRanges.isEmpty else { return say(String(localized: "You can’t remove everything.")) }
        }
        change { $0.timeline.toggleRemoved(id: piece.id) }
        selectedPiece = piece.id
    }

    func trimStart(_ t: Double) { trim { $0.trim(start: t) } }
    func trimEnd(_ t: Double) { trim { $0.trim(end: t) } }

    private func trim(_ body: (inout EditTimeline) -> Void) {
        var next = timeline
        body(&next)
        guard !next.keptRanges.isEmpty else { return say(String(localized: "There would be no video left.")) }
        change { $0.timeline = next }
    }

    func resetCuts() {
        change { $0.timeline.reset() }
        selectedPiece = nil
    }

    // MARK: Zoom

    var zoomIndex: Int? { zoom.firstIndex { $0.id == selectedZoom } }
    var selection: ZoomSegment? { zoomIndex.map { zoom[$0] } }

    func autoZoom() {
        guard let events else { return say(String(localized: "This video has no recorded clicks.")) }
        let found = SmartZoom.segments(for: events, duration: duration)
        guard !found.isEmpty else { return say(String(localized: "There were no clicks or typing to zoom into.")) }
        change { $0.zoom = found }
        selectedZoom = nil
        say(found.count == 1 ? String(localized: "1 zoom created.") : String(localized: "\(found.count) zooms created."))
    }

    func addZoom() {
        let start = max(0, min(playhead - 0.3, duration - 0.5))
        let segment = ZoomSegment(start: start, end: min(duration, start + 2.5), followCursor: events != nil,
                                  focus: events?.position(at: playhead) ?? CGPoint(x: 0.5, y: 0.5))
        change { $0.zoom = ($0.zoom + [segment]).sorted { $0.start < $1.start } }
        selectedZoom = segment.id
        selectedPiece = nil
    }

    func updateZoom(_ id: UUID, _ body: (inout ZoomSegment) -> Void) {
        change {
            guard let i = $0.zoom.firstIndex(where: { $0.id == id }) else { return }
            body(&$0.zoom[i])
        }
    }

    /// Moves the entire zoom, or one edge, relative to its state at the start of the drag.
    func dragZoom(_ original: ZoomSegment, edge: ZoomEdge, by delta: Double) {
        updateZoom(original.id) {
            switch edge {
            case .start: $0.start = min(max(0, original.start + delta), original.end - 0.5)
            case .end: $0.end = max(min(duration, original.end + delta), original.start + 0.5)
            case .whole:
                $0.start = min(max(0, original.start + delta), max(0, duration - original.duration))
                $0.end = $0.start + original.duration
            }
        }
    }

    enum ZoomEdge { case start, end, whole }

    func removeZoom() {
        guard let id = selectedZoom else { return }
        change { $0.zoom.removeAll { $0.id == id } }
        selectedZoom = nil
    }

    func removeAllZoom() {
        change { $0.zoom = [] }
        selectedZoom = nil
    }

    // MARK: Export

    var recipe: VideoRecipe {
        VideoRecipe(source: url, ranges: timeline.keptRanges, resolution: resolution, muted: muted, zoom: zoom, events: events)
    }

    /// Called after exporting a video or GIF matching the current UI state.
    func markExported(_ edit: Edit) { exported = edit }

    // MARK: Notification

    private var messageTask: Task<Void, Never>?

    func say(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.message = nil }
        }
    }
}
