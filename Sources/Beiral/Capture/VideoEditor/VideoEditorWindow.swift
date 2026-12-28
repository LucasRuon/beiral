@preconcurrency import AVFoundation
import AVKit
import AppKit
import Combine
import SwiftUI

/// Video editing window: trim, split, remove segments, zoom, and export. The opened file is never modified.
@MainActor
final class VideoEditorWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [VideoEditorWindowController] = []

    let model: VideoEditorModel
    private let scale: CGFloat
    private let player: AVPlayer
    private let playerView = AVPlayerView()
    private var bottom: NSHostingView<VideoEditorTimeline>?
    private var actions: VideoEditorActions?
    private var playing = false
    private var skipping = false
    private var timeObserver: Any?
    private var watchers: Set<AnyCancellable> = []
    private var preview: Task<Void, Never>?
    private var export: Task<Void, Never>?

    static var openCount: Int { open.count }
    /// Edits have not yet been exported, or an export is in progress.
    static var pending: [ObjectIdentifier: VideoEditorModel.Pending] {
        Dictionary(uniqueKeysWithValues: open.compactMap { window in window.model.pending.map { (ObjectIdentifier(window.model), $0) } })
    }

    static func open(_ url: URL, scale: CGFloat = 2) {
        let path = url.standardizedFileURL
        if let existing = open.first(where: { $0.model.url.standardizedFileURL == path }) { return existing.present() }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return CaptureNotice.error(String(localized: "Couldn’t find \(url.lastPathComponent)."))
        }
        let controller = VideoEditorWindowController(url: url, scale: scale)
        open.append(controller)
        controller.present()
    }

    private func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private init(url: URL, scale: CGFloat) {
        model = VideoEditorModel(url: url, events: StudioEventStore.load(for: url))
        self.scale = scale
        player = AVPlayer(url: url)
        let visible = (NSScreen.underMouse() ?? NSScreen.screens[0]).visibleFrame
        let size = CGSize(width: min(1040, visible.width * 0.9), height: min(720, visible.height * 0.9))
        let window = VideoEditorWindow(contentRect: CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                                                           width: size.width, height: size.height),
                                       styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
                                       defer: false)
        window.title = url.lastPathComponent
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = CGSize(width: 860, height: 520)
        window.backgroundColor = NSColor(calibratedWhite: 0.1, alpha: 1)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        window.shortcut = { [weak self] code, flags in self?.handle(code, flags) ?? false }

        let actions = VideoEditorActions(
            playPause: { [weak self] in self?.playPause() },
            seek: { [weak self] in self?.seek($0) },
            saveVideo: { [weak self] in self?.saveVideo() },
            saveGIF: { [weak self] in self?.saveGIF() },
            saveFrame: { [weak self] in self?.saveFrame() },
            cancelExport: { [weak self] in self?.export?.cancel() })
        self.actions = actions

        playerView.player = player
        playerView.controlsStyle = .none // playback controls belong to the timeline, which knows the cuts
        player.actionAtItemEnd = .pause
        let top = NSHostingView(rootView: VideoEditorTopBar(model: model, actions: actions))
        let bottom = NSHostingView(rootView: VideoEditorTimeline(model: model, playing: false, actions: actions))
        self.bottom = bottom
        top.sizingOptions = [.intrinsicContentSize]
        bottom.sizingOptions = [.intrinsicContentSize]
        let container = NSView()
        for v in [top, playerView, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: container.topAnchor),
            top.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: top.bottomAnchor),
            playerView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: playerView.bottomAnchor),
            bottom.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        window.contentView = container

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.timeChanged(time.seconds) }
        }
        player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)
            .sink { [weak self] status in self?.setPlaying(status != .paused) }
            .store(in: &watchers)
        // The preview follows zoom changes (`$edit` notifies before changing: the delay handles this).
        model.$edit.map(\.zoom).removeDuplicates().dropFirst()
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refreshPreview() }
            .store(in: &watchers)
        Task { [weak self] in
            do {
                try await self?.model.load()
            } catch {
                CaptureNotice.error(String(localized: "Couldn’t open \(url.lastPathComponent) in the video editor."))
                self?.window?.close()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Playback

    private func setPlaying(_ now: Bool) {
        guard now != playing, let actions else { return }
        playing = now
        bottom?.rootView = VideoEditorTimeline(model: model, playing: now, actions: actions)
    }

    private func playPause() {
        guard model.loaded else { return }
        if player.timeControlStatus != .paused { return player.pause() }
        // When stopped at the end (or after the last segment), starts over.
        let last = model.timeline.keptRanges.last?.upperBound ?? model.duration
        if model.playhead >= last - 0.05 { seek(model.timeline.keptRanges.first?.lowerBound ?? 0) }
        player.play()
    }

    private func seek(_ time: Double) {
        let t = min(max(0, time), model.duration)
        model.playhead = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// During playback, skips content excluded from the final video.
    private func timeChanged(_ t: Double) {
        // Until a seek completes, time still refers to the position before it.
        guard player.rate != 0, !skipping else { return }
        model.playhead = min(t, model.duration)
        guard let target = model.timeline.skipTarget(from: t) else { return }
        if target >= model.duration - 0.02 {
            player.pause()
        } else {
            skipping = true
            model.playhead = target
            player.seek(to: CMTime(seconds: target, preferredTimescale: 60_000), toleranceBefore: .zero,
                        toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in self?.skipping = false }
            }
        }
    }

    private func refreshPreview() {
        preview?.cancel()
        let segments = model.zoom, events = model.events, url = model.url
        preview = Task { [weak self] in
            var composition: AVVideoComposition?
            if !segments.isEmpty {
                let asset = AVURLAsset(url: url)
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                    composition = try? await StudioRender.videoComposition(
                        for: asset, size: StudioRender.displaySize(natural: natural, transform: transform),
                        segments: segments, events: events)
                }
            }
            guard !Task.isCancelled, let self else { return }
            player.currentItem?.videoComposition = composition
            // When paused, the frame only changes after seeking again.
            if player.rate == 0 { seek(model.playhead) }
        }
    }

    // MARK: Keyboard

    private func handle(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        guard model.loaded, window?.attachedSheet == nil else { return false }
        if flags == .command {
            switch code {
            case 1: saveVideo() // ⌘S
            case 14: saveGIF() // ⌘E
            case 6: model.undo() // ⌘Z
            case 13: window?.performClose(nil) // ⌘W
            default: return false
            }
            return true
        }
        if flags == [.command, .shift], code == 6 { model.redo(); return true }
        guard flags.isEmpty, model.busy == nil else { return false }
        switch code {
        case 49: playPause()
        case 1: model.split() // S
        case 51, 117: model.selectedZoom != nil ? model.removeZoom() : model.toggleRemoved()
        case 34: model.trimStart(model.playhead) // I
        case 31: model.trimEnd(model.playhead) // O
        case 6: model.addZoom() // Z
        case 123: player.pause(); seek(model.playhead - 0.1)
        case 124: player.pause(); seek(model.playhead + 0.1)
        default: return false
        }
        return true
    }

    // MARK: Output

    /// A new name in the captures folder: the opened file is not overwritten.
    private func destination(_ ext: String) -> URL {
        let name = model.url.deletingPathExtension().lastPathComponent
        let mine = model.url.deletingLastPathComponent().standardizedFileURL == CaptureFolders.save().standardizedFileURL
        let folder = mine ? model.url.deletingLastPathComponent() : CaptureFolders.save()
        return TrayStore.freeURL(for: String(localized: "\(name) (edited).\(ext)"), in: folder)
    }

    private func run(_ label: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard model.loaded, model.busy == nil else { return }
        player.pause()
        model.busy = label
        export = Task { [weak self] in
            do {
                try await work()
            } catch is CancellationError {
                self?.model.say(String(localized: "Export canceled."))
            } catch {
                if Task.isCancelled {
                    self?.model.say(String(localized: "Export canceled."))
                } else {
                    self?.model.say(String(localized: "Couldn’t export."))
                    CaptureNotice.error(String(localized: "Export failed: \(error.localizedDescription)"))
                }
            }
            self?.model.busy = nil
        }
    }

    private func saveVideo() {
        run(String(localized: "Exporting the video…")) { [self] in
            let edit = model.edit, recipe = model.recipe, dest = destination("mp4")
            let saved = try await VideoExport.mp4(recipe, to: dest)
            model.markExported(edit)
            CaptureCoordinator.shared.exported(saved, scale: scale)
            model.say(String(localized: "Saved: \(saved.lastPathComponent)"))
        }
    }

    private func saveGIF() {
        run(String(localized: "Creating the GIF…")) { [self] in
            let edit = model.edit, recipe = model.recipe, dest = destination("gif")
            let fps = max(1, UserDefaults.standard.integer(forKey: Pref.recordGIFFPS))
            let saved = try await VideoExport.gif(recipe, fps: fps, to: dest)
            model.markExported(edit)
            CaptureCoordinator.shared.exported(saved, scale: scale)
            model.say(String(localized: "Saved: \(saved.lastPathComponent)"))
        }
    }

    /// Exports the frame as a capture, using the destination, format, and thumbnail options from Settings.
    private func saveFrame() {
        run(String(localized: "Saving the frame…")) { [self] in
            let image = try await VideoExport.frame(model.recipe, at: model.playhead)
            CaptureCoordinator.shared.deliver(image, scale: scale)
            model.say(String(localized: "Frame saved as a capture."))
        }
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.pending != nil else { return true }
        guard sender.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.messageText = model.busy != nil ? String(localized: "Cancel the export?") : String(localized: "Close without exporting?")
        alert.informativeText = model.busy != nil ? String(localized: "The file being created won’t be saved.")
            : String(localized: "The cuts and zooms are lost. The original video stays as it is.")
        alert.addButton(withTitle: String(localized: "Back to Editor")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: model.busy != nil ? String(localized: "Cancel and Close") : String(localized: "Discard"))
        // Without this, AppKit will not quit while the sheet is open, even on a signal from build.sh.
        alert.window.preventsApplicationTerminationWhenModal = false
        alert.beginSheetModal(for: sender) { response in
            if response == .alertSecondButtonReturn { sender.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        export?.cancel()
        preview?.cancel()
        watchers = []
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        Self.open.removeAll { $0 === self }
    }
}

/// Shortcuts work anywhere in the window, regardless of which control has focus.
private final class VideoEditorWindow: NSWindow {
    var shortcut: ((UInt16, NSEvent.ModifierFlags) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags.contains(.command), shortcut?(event.keyCode, flags) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           shortcut?(event.keyCode, event.modifierFlags.intersection([.shift])) == true { return }
        super.sendEvent(event)
    }
}
