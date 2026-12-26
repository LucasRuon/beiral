import SwiftUI

/// What the window requests from the controller.
struct VideoEditorActions {
    var playPause: () -> Void
    var seek: (Double) -> Void
    var saveVideo: () -> Void
    var saveGIF: () -> Void
    var saveFrame: () -> Void
    var cancelExport: () -> Void
}

private func clock(_ t: Double) -> String {
    let t = max(0, t)
    return String(format: "%02d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
}

/// The top bar: size, sound, and output options.
struct VideoEditorTopBar: View {
    @ObservedObject var model: VideoEditorModel
    let actions: VideoEditorActions

    var body: some View {
        HStack(spacing: 10) {
            Picker("Size", selection: $model.resolution) {
                ForEach(VideoResolution.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 110)
            if model.hasAudio { Toggle("No sound", isOn: $model.muted).toggleStyle(.checkbox) }
            Spacer(minLength: 8)
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).font(.system(size: 12))
                Button("Cancel", action: actions.cancelExport)
            } else {
                if let message = model.message {
                    Text(message).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Button("Frame", systemImage: "photo", action: actions.saveFrame)
                    .help("Save the current frame as an image")
                Button("GIF", systemImage: "photo.stack", action: actions.saveGIF)
                    .help("Export as GIF (⌘E)")
                Button("Export MP4", systemImage: "square.and.arrow.down", action: actions.saveVideo)
                    .buttonStyle(.borderedProminent)
                    .help("Export a new video (⌘S). The original doesn’t change.")
            }
        }
        .disabled(!model.loaded)
        .padding(.horizontal, 12)
        .frame(height: 40)
    }
}

/// Below the video: playback controls, cuts, and zoom.
struct VideoEditorTimeline: View {
    @ObservedObject var model: VideoEditorModel
    let playing: Bool
    let actions: VideoEditorActions

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: actions.playPause) { Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 16) }
                    .help("Play or pause (Space)")
                    .accessibilityLabel(playing ? "Pause" : "Play")
                Text("\(clock(model.playhead)) / \(clock(model.duration))")
                    .font(.system(size: 12).monospacedDigit())
                Divider().frame(height: 16)
                Button("Start Here") { model.trimStart(model.playhead) }.help("Trim the start at the playhead (I)")
                Button("End Here") { model.trimEnd(model.playhead) }.help("Trim the end at the playhead (O)")
                Button("Split", systemImage: "scissors") { model.split() }.help("Split at the playhead (S)")
                Button(model.targetPiece?.removed == true ? "Restore Segment" : "Remove Segment",
                       systemImage: model.targetPiece?.removed == true ? "arrow.uturn.backward" : "trash") { model.toggleRemoved() }
                    .disabled(model.timeline.pieces.count < 2)
                    .help("Remove or restore the chosen segment (⌫)")
                if model.timeline.hasEdits { Button("Whole video") { model.resetCuts() } }
                Spacer(minLength: 4)
                if model.timeline.hasEdits {
                    Text("Comes out at \(clock(model.timeline.finalDuration))")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!model.canUndo).help("Undo (⌘Z)").accessibilityLabel("Undo")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!model.canRedo).help("Redo (⇧⌘Z)").accessibilityLabel("Redo")
            }
            CutTrack(model: model, seek: actions.seek).frame(height: 34)
            HStack(spacing: 8) {
                Label("Zoom", systemImage: "plus.magnifyingglass").font(.system(size: 12, weight: .semibold))
                Button("Automatic", systemImage: "wand.and.stars") { model.autoZoom() }
                    .disabled(model.events == nil)
                    .help(model.events == nil ? "Only for videos recorded by Beiral" : "Zoom into clicks and typing")
                Button("Here", systemImage: "plus") { model.addZoom() }.help("Add a zoom at the playhead (Z)")
                if !model.zoom.isEmpty { Button("Remove All") { model.removeAllZoom() } }
                Spacer(minLength: 4)
                if let zoom = model.selection {
                    Slider(value: Binding(get: { zoom.scale }, set: { v in model.updateZoom(zoom.id) { $0.scale = v } }),
                           in: 1.2...4) { editing in editing ? model.beginGesture() : model.endGesture() }
                        .frame(width: 130)
                        .accessibilityLabel("Zoom strength")
                    Text(String(format: "%.1f×", zoom.scale)).font(.system(size: 11).monospacedDigit()).frame(width: 34)
                    Toggle("Follow the pointer", isOn: Binding(get: { zoom.followCursor },
                                                              set: { v in model.updateZoom(zoom.id) { $0.followCursor = v } }))
                        .toggleStyle(.checkbox).disabled(model.events == nil)
                    Button(role: .destructive) { model.removeZoom() } label: { Image(systemName: "trash") }
                        .help("Remove this zoom (⌫)").accessibilityLabel("Remove this zoom")
                }
            }
            ZoomTrack(model: model, seek: actions.seek).frame(height: 34)
        }
        .controlSize(.small)
        .disabled(!model.loaded || model.busy != nil)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct Playhead: View {
    let x: CGFloat
    var body: some View {
        Rectangle().fill(.white).frame(width: 2).offset(x: x - 1).allowsHitTesting(false)
    }
}

