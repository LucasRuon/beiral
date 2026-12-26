import AppKit
import ImageIO
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// Capture actions (buttons, menu, and shortcuts).
enum CaptureAction: String, CaseIterable, Identifiable {
    case area, window, fullscreen, previous, timer, allInOne, scroll, text, record, recordGIF, restore, clipboardImage, editor, desktopIcons
    case pinArea, pinImage, pinClipboard, togglePins, history
    var id: String { rawValue }

    var title: String {
        switch self {
        case .area: String(localized: "Area")
        case .window: String(localized: "Window")
        case .fullscreen: String(localized: "Screen")
        case .previous: String(localized: "Previous Area")
        case .timer: String(localized: "With Timer")
        case .allInOne: String(localized: "All-in-One")
        case .scroll: String(localized: "Scrolling")
        case .text: String(localized: "Copy Text")
        case .record: String(localized: "Record")
        case .recordGIF: String(localized: "Record GIF")
        case .restore: String(localized: "Reopen Last")
        case .clipboardImage: String(localized: "Copied Image")
        case .editor: String(localized: "Open in Editor…")
        case .desktopIcons: String(localized: "Desktop Icons")
        case .pinArea: String(localized: "Pin Area to Screen")
        case .pinImage: String(localized: "Pin Image…")
        case .pinClipboard: String(localized: "Pin Copied Image")
        case .togglePins: String(localized: "Show or Hide Pinned")
        case .history: String(localized: "Capture History…")
        }
    }

    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .fullscreen: "display"
        case .previous: "arrow.counterclockwise.circle"
        case .timer: "timer"
        case .allInOne: "square.grid.2x2"
        case .scroll: "arrow.up.and.down.text.horizontal"
        case .text: "text.viewfinder"
        case .record: "record.circle"
        case .recordGIF: "photo.stack"
        case .restore: "arrow.uturn.backward"
        case .clipboardImage: "doc.on.clipboard"
        case .editor: "pencil.and.outline"
        case .desktopIcons: "eye.slash"
        case .pinArea, .pinImage, .pinClipboard: "pin"
        case .togglePins: "pin.slash"
        case .history: "clock.arrow.circlepath"
        }
    }

    /// Only these take screenshots.
    var needsPermission: Bool {
        ![.restore, .clipboardImage, .editor, .desktopIcons, .pinImage, .pinClipboard, .togglePins, .history].contains(self)
    }

    /// The large buttons in the Capture area.
    var isShot: Bool { needsPermission && self != .pinArea }
}

/// Screen Recording permission: requested only on the first capture; macOS does not ask again afterward.
enum CapturePermission {
    enum Step: Equatable { case proceed, request, explain }

    static func step(granted: Bool, asked: Bool) -> Step {
        granted ? .proceed : asked ? .explain : .request
    }

    @MainActor static func ensure(_ d: UserDefaults = .standard) -> Bool {
        switch step(granted: CGPreflightScreenCaptureAccess(), asked: d.bool(forKey: Pref.screenAudioAsked)) {
        case .proceed: return true
        case .request:
            d.set(true, forKey: Pref.screenAudioAsked)
            return CGRequestScreenCaptureAccess()
        case .explain:
            let alert = NSAlert()
            alert.messageText = String(localized: "The Screen Recording permission is missing")
            alert.informativeText = String(localized: "Turn on Beiral in System Settings > Privacy & Security > Screen & System Audio Recording. macOS may ask you to relaunch the app.")
            alert.addButton(withTitle: String(localized: "Open System Settings"))
            alert.addButton(withTitle: String(localized: "Not Now"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(AppPermission.screenAudio.settingsURL) }
            return false
        }
    }
}

/// Connects selection, capture, and delivery.
@MainActor
final class CaptureCoordinator: ObservableObject {
    static let shared = CaptureCoordinator()

