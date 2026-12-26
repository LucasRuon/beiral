import AVKit
import SwiftUI

/// What the Videos window shows: the list or a file's trim editor.
@MainActor
final class VideoWindowModel: ObservableObject {
    static let shared = VideoWindowModel()
    @Published var trimming: URL?
}

/// "Videos" window: recent downloads and the trim editor.
struct VideoWindowView: View {
    @ObservedObject private var model = VideoWindowModel.shared

    var body: some View {
        if let file = model.trimming {
            VideoTrimView(file: file) { model.trimming = nil }.id(file)
        } else {
            VideoHistoryView()
        }
    }
}

private struct VideoHistoryView: View {
    @ObservedObject private var history = VideoHistory.shared
    @State private var confirming = false
    @State private var copied: UUID?

    var body: some View {
        let shown = history.available
        VStack(spacing: 0) {
            if shown.isEmpty {
                ContentUnavailableView(history.records.isEmpty ? "No videos yet" : "Files not found",
                                       systemImage: "film",
                                       description: Text(history.records.isEmpty
                                            ? "Copy a video link and download it from the Shelf."
                                            : "The videos in this list were moved or deleted."))
                    .frame(maxHeight: .infinity)
            } else {
                List(shown) { row($0) }
            }
            Divider()
            HStack {
                Text("Only the file details are kept (up to \(VideoHistory.limit)). Removing from the list doesn’t delete the video.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear List…") { confirming = true }.disabled(history.records.isEmpty)
            }
            .padding(10)
        }
        .confirmationDialog("Clear the video list?", isPresented: $confirming) {
            Button("Clear", role: .destructive) { history.clear() }
        } message: { Text("The files stay where they are.") }
    }

    private func row(_ record: VideoRecord) -> some View {
        HStack(spacing: 10) {
            VideoThumbnail(file: record.file)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title).lineLimit(1).help(record.path)
                Text(record.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(copied == record.id ? "Copied" : "Copy") { if VideoClipboard.copy(record.file) { copied = record.id } }
            Button("Trim") { VideoWindowModel.shared.trimming = record.file }
            Menu {
                Button("Open") { NSWorkspace.shared.open(record.file) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([record.file]) }
                if AppModule.tray.isOn() { Button("Keep in Shelf") { TrayStore.shared.add([record.file]) } }
                Divider()
                Button("Remove from List") { history.remove(record) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                .help("More actions")
        }
        .padding(.vertical, 2)
        .onDrag { NSItemProvider(contentsOf: record.file) ?? NSItemProvider() }
    }
}

private struct VideoThumbnail: View {
    let file: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.08))
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "film").foregroundStyle(.secondary) }
        }
        .frame(width: 72, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: file) { image = await Thumbnail.load(at: file, maxPixels: 144) }
    }
}

// MARK: Trimming

private struct VideoTrimView: View {
    let file: URL
    let close: () -> Void

    @State private var player: AVPlayer
    @State private var range = TrimRange(duration: 0)
    @State private var frames: [NSImage] = []
    @State private var position: Double = 0
    @State private var loaded = false
    @State private var notice: String?
    @State private var observer: Any?
    /// Only the "Preview clip" preview stops at the marked end; the player controls play the entire video.
    @State private var previewing = false
    @ObservedObject private var exporter = VideoExporter.shared

    private var request: VideoExporter.Request { .init(source: file, range: range) }
    /// The trim already saved with the handles at their current positions.
    private var saved: URL? {
        if case .done(let done, let url) = exporter.state, done == request { url } else { nil }
    }
    private var failure: String? {
        if case .failed(let failed, let text) = exporter.state, failed.source == file { text } else { nil }
    }