/// Segments, trimmed-out regions, and the two handles.
private struct CutTrack: View {
    @ObservedObject var model: VideoEditorModel
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let pps = geo.size.width / CGFloat(max(0.1, model.duration)) // points per second
            ZStack(alignment: .leading) {
                ForEach(model.timeline.pieces) { p in
                    let selected = p.id == model.selectedPiece
                    RoundedRectangle(cornerRadius: 6)
                        .fill(p.removed ? Color.red.opacity(0.18) : Color.green.opacity(0.45))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                            selected ? Color.white : (p.removed ? Color.red.opacity(0.7) : Color.white.opacity(0.25)),
                            style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: p.removed ? [4, 3] : [])))
                        .overlay {
                            if p.removed, CGFloat(p.duration) * pps > 18 {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.red)
                            }
                        }
                        .frame(width: max(2, CGFloat(p.duration) * pps - 2))
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            model.selectedPiece = p.id
                            model.selectedZoom = nil
                            seek(p.start + Double(location.x / pps))
                        }
                        .offset(x: CGFloat(p.start) * pps + 1)
                        .accessibilityLabel(p.removed ? String(localized: "Clip from \(clock(p.start)) to \(clock(p.end)), removed")
                            : String(localized: "Clip from \(clock(p.start)) to \(clock(p.end))"))
                }
                shade(width: CGFloat(model.timeline.trimStart) * pps, x: 0)
                shade(width: CGFloat(model.duration - model.timeline.trimEnd) * pps,
                      x: CGFloat(model.timeline.trimEnd) * pps)
                Playhead(x: CGFloat(model.playhead) * pps)
                handle(x: CGFloat(model.timeline.trimStart) * pps, pps: pps, label: String(localized: "start.noun", defaultValue: "Start")) { model.trimStart($0) }
                handle(x: CGFloat(model.timeline.trimEnd) * pps - 8, pps: pps, label: String(localized: "end.noun", defaultValue: "End")) { model.trimEnd($0) }
            }
            .coordinateSpace(name: "cortes")
        }
    }

    private func shade(width: CGFloat, x: CGFloat) -> some View {
        Rectangle().fill(.black.opacity(0.65)).frame(width: max(0, width)).offset(x: x).allowsHitTesting(false)
    }

    private func handle(x: CGFloat, pps: CGFloat, label: String, set: @escaping (Double) -> Void) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(Color.yellow)
            .frame(width: 8)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("cortes"))
                .onChanged { value in
                    model.beginGesture()
                    let t = Double(value.location.x / pps)
                    set(t)
                    seek(min(max(0, t), model.duration))
                }
                .onEnded { _ in model.endGesture() })
            .offset(x: x)
            .help("Drag to trim the \(label.lowercased())")
            .accessibilityLabel(label)
    }
}

private struct ZoomTrack: View {
    @ObservedObject var model: VideoEditorModel
    let seek: (Double) -> Void
    @State private var origin: ZoomSegment?

    var body: some View {
        GeometryReader { geo in
            let pps = geo.size.width / CGFloat(max(0.1, model.duration))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06))
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        model.selectedZoom = nil
                        seek(Double(location.x / pps))
                    }
                ForEach(model.zoom) { segment in
                    let selected = segment.id == model.selectedZoom
                    let width = max(20, CGFloat(segment.duration) * pps)
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.accentColor.opacity(selected ? 0.85 : 0.5))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(selected ? 0.9 : 0.25),
                                                                                lineWidth: selected ? 2 : 1))
                        .overlay(Text(String(format: "%.1f×", segment.scale)).font(.system(size: 10, weight: .semibold)))
                        .overlay(alignment: .leading) { edge(segment, pps: pps, .start) }
                        .overlay(alignment: .trailing) { edge(segment, pps: pps, .end) }
                        .frame(width: width)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.selectedZoom = segment.id
                            model.selectedPiece = nil
                        }
                        .gesture(drag(segment, pps: pps, .whole))
                        .offset(x: CGFloat(segment.start) * pps)
                        .accessibilityLabel("Zoom from \(clock(segment.start)) to \(clock(segment.end))")
                }
                Playhead(x: CGFloat(model.playhead) * pps)
            }
            .coordinateSpace(name: "zoom")
        }
    }

    private func edge(_ segment: ZoomSegment, pps: CGFloat, _ edge: VideoEditorModel.ZoomEdge) -> some View {
        Rectangle().fill(Color.white.opacity(0.35)).frame(width: 5)
            .contentShape(Rectangle())
            .highPriorityGesture(drag(segment, pps: pps, edge))
    }

    private func drag(_ segment: ZoomSegment, pps: CGFloat, _ edge: VideoEditorModel.ZoomEdge) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("zoom"))
            .onChanged { value in
                if origin?.id != segment.id { origin = segment; model.beginGesture() }
                guard let origin else { return }
                model.selectedZoom = origin.id
                model.dragZoom(origin, edge: edge, by: Double(value.translation.width / pps))
            }
            .onEnded { _ in
                origin = nil
                model.endGesture()
            }
    }
}