    private var busy = false
    private var lastItem: CaptureItem?
    /// A caller requesting a capture for itself (the editor) receives the image instead of normal delivery; `nil` if
    /// none.
    private var redirect: (((CGImage, CGFloat)?) -> Void)?
    /// The app in front when capture was requested (included in the filename).
    private var sourceApp = "Mac"
    /// Changes when a capture arrives: the Capture area reloads the list.
    @Published private(set) var revision = 0
    /// The link from the last text or QR code read, for opening from the Capture area.
    @Published private(set) var lastLink: URL?

    private var d: UserDefaults { .standard }

    private var lastArea: (displayID: CGDirectDisplayID, rect: CGRect)? {
        get {
            guard let id = d.object(forKey: Pref.captureLastDisplay) as? Int, let s = d.string(forKey: Pref.captureLastRect) else { return nil }
            return (CGDirectDisplayID(id), NSRectFromString(s))
        }
        set {
            d.set(newValue.map { Int($0.displayID) }, forKey: Pref.captureLastDisplay)
            d.set(newValue.map { NSStringFromRect($0.rect) }, forKey: Pref.captureLastRect)
        }
    }

    /// With the module off, show a message and do nothing.
    private var isOff: Bool {
        guard !AppModule.capture.isOn() else { return false }
        CaptureNotice.info(String(localized: "Capture is off (Settings > Modules)."))
        return true
    }

    func perform(_ action: CaptureAction) {
        if isOff { return }
        // Requesting again during the countdown cancels it.
        if CaptureCountdown.cancel() { return }
        // During a scrolling capture, any request finishes it: the content already stitched together is preserved.
        if let scrolling = ScrollingCaptureSession.current { return scrolling.finish() }
        // Not a capture: keep the notch open.
        if action == .togglePins { return PinWindow.toggleAll() }
        if action == .desktopIcons {
            DesktopIcons.shared.toggle()
            revision += 1
            CaptureNotice.info(DesktopIcons.shared.isHidden ? String(localized: "Desktop icons hidden") : String(localized: "Desktop icons are back"))
            return
        }
        AllInOneBar.close()
        NotchManager.current?.closeAll()
        switch action {
        case .desktopIcons, .togglePins: break
        case .pinArea: select(after: AfterCapture(pin: true))
        case .pinImage: chooseForPin()
        case .pinClipboard: pinClipboardImage()
        case .history: AppWindowController.showCaptureHistory()
        case .scroll: select(purpose: .scrolling)
        case .text: select(purpose: .text)
        case .record: RecordingController.shared.toggle(gif: false)
        case .recordGIF: RecordingController.shared.toggle(gif: true)
        case .restore: restoreLast()
        case .clipboardImage: openClipboardImage()
        case .editor: chooseForEditor()
        case .area: select()
        case .window: select(startInWindowMode: true)
        case .allInOne: select(purpose: .allInOne)
        case .fullscreen:
            // With only one screen, there is nothing to choose.
            if NSScreen.screens.count > 1 { select(pickScreen: true) } else { captureScreen() }
        case .timer: captureScreen(delay: max(1, d.integer(forKey: Pref.captureTimerSeconds)))
        case .previous: capturePrevious()
        }
    }

    /// An area capture that follows `after` instead of Settings (`beiral://` links).
    func captureArea(after: AfterCapture) {
        if isOff { return }
        if CaptureCountdown.cancel() { return }
        if let scrolling = ScrollingCaptureSession.current { return scrolling.finish() }
        AllInOneBar.close()
        NotchManager.current?.closeAll()
        select(after: after)
    }

    /// An area (or window) capture for the caller. Always calls `handler`, with `nil` if nothing was captured.
    func captureForEditor(_ handler: @escaping ((CGImage, CGFloat)?) -> Void) {
        if isOff { return handler(nil) }
        guard redirect == nil, !busy, ScrollingCaptureSession.current == nil else { return handler(nil) }
        redirect = handler
        select()
        // Without permission, capture never starts.
        if !busy { finishRedirect(nil) }
    }

    /// Chooses the area (or screen) for a recording.
    func selectForRecording(gif: Bool) {
        AllInOneBar.close()
        select(purpose: .record, recordGIF: gif)
    }

