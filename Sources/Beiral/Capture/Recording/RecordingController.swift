import AppKit
import AVFoundation
import Combine
import SwiftUI

/// Screen recording: options bar, countdown, on-screen elements, notch status, delivery, and recovery.
@MainActor
final class RecordingController: ObservableObject {
    static let shared = RecordingController()
    nonisolated static let activityID = "recording"

    enum Phase: Equatable { case idle, preparing, starting, recording, paused, saving }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var cameraOn = false
    private(set) var asGIF = false

    /// There is a recording to stop.
    var isActive: Bool { phase == .recording || phase == .paused }

    private var session: RecordingSession?
    private var target: RecordingTarget?
    private var cocoaRect = CGRect.zero
    private var timer: Timer?
    private var ticks = 0
    private var diskWarned = false
    private var awake: NSObjectProtocol?

    private var prepPanel: RecordingPrepPanel?
    private var border: AreaBorderWindow?
    private var overlay: InputOverlayWindow?
    private var camera: CameraWindow?
    private var studio: StudioEventRecorder?
    private var hidIcons = false
    /// Quit was requested while the recording was still starting.
    private var quitRequested = false
    /// Whether the last recording became a file.
    private var delivered = true
    /// The app in front when the options bar opened.
    private var previousApp: NSRunningApplication?

    private var d: UserDefaults { .standard }

    // MARK: Start

    /// Recording request: stops the current recording, closes the open options bar, or selects an area.
    func toggle(gif: Bool) {
        switch phase {
        case .recording, .paused: stop()
        case .preparing: closePrep()
        case .idle: CaptureCoordinator.shared.selectForRecording(gif: gif)
        case .starting, .saving: break
        }
    }