    init(file: URL, close: @escaping () -> Void) {
        self.file = file
        self.close = close
        _player = State(initialValue: AVPlayer(url: file))
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button(action: close) { Label("Videos", systemImage: "chevron.left") }
                Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
            }
            PlayerSurface(player: player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            if range.duration > 0 {
                TrimTimeline(range: $range, frames: frames, position: position) { seek($0) }
                    .frame(height: 48)
                    .disabled(exporter.isRunning)
                HStack {
                    Text("\(TrimRange.label(range.start)) to \(TrimRange.label(range.end))")
                    Spacer()
                    Text("\(TrimRange.label(range.length)) clip").foregroundStyle(.secondary)
                }
                .font(.system(size: 12).monospacedDigit())
            } else if loaded {
                Text("macOS can’t play this format; it can’t be trimmed.").foregroundStyle(.orange)
            } else {
                ProgressView().controlSize(.small)
            }
            footer
        }
        .padding(12)
        .task { await load() }
        .onReceive(player.publisher(for: \.timeControlStatus)) { if $0 == .paused { previewing = false } }
        .onChange(of: range) { _, _ in notice = nil }
        .onDisappear {
            player.pause()
            if let observer { player.removeTimeObserver(observer) }
            observer = nil
        }
    }

    private var footer: some View {
        HStack {
            Button("Preview Clip") {
                seek(range.start)
                player.play()
                previewing = true
            }
            .disabled(range.duration == 0)
            if exporter.isRunning {
                ProgressView().controlSize(.small)
                Text("Saving the clip…").font(.callout).foregroundStyle(.secondary)
                Button("Cancel") { exporter.cancel() }
            } else if let saved {
                Label("Saved: \(saved.lastPathComponent)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).lineLimit(1).truncationMode(.middle)
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                if AppModule.tray.isOn() { Button("In Shelf") { TrayStore.shared.add([saved]) } }
            } else if let text = notice ?? failure {
                Text(text).font(.callout).foregroundStyle(.orange).lineLimit(2)
            } else if VideoTrimmer.ffmpeg == nil {
                Text(VideoTrimmer.Failure.noFFmpeg.localizedDescription).font(.callout).foregroundStyle(.orange)
            }
            Spacer()
            // Without trimming, "Copy" copies the file itself.
            Button(range.isWhole ? "Copy Video" : "Copy Clip") { save(copy: true) }
                .disabled(!range.isValid || (!range.isWhole && saved == nil && (exporter.isRunning || VideoTrimmer.ffmpeg == nil)))
            Button("Save Clip") { save(copy: false) }
                .buttonStyle(.borderedProminent)
                .disabled(exporter.isRunning || saved != nil || !range.isValid || range.isWhole || VideoTrimmer.ffmpeg == nil)
        }
    }

    private func load() async {
        let asset = AVURLAsset(url: file)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let seconds = playable ? (try? await asset.load(.duration).seconds) ?? 0 : 0
        loaded = true
        // Closed while loading: do not leave an observer that nobody will remove.
        guard !Task.isCancelled, seconds.isFinite, seconds > 0 else { return }
        range = TrimRange(duration: seconds)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { time in
            MainActor.assumeIsolated {
                position = time.seconds
                // Only near the end: an old timestamp (before seeking finishes) must not stop the preview.
                if previewing, time.seconds >= range.end, time.seconds < range.end + 0.5 {
                    previewing = false
                    player.pause()
                }
            }
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        let count = 10
        for i in 0..<count {
            guard !Task.isCancelled else { return }
            let time = CMTime(seconds: seconds * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            if let frame = try? await generator.image(at: time).image {
                frames.append(NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height)))
            }
        }
    }

    private func seek(_ t: Double) {
        position = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func save(copy: Bool) {
        // The saved clip (or full video) only needs to be placed on the clipboard.
        if copy, let ready = range.isWhole ? file : saved {
            notice = VideoClipboard.copy(ready) ? (range.isWhole ? String(localized: "Video copied.") : nil) : String(localized: "The file is no longer there.")
            return
        }
        player.pause()
        notice = nil
        exporter.export(file, range: range, copy: copy)
    }
}

/// AppKit `AVPlayerView`, with the usual controls.
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
}

/// Filmstrip with video frames and two handles: dim the excluded range.
private struct TrimTimeline: View {
    @Binding var range: TrimRange
    let frames: [NSImage]
    let position: Double
    let seek: (Double) -> Void

    private static let handle: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width - Self.handle * 2, 1)
            let x = { (t: Double) -> CGFloat in Self.handle + width * CGFloat(t / range.duration) }
            let time = { (p: CGFloat) -> Double in Double((p - Self.handle) / width) * range.duration }
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                        Image(nsImage: frame).resizable().scaledToFill()
                            .frame(width: width / 10, height: geo.size.height).clipped()
                    }
                }
                .frame(width: width, height: geo.size.height, alignment: .leading)
                .background(.white.opacity(0.08))
                .offset(x: Self.handle)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim"))
                    .onChanged { seek(min(max(time($0.location.x), 0), range.duration)) })
                Rectangle().fill(.black.opacity(0.65))
                    .frame(width: max(x(range.start) - Self.handle, 0), height: geo.size.height)
                    .offset(x: Self.handle).allowsHitTesting(false)
                Rectangle().fill(.black.opacity(0.65))
                    .frame(width: max(x(range.duration) - x(range.end), 0), height: geo.size.height)
                    .offset(x: x(range.end)).allowsHitTesting(false)
                Rectangle().strokeBorder(Color.yellow, lineWidth: 2)
                    .frame(width: max(x(range.end) - x(range.start), 0), height: geo.size.height)
                    .offset(x: x(range.start)).allowsHitTesting(false)
                Rectangle().fill(.white).frame(width: 2, height: geo.size.height)
                    .offset(x: x(min(max(position, 0), range.duration)) - 1).allowsHitTesting(false)
                grip("chevron.compact.left", height: geo.size.height, label: String(localized: "Clip start"), value: range.start) { delta in
                    range.setStart(range.start + delta)
                    seek(range.start)
                }
                .offset(x: x(range.start) - Self.handle)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged {
                    range.setStart(time($0.location.x + Self.handle / 2))
                    seek(range.start)
                })
                grip("chevron.compact.right", height: geo.size.height, label: String(localized: "Clip end"), value: range.end) { delta in
                    range.setEnd(range.end + delta)
                    seek(range.end)
                }
                .offset(x: x(range.end))
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged {
                    range.setEnd(time($0.location.x - Self.handle / 2))
                    seek(range.end)
                })
            }
            .coordinateSpace(name: "trim")
        }
    }

    /// Yellow handle; VoiceOver (or Accessibility) moves it in 1-second increments.
    private func grip(_ symbol: String, height: CGFloat, label: String, value: Double, step: @escaping (Double) -> Void) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(Color.yellow)
            .frame(width: Self.handle, height: height)
            .overlay(Image(systemName: symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(.black))
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(TrimRange.label(value))
            .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }
}