    private func finishRedirect(_ shot: (CGImage, CGFloat)?) {
        let handler = redirect
        redirect = nil
        handler?(shot)
    }

    // MARK: Fluxos

    private func run(_ work: @escaping () async throws -> Void) {
        guard !busy, CaptureSource.isFake || CapturePermission.ensure(d) else { return }
        busy = true
        sourceApp = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Mac"
        Task {
            defer { busy = false; finishRedirect(nil) }
            do { try await work() }
            catch { CaptureNotice.error(error.localizedDescription) }
        }
    }

    private func select(purpose: SelectionPurpose = .screenshot, startInWindowMode: Bool = false, pickScreen: Bool = false,
                        recordGIF: Bool = false, after: AfterCapture? = nil) {
        run { [self] in
            let freeze = d.bool(forKey: Pref.captureFreeze)
            let showCursor = purpose == .screenshot && d.bool(forKey: Pref.captureShowCursor)
            let sRGB = d.bool(forKey: Pref.captureSRGB)
            // Icons do not matter for text recognition; scrolling captures only the selected area.
            let hidIcons = purpose == .screenshot || purpose == .allInOne ? await DesktopIcons.shared.hideForCapture(d) : false
            defer { if hidIcons { DesktopIcons.shared.restoreAfterCapture() } }
            let source = try await CaptureSource.current(sRGB: sRGB)
            let cursor = freeze && showCursor ? CaptureCursor.current() : nil
            let windows = purpose.allowsWindowMode && !pickScreen ? source.windows() : []
            let snapshots = try await source.all(NSScreen.screens)
            let session = SelectionSession(snapshots: snapshots, windows: windows, purpose: purpose, startInWindowMode: startInWindowMode,
                                           freeze: freeze, initialSelection: purpose == .allInOne ? lastArea : nil, pickScreen: pickScreen)
            let front = NSWorkspace.shared.frontmostApplication
            let result = await session.run()
            // The picker activates Beiral to receive keyboard input: return focus to the previous foreground app.
            let other = front?.processIdentifier != ProcessInfo.processInfo.processIdentifier ? front : nil
            other?.activate()
            guard let result else { return }
            if purpose == .record {
                switch result {
                case let .area(snap, rect): RecordingController.shared.prepare(screen: snap.screen, rect: rect, gif: recordGIF, returnTo: other)
                case let .fullscreen(snap): RecordingController.shared.prepare(screen: snap.screen, rect: nil, gif: recordGIF, returnTo: other)
                case .window: break
                }
                return
            }

            func image(_ snap: ScreenSnapshot, _ rect: CGRect? = nil) async throws -> (CGImage, CGFloat) {
                let image = try await ScreenCapture.selectionImage(initial: snap.image, frame: snap.screen.cgFrame, freeze: freeze,
                                                                   rect: rect, cursor: cursor) { sourceRect in
                    try await Task.sleep(for: .milliseconds(80)) // the picker disappears before the screenshot
                    return try await source.screen(snap.screen, sourceRect, sourceRect == nil && showCursor)
                }
                return (image, freeze ? snap.scale : CGFloat(image.width) / (rect?.width ?? snap.screen.frame.width))
            }

            switch result {
            case let .area(snap, rect):
                if let id = snap.screen.displayID { lastArea = (id, rect) }
                if purpose == .scrolling { return scroll(screen: snap.screen, rect: rect) }
                let (cropped, scale) = try await image(snap, rect)
                if purpose == .allInOne {
                    AllInOneBar.show(screen: snap.screen, rect: rect, frozen: freeze ? snap.image : nil, returnTo: other) { [weak self] choice in
                        switch choice {
                        case let .deliver(after): self?.deliver(cropped, scale: scale, after: after)
                        case .text: self?.readText(cropped)
                        case .scroll: self?.scroll(screen: snap.screen, rect: rect)
                        }
                    }
                } else if purpose == .text {
                    await copyText(cropped)
                } else {
                    deliver(cropped, scale: scale, after: after)
                }
            case let .window(info, snap, transparent):
                if freeze && info.isPanel {
                    let (cropped, scale) = try await image(snap, info.visibleRect(on: snap.screen.cgFrame))
                    deliver(cropped, scale: scale, after: after)
                    return
                }
                var (shot, scale) = try await source.window(info.id, d.bool(forKey: Pref.captureWindowShadow))
                let style = WindowBackground(rawValue: d.string(forKey: Pref.captureWindowBackground) ?? "") ?? .transparent
                // ⇧ when clicking: omit the background.
                if !transparent {
                    shot = WindowBackdrop.compose(shot, scale: scale, style: style, padding: d.double(forKey: Pref.captureWindowPadding),
                                                  wallpaper: style == .wallpaper ? WindowBackdrop.wallpaper(for: snap.screen) : nil) ?? shot
                }
                deliver(shot, scale: scale, after: after)
            case let .fullscreen(snap):
                let (full, scale) = try await image(snap)
                deliver(full, scale: scale, after: after)
            }
        }
    }