    /// After area selection: show the options bar or go straight to the countdown.
    func prepare(screen: NSScreen, rect: CGRect?, gif: Bool, returnTo: NSRunningApplication?) {
        guard phase == .idle else { return }
        previousApp = returnTo
        let area = rect.map { screen.cocoaRect(fromTopLeft: $0) } ?? screen.frame
        phase = .preparing
        if rect != nil { showBorder(area) }
        guard d.bool(forKey: Pref.recordPrepBar) else {
            Task { await start(screen: screen, rect: rect, gif: gif) }
            return
        }
        let panel = RecordingPrepPanel(screen: screen, area: area, preferGIF: gif,
                                       start: { [weak self] gif in Task { await self?.start(screen: screen, rect: rect, gif: gif) } },
                                       cancel: { [weak self] in self?.closePrep() })
        prepPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func closePrep() {
        guard phase == .preparing else { return }
        hidePrep()
        hideBorder()
        phase = .idle
        previousApp?.activate()
        previousApp = nil
    }

    private func hidePrep() {
        prepPanel?.orderOut(nil)
        prepPanel?.contentView = nil
        prepPanel = nil
    }

    private func start(screen: NSScreen, rect: CGRect?, gif: Bool) async {
        guard phase == .preparing else { return }
        phase = .starting
        quitRequested = false
        hidePrep()
        previousApp?.activate()
        previousApp = nil
        asGIF = gif
        var options = RecordingOptions.current(gif: gif, d)
        let root = RecordingFolder.root
        if let free = [DiskSpace.available(at: root), DiskSpace.available(at: CaptureFolders.save(d))].compactMap({ $0 }).min(),
           free < DiskSpace.minimumToStart {
            return abandon(String(localized: "Low disk space (\(DiskSpace.text(free)) free). Free up space to record."))
        }
        let fake = CaptureSource.isFake
        if options.microphone, !fake, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            options.microphone = false
            CaptureNotice.error(String(localized: "No microphone access: recording without it."))
        }

        let area = rect ?? CGRect(origin: .zero, size: screen.frame.size)
        target = RecordingTarget(screen: screen, rect: rect)
        cocoaRect = screen.cocoaRect(fromTopLeft: area)
        showOverlay(screen: screen, area: area, fake: fake)
        if d.bool(forKey: Pref.recordCamera) { await openCamera() }
        hidIcons = await DesktopIcons.shared.hideForCapture(d)
        // Each await above may have prompted for permission: do not start if quit was requested.
        guard !quitRequested else { return abandon(nil) }
        if d.bool(forKey: Pref.recordCountdown) {
            guard await CaptureCountdown.run(seconds: 3), !quitRequested else { return abandon(nil) }
        }
        // The icon overlay is rebuilt when switching Spaces or displays: the video follows the new windows.
        DesktopIcons.shared.onChange = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                await self.session?.include(self.includedWindows())
            }
        }

        let scale = screen.backingScaleFactor
        do {
            let folder = try RecordingFolder.create(.init(asGIF: gif, scale: Double(scale)), in: root)
            let session = RecordingSession(folder: folder) { [unowned self] url in
                if fake { return FakeRecorder(url: url, area: area.size, fps: options.fps) }
                return ScreenRecorder(url: url, target: RecordingTarget(screen: screen, rect: rect), options: options,
                                      include: includedWindows())
            }
            session.onFailure = { [weak self] error in
                CaptureNotice.error(String(localized: "The recording stopped: \(error.localizedDescription)"))
                self?.stop()
            }
            self.session = session
            try await session.start()
            // GIF does not use the video editor: do not record events for it.
            if !gif, d.bool(forKey: Pref.recordStudio) {
                studio = StudioEventRecorder(area: cocoaRect) { [weak session] in
                    session?.phase == .recording ? session?.elapsed : nil
                }
                studio?.start(monitors: !fake)
            }
        } catch {
            session?.folder.removeIfEmpty()
            session = nil
            return abandon(String(localized: "Couldn’t start recording: \(error.localizedDescription)"))
        }
        phase = .recording
        elapsed = 0
        ticks = 0
        diskWarned = false
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                                      reason: String(localized: "Screen recording"))
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        post()
    }

    /// Canceled or failed before recording.
    private func abandon(_ message: String?) {
        closeOverlays()
        phase = .idle
        if let message { CaptureNotice.error(message) }
    }

    // MARK: During recording

    private func tick() {
        guard let session, isActive else { return }
        elapsed = session.elapsed
        post()
        ticks += 1
        if ticks % 10 == 0 { checkDisk() } // every five seconds
    }

    private func checkDisk() {
        guard phase == .recording, let free = DiskSpace.available(at: RecordingFolder.root) else { return }
        switch DiskSpace.level(free) {
        case .critical:
            CaptureNotice.error(String(localized: "Disk almost full (\(DiskSpace.text(free))). Recording stopped and saved."))
            stop()
        case .low where !diskWarned:
            diskWarned = true
            CaptureNotice.error(String(localized: "Low disk space: \(DiskSpace.text(free)) free."))
        default: break
        }
    }

    func togglePause() {
        guard let session, isActive else { return }
        let pausing = phase == .recording
        phase = pausing ? .paused : .recording
        post()
        Task {
            do {
                if pausing {
                    try await session.pause()
                    if self.session === session, let studio { session.folder.save(studio.events) }
                } else {
                    try await session.resume()
                }
            } catch {
                if self.session === session, isActive { phase = .paused }
                CaptureNotice.error(String(localized: "Couldn’t resume: \(error.localizedDescription)"))
            }
            guard self.session === session, isActive else { return }
            elapsed = session.elapsed
            post()
        }
    }

    func restart() {
        guard let session, isActive else { return }
        phase = .recording
        // Reset first: if the recorder does not return, trashed content must not leave events behind.
        studio?.reset()
        session.folder.removeEvents()
        Task {
            do {
                try await session.restart()
                guard self.session === session, isActive else { return }
                studio?.reset()
                elapsed = 0
                CaptureNotice.info(String(localized: "Recording restarted. What there was went to the Trash."))
            } catch {
                if self.session === session, isActive { phase = .paused }
                CaptureNotice.error(String(localized: "Couldn’t restart: \(error.localizedDescription)"))
            }
            post()
        }
    }

    func toggleCamera() {
        guard isActive else { return }
        Task {
            if let camera {
                camera.shutdown()
                self.camera = nil
                cameraOn = false
            } else {
                await openCamera()
            }
            await session?.include(includedWindows())
        }
    }

    /// The folder being assembled and delivered.
    private var delivering: URL?
    private var recovering = false

    // MARK: End

    func stop() {
        Task { await finish() }
    }

    /// Stops, joins the segments, and delivers the result. Does nothing if called again while saving.
    private func finish() async {
        guard let session, isActive else { return }
        phase = .saving
        timer?.invalidate()
        timer = nil
        post()
        await session.stop()
        if let studio { session.folder.save(studio.events) }
        closeOverlays()
        endAwake()
        self.session = nil
        delivering = session.folder.url
        await deliver(session.folder)
        delivering = nil
        LiveActivityService.shared.remove(Self.activityID)
        elapsed = 0
        phase = .idle
    }

    /// Before quitting: save the current recording.
    /// `false` when a recording in progress produced no file.
    @discardableResult func finishBeforeQuit() async -> Bool {
        closePrep()
        quitRequested = true
        CaptureCountdown.cancel()
        // Without a session, nothing has been recorded yet: do not wait for a permission prompt that may be on screen.
        while phase == .starting, session != nil { try? await Task.sleep(for: .milliseconds(100)) }
        let recording = isActive || phase == .saving
        await finish()
        while phase == .saving { try? await Task.sleep(for: .milliseconds(100)) }
        return !recording || delivered
    }

    private func deliver(_ folder: RecordingFolder) async {
        let name = Self.baseName(pattern: d.string(forKey: Pref.captureNamePattern), date: folder.manifest.started,
                                 app: "Mac")
        let events = folder.events
        let result = await RecordingAssembly.assemble(folder, name: name, into: CaptureFolders.save(d))
        folder.removeIfEmpty()
        // Only for a complete video: missing a segment would make the timestamps incorrect.
        if let events, result.problem == nil, result.files.count == 1, !folder.manifest.asGIF {
            StudioEventStore.save(events, for: result.files[0])
        }
        if let problem = result.problem { CaptureNotice.error(problem) }
        delivered = !result.files.isEmpty
        guard !result.files.isEmpty else {
            if result.problem == nil { CaptureNotice.error(String(localized: "The recording produced no file.")) }
            return
        }
        for file in result.files {
            await CaptureCoordinator.shared.deliverVideo(file, scale: CGFloat(folder.manifest.scale),
                                                         asGIF: folder.manifest.asGIF)
        }
    }

    /// The capture name pattern, with the recording's factory name in place of the capture's (in either language).
    nonisolated static func baseName(pattern: String?, date: Date, app: String,
                                     language: AppLanguage = .current) -> String {
        let factory = [CaptureOutput.defaultPattern(.english), CaptureOutput.defaultPattern(.portuguese)]
        let recording = CaptureOutput.recordingPattern(language)
        let chosen = pattern.flatMap { factory.contains($0) ? nil : $0 } ?? recording
        return CaptureOutput.baseName(pattern: chosen, date: date, app: app, language: language, fallback: recording)
    }

    // MARK: Recovery

    /// On launch: unfinished recordings (app crash or power loss).
    func offerRecovery() async {
        // One prompt at a time: re-enabling the module midway must not deliver the same segments again.
        guard !recovering else { return }
        recovering = true
        defer { recovering = false }
        for folder in RecordingFolder.pending(in: RecordingFolder.root, excluding: session?.folder.url)
        where folder.url.standardizedFileURL != delivering?.standardizedFileURL {
            var seconds = 0.0
            var broken: [URL] = []
            var playable = 0
            for segment in folder.segments {
                if await RecordingAssembly.isPlayable(segment) {
                    playable += 1
                    seconds += await RecordingAssembly.duration(segment)
                } else {
                    broken.append(segment)
                }
            }
            guard playable > 0 else {
                // Nothing opens: send to the Trash without asking, but show a notice.
                Self.trash(folder.url)
                if !broken.isEmpty { CaptureNotice.error(String(localized: "Recording interrupted with nothing to recover: it went to the Trash.")) }
                continue
            }
            let alert = NSAlert()
            alert.messageText = String(localized: "There’s an interrupted recording")
            let when = folder.manifest.started.formatted(date: .abbreviated, time: .shortened)
            var info = String(localized: "It started on \(when). You can recover \(Self.clock(seconds)).")
            if !broken.isEmpty { info += String(localized: " The last segment was left incomplete and goes to the Trash.") }
            alert.informativeText = info
            alert.addButton(withTitle: String(localized: "Recover"))
            alert.addButton(withTitle: String(localized: "Discard"))
            alert.addButton(withTitle: String(localized: "Later"))
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                broken.forEach(Self.trash)
                await deliver(folder)
            case .alertSecondButtonReturn: Self.trash(folder.url)
            default: break // kept for now: ask again on the next launch
            }
        }
    }

    private static func trash(_ url: URL) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }

    // MARK: Notch

    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    nonisolated static func activity(phase: Phase, elapsed: TimeInterval, gif: Bool) -> LiveActivity {
        let paused = phase == .paused, saving = phase == .saving
        let title = saving ? (gif ? String(localized: "Creating the GIF") : String(localized: "Saving")) : paused ? String(localized: "paused.feminine", defaultValue: "Paused") : gif ? String(localized: "Recording GIF") : String(localized: "recording.inProgress", defaultValue: "Recording")
        return LiveActivity(id: activityID, kind: .recording,
                            symbol: saving ? "hourglass" : paused ? "pause.circle.fill" : "record.circle.fill",
                            tint: saving ? .white : paused ? .orange : .red, title: title,
                            detail: saving ? "…" : clock(elapsed), priority: 100)
    }

    private func post() {
        LiveActivityService.shared.post(Self.activity(phase: phase, elapsed: elapsed, gif: asGIF))
    }

    // MARK: On-screen elements

    private func showBorder(_ rect: CGRect) {
        border = AreaBorderWindow(cocoaRect: rect)
        border?.orderFrontRegardless()
    }

    private func hideBorder() {
        border?.orderOut(nil)
        border = nil
    }

    private func showOverlay(screen: NSScreen, area: CGRect, fake: Bool) {
        let clicks = d.bool(forKey: Pref.recordClicks)
        let keys = KeystrokeMode(rawValue: d.string(forKey: Pref.recordKeys) ?? "") ?? .off
        guard clicks || keys != .off else { return }
        let overlay = InputOverlayWindow(screen: screen, area: area)
        overlay.orderFrontRegardless()
        if !overlay.startListening(clicks: clicks, keys: fake ? .off : keys) {
            CaptureNotice.error(String(localized: "To show the keys, turn on Beiral in Privacy & Security > Input Monitoring."))
        }
        self.overlay = overlay
    }

    private func openCamera() async {
        let fake = CaptureSource.isFake
        if !fake, !(await AVCaptureDevice.requestAccess(for: .video)) {
            CaptureNotice.error(String(localized: "No camera access: turn on Beiral in Privacy & Security > Camera."))
            return
        }
        // Permission may have taken time: the recording ended, or another request already opened the camera.
        guard camera == nil, phase == .starting || isActive else { return }
        guard let camera = CameraWindow(near: cocoaRect, deviceID: d.string(forKey: Pref.recordCameraID) ?? "", fake: fake) else {
            CaptureNotice.error(String(localized: "Couldn’t find a camera."))
            return
        }
        camera.orderFrontRegardless()
        self.camera = camera
        cameraOn = true
    }

    /// Clicks, keystrokes, camera, and the desktop icon overlay appear in the video; the rest of Beiral is excluded.
    private func includedWindows() -> Set<CGWindowID> {
        let windows: [NSWindow] = [overlay, camera].compactMap { $0 } + DesktopIcons.shared.windows
        return Set(windows.filter { $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) })
    }

    private func closeOverlays() {
        studio?.stop()
        studio = nil
        hidePrep()
        hideBorder()
        overlay?.stopListening()
        overlay?.orderOut(nil)
        overlay = nil
        camera?.shutdown()
        camera = nil
        cameraOn = false
        DesktopIcons.shared.onChange = nil
        if hidIcons { DesktopIcons.shared.restoreAfterCapture() }
        hidIcons = false
    }

    private func endAwake() {
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
    }
}

/// Recording controls in the notch's Capture area.
struct RecordingControlsRow: View {
    @ObservedObject private var recording = RecordingController.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: recording.phase == .paused ? "pause.circle.fill" : "record.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(recording.phase == .paused ? .orange : .red)
            Text(recording.phase == .saving ? String(localized: "Saving…") : RecordingController.clock(recording.elapsed))
                .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                .fixedSize()
            Spacer(minLength: 8)
            if recording.isActive {
                button(recording.phase == .paused ? String(localized: "Resume") : String(localized: "Pause"),
                       recording.phase == .paused ? "play.fill" : "pause.fill") { recording.togglePause() }
                button(String(localized: "Restart"), "arrow.counterclockwise") { recording.restart() }
                button(String(localized: "Camera"), recording.cameraOn ? "video.fill" : "video.slash") { recording.toggleCamera() }
                button(String(localized: "Stop"), "stop.fill", tint: .red) { recording.stop() }
            }
        }
        .frame(height: 54)
        .padding(.horizontal, 12)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func button(_ title: String, _ symbol: String, tint: Color = .white.opacity(0.14),
                        _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).frame(height: 28)
                .background(tint, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}