    private func captureScreen(delay: Int = 0) {
        run { [self] in
            guard await CaptureCountdown.run(seconds: delay) else { return }
            let hidIcons = await DesktopIcons.shared.hideForCapture(d)
            defer { if hidIcons { DesktopIcons.shared.restoreAfterCapture() } }
            guard let screen = NSScreen.underMouse() else { throw CaptureError.displayNotFound }
            let source = try await CaptureSource.current(sRGB: d.bool(forKey: Pref.captureSRGB))
            let image = try await source.screen(screen, nil, d.bool(forKey: Pref.captureShowCursor))
            deliver(image, scale: CGFloat(image.width) / screen.frame.width)
        }
    }

    private func capturePrevious() {
        guard let last = lastArea, let screen = NSScreen.with(displayID: last.displayID) else {
            CaptureNotice.info(String(localized: "There’s no previous area yet: choose one."))
            select()
            return
        }
        let rect = last.rect.intersection(CGRect(origin: .zero, size: screen.frame.size))
        guard !rect.isEmpty else { return select() }
        run { [self] in
            let hidIcons = await DesktopIcons.shared.hideForCapture(d)
            defer { if hidIcons { DesktopIcons.shared.restoreAfterCapture() } }
            let source = try await CaptureSource.current(sRGB: d.bool(forKey: Pref.captureSRGB))
            let image = try await source.screen(screen, rect, false)
            deliver(image, scale: CGFloat(image.width) / rect.width)
        }
    }

    // MARK: Scrolling and text

    private func scroll(screen: NSScreen, rect: CGRect) {
        ScrollingCaptureSession(screen: screen, rect: rect, sRGB: d.bool(forKey: Pref.captureSRGB)) { [weak self] image, scale in
            self?.deliver(image, scale: scale)
        }.start()
    }

    /// Reads and copies text and QR codes from a capture.
    func readText(_ image: CGImage) {
        Task { await copyText(image) }
    }

    private func copyText(_ image: CGImage) async {
        let language = CaptureTextLanguage(rawValue: d.string(forKey: Pref.captureTextLanguage) ?? "") ?? .auto
        do {
            let result = try await TextRecognizer.recognize(image, language: language)
            let output = TextRecognizer.output(result, keepLineBreaks: d.bool(forKey: Pref.captureTextLineBreaks))
            guard !output.isEmpty else { return CaptureNotice.info(String(localized: "No text found in the area.")) }
            let sensitive = TextRecognizer.isSensitive(result, categories: SensitiveCategories.current(d))
            // With sensitive data protection off, the text enters history like any other copy.
            let protect = d.object(forKey: Pref.clipboardSensitive) as? Bool ?? true
            TextRecognizer.write(output, hidden: sensitive && protect, to: ClipboardHistory.defaultPasteboard)
            lastLink = TextRecognizer.link(in: output)
            if d.bool(forKey: Pref.captureSound) {
                (CaptureShutter(rawValue: d.string(forKey: Pref.captureShutter) ?? "") ?? .system).play()
            }
            CaptureNotice.info(TextRecognizer.notice(for: output, isCode: !result.codes.isEmpty, sensitive: sensitive))
        } catch {
            CaptureNotice.error(String(localized: "Couldn’t read the text: \(error.localizedDescription)"))
        }
    }

    // MARK: Delivery

    /// Saves, copies, stores on the Shelf, and shows the thumbnail according to `after` (or Settings).
    func deliver(_ raw: CGImage, scale rawScale: CGFloat, after: AfterCapture? = nil) {
        if redirect != nil { return finishRedirect((raw, rawScale)) }
        var (image, scale) = d.bool(forKey: Pref.captureOneX) ? CaptureOutput.oneX(raw, scale: rawScale) : (raw, rawScale)
        if d.bool(forKey: Pref.captureBorder) { image = CaptureOutput.bordered(image, scale: scale) }
        let after = after ?? .fromSettings(d)
        if d.bool(forKey: Pref.captureSound) {
            (CaptureShutter(rawValue: d.string(forKey: Pref.captureShutter) ?? "") ?? .system).play()
        }
        var name = CaptureOutput.baseName(pattern: d.string(forKey: Pref.captureNamePattern) ?? CaptureOutput.defaultPattern(), app: sourceApp)
        if after.save, d.bool(forKey: Pref.captureAskName) { name = askName(suggested: name) }
        let format = CaptureFormat(rawValue: d.string(forKey: Pref.captureFormat) ?? "") ?? .png
        let suffix = d.bool(forKey: Pref.captureRetinaSuffix)
        guard after.needsFile else {
            CaptureOutput.copy(image, scale: scale, fileURL: nil, to: ClipboardHistory.defaultPasteboard)
            CaptureNotice.info(after.summary)
            return
        }
        // Remove old temporary files even if the app has been running for weeks.
        CaptureFolders.cleanTemporary()
        var saved = after.save
        do {
            let url: URL
            do {
                url = try CaptureOutput.write(image, scale: scale, format: format, name: name, retinaSuffix: suffix,
                                              in: after.save ? CaptureFolders.save(d) : CaptureFolders.temporary)
            } catch {
                guard after.save else { throw error }
                // The selected folder cannot accept the file: keep the capture in the temporary folder to save from the thumbnail.
                saved = false
                url = try CaptureOutput.write(image, scale: scale, format: format, name: name, retinaSuffix: suffix,
                                              in: CaptureFolders.temporary)
                CaptureNotice.error(String(localized: "Couldn’t save to the folder: \(error.localizedDescription)"))
            }
            let item = CaptureItem(image: image, fileURL: url, scale: scale, isSaved: saved)
            lastItem = item
            CaptureRecents.add(url, d)
            revision += 1
            if after.copy {
                CaptureOutput.copy(image, scale: scale, fileURL: saved && d.bool(forKey: Pref.captureCopyFile) ? url : nil,
                                   to: ClipboardHistory.defaultPasteboard)
            }
            if after.tray && AppModule.tray.isOn() { TrayStore.shared.add([url]) }
            if after.pin { PinWindow.show(item) }
            if after.annotate {
                EditorWindowController.open(item)
            } else if after.quickAccess || !(after.copy || saved || after.tray || after.pin) {
                QuickAccess.shared.show(item)
            } else if saved == after.save, !after.pin {
                var done = after
                done.save = saved
                CaptureNotice.info(done.summary)
            }
        } catch {
            CaptureNotice.error(error.localizedDescription)
        }
    }

    private func askName(suggested: String) -> String {
        let alert = NSAlert()
        alert.messageText = String(localized: "Capture name")
        let field = NSTextField(string: suggested)
        field.frame = CGRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Use Default Name"))
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        let name = CaptureOutput.sanitized(field.stringValue)
        return response == .alertFirstButtonReturn && !name.isEmpty ? name : suggested
    }

    // MARK: Video and GIF

    /// How to handle a recording already saved in the folder: GIF, recents, copy, Shelf, and thumbnail.
    func deliverVideo(_ video: URL, scale: CGFloat, asGIF: Bool) async {
        var url = video
        let thumbnail = await RecordingThumbnail.make(for: video)
        // If the video is still in the recording folder, keep it as video: that is where it is offered for recovery.
        if asGIF, !video.path.hasPrefix(RecordingFolder.root.path + "/") {
            let gif = TrayStore.freeURL(for: video.deletingPathExtension().lastPathComponent + ".gif",
                                        in: video.deletingLastPathComponent())
            let fps = max(1, d.integer(forKey: Pref.recordGIFFPS)), width = max(100, d.integer(forKey: Pref.recordGIFWidth))
            let length = await RecordingAssembly.duration(video)
            if GIFExporter.frameCount(duration: length, fps: fps) > GIFExporter.maxFrames {
                CaptureNotice.error(String(localized: "Too long for GIF: the video was kept."))
            } else {
                do {
                    try await GIFExporter.export(video, to: gif, fps: fps, maxWidth: width)
                    try? FileManager.default.removeItem(at: video)
                    url = gif
                } catch {
                    try? FileManager.default.removeItem(at: gif)
                    CaptureNotice.error(String(localized: "Couldn’t create the GIF: the video was kept."))
                }
            }
        }
        let item = CaptureItem(image: thumbnail ?? CaptureItem.blank, fileURL: url, scale: scale, isSaved: true,
                               kind: CaptureItem.Kind(url))
        lastItem = item
        CaptureRecents.add(url, d)
        revision += 1
        if d.bool(forKey: Pref.recordCopy) { CaptureOutput.copyFile(url, to: ClipboardHistory.defaultPasteboard) }
        if d.bool(forKey: Pref.recordToTray) && AppModule.tray.isOn() { TrayStore.shared.add([url]) }
        if d.bool(forKey: Pref.captureQuickAccess) {
            QuickAccess.shared.show(item)
        } else {
            CaptureNotice.info(item.kind == .gif ? String(localized: "GIF saved") : String(localized: "Recording saved"))
        }
    }

    /// A video or GIF exported from the video editor: add to recents and follow recording settings, except conversion.
    func exported(_ url: URL, scale: CGFloat) {
        CaptureRecents.add(url, d)
        revision += 1
        if d.bool(forKey: Pref.recordCopy) { CaptureOutput.copyFile(url, to: ClipboardHistory.defaultPasteboard) }
        if d.bool(forKey: Pref.recordToTray) && AppModule.tray.isOn() { TrayStore.shared.add([url]) }
        Task {
            let thumbnail = await RecordingThumbnail.make(for: url)
            let item = CaptureItem(image: thumbnail ?? CaptureItem.blank, fileURL: url, scale: scale, isSaved: true,
                                   kind: CaptureItem.Kind(url))
            lastItem = item
            if d.bool(forKey: Pref.captureQuickAccess) {
                QuickAccess.shared.show(item)
            } else {
                CaptureNotice.info(item.kind == .gif ? String(localized: "GIF saved") : String(localized: "Video saved"))
            }
        }
    }

    // MARK: Reopening and opening images

    private func restoreLast() {
        if let item = lastItem, FileManager.default.fileExists(atPath: item.fileURL.path) {
            QuickAccess.shared.show(item)
        } else if let url = CaptureRecents.list(d).first {
            open(url, external: false)
        } else {
            CaptureNotice.info(String(localized: "No recent capture."))
        }
    }

    /// Recents changed elsewhere (the editor saved a file).
    func recentsChanged() { revision += 1 }

    /// "Open in Editor…": an image or project from disk.
    private func chooseForEditor() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .mpeg4Movie, .quickTimeMovie, .beiralProject] + ["meunotch", "printou"].map { UTType(filenameExtension: $0) }.compactMap { $0 }
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { edit(url) }
    }

    /// Opens in the editor: projects as projects; images bypass the thumbnail.
    func edit(_ url: URL, external: Bool = true) {
        if EditorProject.isProject(url) { return EditorWindowController.openProject(url) }
        switch CaptureItem.Kind(url) {
        case .video: return VideoEditorWindowController.open(url)
        case .gif: return open(url, external: external) // neither editor opens GIFs
        case .image: break
        }
        if let item = item(at: url, external: external) { EditorWindowController.open(item) }
    }

    private func item(at url: URL, external: Bool) -> CaptureItem? {
        guard let (image, scale) = CaptureOutput.read(CGImageSourceCreateWithURL(url as CFURL, nil)) else {
            CaptureNotice.error(String(localized: "Couldn’t open \(url.lastPathComponent)."))
            return nil
        }
        return CaptureItem(image: image, fileURL: url, scale: scale, isSaved: !CaptureFolders.isTemporary(url), isExternal: external)
    }

    /// An image from disk as a quick-access thumbnail (Finder's "Open With" and the recents list). A project opens
    /// directly in the editor.
    func open(_ url: URL, external: Bool = true) {
        if EditorProject.isProject(url) { return EditorWindowController.openProject(url) }
        let kind = CaptureItem.Kind(url)
        guard kind == .image else {
            Task {
                let thumbnail = await Thumbnail.load(at: url, maxPixels: 960)
                let image = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                QuickAccess.shared.show(CaptureItem(image: image ?? CaptureItem.blank, fileURL: url, scale: 2,
                                                    isSaved: true, isExternal: external, kind: kind))
            }
            return
        }
        if let item = item(at: url, external: external) { QuickAccess.shared.show(item) }
    }

    private func openClipboardImage() {
        if let item = clipboardItem() { QuickAccess.shared.show(item) }
    }

    /// The copied image in a temporary file; `nil` (with a notice) when none is available.
    private func clipboardItem() -> CaptureItem? {
        let pasteboard = ClipboardHistory.defaultPasteboard
        guard !ClipPasteboard.isHidden(pasteboard),
              let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
              let (image, scale) = CaptureOutput.read(CGImageSourceCreateWithData(data as CFData, nil)),
              let url = try? CaptureOutput.write(image, scale: scale, format: .png, name: String(localized: "Copied Image"), retinaSuffix: false,
                                                 in: CaptureFolders.temporary) else {
            CaptureNotice.info(String(localized: "There’s no image on the clipboard."))
            return nil
        }
        return CaptureItem(image: image, fileURL: url, scale: scale, isSaved: false)
    }

    // MARK: Pin

    private func pinClipboardImage() {
        if let item = clipboardItem() { PinWindow.show(item) }
    }

    private func chooseForPin() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Pin")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { panel.urls.forEach { pin($0, external: true) } }
    }

    /// An image from disk pinned on screen. `external`: a user file that is not a capture.
    func pin(_ url: URL, external: Bool = false) {
        if let item = item(at: url, external: external) { PinWindow.show(item) }
    }

    /// The most recent image in the history.
    func pinLast() {
        if let url = CaptureRecents.list(d).first(where: { CaptureItem.Kind($0) == .image }) {
            pin(url)
        } else {
            CaptureNotice.info(String(localized: "No recent capture."))
        }
    }
}

/// Brief capture notices in the closed notch.
@MainActor
enum CaptureNotice {
    static func info(_ text: String) { post(text, symbol: "camera.viewfinder", tint: .white) }
    static func error(_ text: String) {
        NSLog("Beiral Capture: \(text)")
        // During recording (priority 100), the notice takes precedence so its text can be read.
        post(text, symbol: "exclamationmark.triangle.fill", tint: .orange,
             priority: RecordingController.shared.phase == .idle ? 60 : 101)
    }

    private static func post(_ text: String, symbol: String, tint: Color, priority: Int = 60) {
        LiveActivityService.shared.post(LiveActivity(id: "capture", kind: .capture, symbol: symbol, tint: tint,
                                                     title: String(localized: "Capture"), detail: text, priority: priority), duration: 3)
    }
}
