import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notches: NotchManager!
    private var statusItem: NSStatusItem?
    private var badgeWatch: AnyCancellable?

    private var termSource: DispatchSourceSignal?
    private var updateWatch: AnyCancellable?
    private var recordingWatch: AnyCancellable?
    private var pinWatch: AnyCancellable?
    private var moduleWatch: AnyCancellable?
    private var pocketWatch: AnyCancellable?
    /// Terminated by a signal (build.sh): no prompts.
    private var terminatedBySignal = false
    /// What "Quit Without Saving" gave up: anything edited later is asked about again.
    static var discardedEdits: UnsavedWork?
    /// The app did not quit: "Quit Without Saving" does not apply to the next attempt.
    static func keepEdits() { discardedEdits = nil }

    /// `pkill` (used by build.sh) follows normal shutdown: saves pending data and cleans up partial video files.
    private func handleTermination() {
        // An empty handler rather than SIG_IGN: ignoring the signal would be inherited by child processes (yt-dlp,
        // terminal).
        signal(SIGTERM) { _ in }
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        s.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.terminatedBySignal = true
                // Run outside this queue: terminating here would defer shutdown (while saving a recording) and wait for tasks that
                // can only run after this block ends. Use `.common` to quit even while an alert is shown.
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            }
        }
        s.resume()
        termSource = s
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleTermination()
        // Before any writes: this is how we know the app has never run on this Mac.
        let firstRun = Bundle.main.bundleIdentifier.map {
            Preferences.isFirstRun(.standard, domain: $0, hasData: FileManager.default.fileExists(atPath: AgentPaths.support))
        } ?? false
        Preferences.registerDefaults()
        NowPlayingService.shared.start()
        AppVolumeService.shared.start()
        ClosedMusicService.shared.start()
        HUDService.shared.start()
        HUDMirror.shared.start()
        LiveActivityService.shared.start()
        EventCountdownService.shared.start()
        TimerService.shared.restoreRunning()
        PomodoroService.shared.restoreRunning()
        AgentStore.shared.start()
        MessagesStore.shared.start()
        VideoDownloader.shared.start()
        VideoExporter.shared.start()
        ClipboardHistory.shared.start()
        WorkspaceHotKeys.shared.onClipboard = {
            if UserDefaults.standard.bool(forKey: Pref.clipboardInNotch), NotchManager.current?.showClipboard() == true { return }
            ClipShelfController.shared.toggle()
        }
        LockScreenService.shared.start()
        PocketController.shared.start()
        TrayShortcut.shared.start()
        WorkspaceHotKeys.shared.onPocket = { PocketController.shared.toggle() }
        WorkspaceHotKeys.shared.onStack = { ClipStackController.shared.toggle() }
        WorkspaceHotKeys.shared.onCapture = { CaptureCoordinator.shared.perform($0) }
        WorkspaceHotKeys.shared.onTrayDoubleTap = {
            TrayIntake.add(from: ClipboardHistory.defaultPasteboard) {
                if $0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) }
            }
        }
        WorkspaceHotKeys.shared.onTrayLongPress = {
            TrayStore.shared.restoreLastRemoved()
            NotificationCenter.default.post(name: .beiralShowTray, object: nil)
        }
        CaptureFolders.cleanTemporary()
        // A recording left unfinished last time: offer recovery once the app is running.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            // With the module off, segments stay in place and are offered when it is enabled again.
            if AppModule.capture.isOn() { Task { await RecordingController.shared.offerRecovery() } }
        }
        notches = NotchManager()
        NotchManager.current = notches
        notches.rebuild()
        installStatusItem()
        installEditMenu()
        UpdateChecker.shared.start()
        ModuleService.shared.start()
        // Services menu and Shortcuts app: only after everything is initialized.
        NSApp.servicesProvider = ServicesProvider.shared
        NSUpdateDynamicServices()
        IntentBridge.isReady = true
        openLaunchScreen(firstRun: firstRun)
    }

    /// Tour on first launch; What's New once after an update.
    private func openLaunchScreen(firstRun: Bool) {
        let d = UserDefaults.standard
        let screen = LaunchScreen.pick(isFirstRun: firstRun, lastSeen: d.string(forKey: Pref.lastSeenVersion), current: AppVersion.current)
        d.set(AppVersion.current, forKey: Pref.lastSeenVersion)
        if d.bool(forKey: Rename.noticePending) {
            d.set(false, forKey: Rename.noticePending)
            return AppWindowController.showRenameNotice()
        }
        switch screen {
        case .tour: AppWindowController.showTour()
        case .news: AppWindowController.showNews()
        case .nothing: break
        }
    }

    /// What "Open With" sends to capture: images, videos, and projects. Everything else goes to the Shelf.
    nonisolated static func isForCapture(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        return ["beiral", "meunotch", "printou"].contains(ext) || type?.conforms(to: .image) == true || type?.conforms(to: .movie) == true
    }

    /// Finder's "Open With", the print dialog's PDF menu (images and videos become quick-access thumbnails; everything
    /// else goes to the Shelf), and `beiral://` links.
    func application(_ application: NSApplication, open urls: [URL]) {
        // When launching the app with a file, this arrives before factory defaults are registered.
        DispatchQueue.main.async {
            for url in urls {
                if !url.isFileURL { URLCommand.handle(url) }
            }
            let files = urls.filter(\.isFileURL)
            let images = AppModule.capture.isOn() ? files.filter(Self.isForCapture) : []
            images.forEach { CaptureCoordinator.shared.open($0) }
            let rest = files.filter { !images.contains($0) }
            guard !rest.isEmpty else { return }
            guard AppModule.tray.isOn() else {
                return CaptureNotice.info(String(localized: "The Shelf is off (Settings > Modules)."))
            }
            TrayStore.shared.add(rest, stack: rest.count > 1) {
                if $0 > 0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) }
            }
        }
    }

    /// Quitting from the menu with the editor open and unsaved changes requires confirmation.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !terminatedBySignal, !Self.confirmDiscardingEdits() { return .terminateCancel }
        // Recording: save before quitting.
        guard RecordingController.shared.phase != .idle else { return .terminateNow }
        Task {
            await RecordingController.shared.finishBeforeQuit()
            // An edit made while the recording was being saved has not been asked about.
            sender.reply(toApplicationShouldTerminate: terminatedBySignal || Self.confirmDiscardingEdits())
        }
        return .terminateLater
    }

    /// `true` when there are no unsaved changes, or the user chooses to discard them (now or before, if nothing was
    /// edited since).
    static func confirmDiscardingEdits(_ work: UnsavedWork? = nil,
                                       ask: @MainActor (UnsavedWork) -> Bool = { @MainActor in askToDiscard($0) }) -> Bool {
        let work = work ?? .current
        if work.isEmpty || discardedEdits.map(work.isCovered(by:)) == true { return true }
        discardedEdits = ask(work) ? work : nil
        return discardedEdits != nil
    }

    private static func askToDiscard(_ work: UnsavedWork) -> Bool {
        let images = !work.images.isEmpty, videos = !work.videos.isEmpty
        let alert = NSAlert()
        alert.messageText = images ? String(localized: "Some images have unsaved changes") : String(localized: "A video edit hasn’t been exported")
        alert.informativeText = images ? (videos ? String(localized: "If you quit now, the annotations are lost, and so is the video edit.")
                : String(localized: "If you quit now, the annotations are lost."))
            : String(localized: "If you quit now, the cuts and zooms are lost. The original video stays as it is.")
        alert.addButton(withTitle: String(localized: "Back to Editor"))
        alert.addButton(withTitle: String(localized: "Quit Without Saving"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClipboardHistory.shared.quit()
        AgentStore.shared.archiveAll()
        DelayedSaver.shared.flush()
    }

    /// A menu bar app shows no menu of its own, but without this, ⌘C, ⌘V, ⌘X, ⌘A, and ⌘Z never reach notch fields,
    /// Terminal, or the Prompter window.
    private func installEditMenu() {
        let edit = NSMenu(title: String(localized: "Edit"))
        edit.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem()
        item.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem())   // the first item is the app menu
        main.addItem(item)
        NSApp.mainMenu = main
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Beiral")
        let menu = NSMenu()
        let updateItem = menu.addItem(withTitle: "", action: #selector(openAbout), keyEquivalent: "")
        updateItem.target = self
        updateItem.isHidden = true
        updateWatch = UpdateChecker.shared.$state.sink { state in
            if case .available(let version) = state {
                updateItem.title = String(localized: "Version \(version) Available…")
                updateItem.isHidden = false
            } else if state != .checking {
                updateItem.isHidden = true
            }
        }
        menu.addItem(withTitle: String(localized: "Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: String(localized: "Permissions…"), action: #selector(openPermissions), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "What’s New…"), action: #selector(openNews), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let timerItem = NSMenuItem(title: "Timer", action: nil, keyEquivalent: "")
        timerItem.submenu = TimerMenu.make(target: self)
        menu.addItem(timerItem)
        let captureItem = NSMenuItem(title: String(localized: "Capture"), action: nil, keyEquivalent: "")
        let captureMenu = NSMenu()
        // Only while a recording is in progress.
        let pauseItem = captureMenu.addItem(withTitle: String(localized: "Pause Recording"), action: #selector(pauseRecording), keyEquivalent: "")
        let stopItem = captureMenu.addItem(withTitle: String(localized: "Stop Recording"), action: #selector(stopRecording), keyEquivalent: "")
        for entry in [pauseItem, stopItem] { entry.target = self }
        recordingWatch = RecordingController.shared.$phase.sink { phase in
            let active = phase == .recording || phase == .paused
            pauseItem.isHidden = !active
            stopItem.isHidden = !active
            pauseItem.title = phase == .paused ? String(localized: "Resume Recording") : String(localized: "Pause Recording")
        }
        for action in CaptureAction.allCases {
            let entry = captureMenu.addItem(withTitle: action.title, action: #selector(capture(_:)), keyEquivalent: "")
            entry.representedObject = action.rawValue
            entry.target = self
        }
        // Only with pinned images: this lets a locked image respond again.
        let unlockItem = ClosureMenuItem(String(localized: "Unlock Pinned Images")) { PinWindow.unlockAll() }
        let closePinsItem = ClosureMenuItem(String(localized: "Close Pinned Images")) { PinWindow.closeAll() }
        captureMenu.addItem(unlockItem)
        captureMenu.addItem(closePinsItem)
        pinWatch = PinWindow.board.$count.combineLatest(PinWindow.board.$locked).sink { count, locked in
            closePinsItem.isHidden = count == 0
            unlockItem.isHidden = !locked
        }
        captureItem.submenu = captureMenu
        menu.addItem(captureItem)
        // Disabled modules disappear from the menu.
        let clipboardItem = NSMenuItem(title: String(localized: "Clipboard"), action: nil, keyEquivalent: "")
        clipboardItem.submenu = LazyMenu { ModuleMenus.clipboard($0) }
        menu.addItem(clipboardItem)
        let trayItem = NSMenuItem(title: String(localized: "Shelf"), action: nil, keyEquivalent: "")
        trayItem.submenu = LazyMenu { ModuleMenus.tray($0) }
        menu.addItem(trayItem)
        moduleWatch = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () }.prepend(())
            .receive(on: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated {
                captureItem.isHidden = !AppModule.capture.isOn()
                clipboardItem.isHidden = !AppModule.clipboard.isOn()
                trayItem.isHidden = !AppModule.tray.isOn()
            } }
        menu.addItem(withTitle: String(localized: "Notes…"), action: #selector(openNotes), keyEquivalent: "").target = self
        menu.addItem(withTitle: "To-dos…", action: #selector(openTodos), keyEquivalent: "").target = self
        let pocketItem = menu.addItem(withTitle: String(localized: "Baskets"), action: nil, keyEquivalent: "")
        pocketItem.isHidden = true
        pocketWatch = PocketStore.shared.$pockets.sink { [weak self] pockets in
            self?.fillPocketMenu(pocketItem, pockets: AppModule.tray.isOn() ? pockets.filter { !$0.paths.isEmpty } : [])
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit Beiral"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
        item.isVisible = Preferences.showMenuBarIcon
        let prefs = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () }.prepend(())
        badgeWatch = TrayStore.shared.$items.combineLatest(prefs)
            .map { items, _ in AppModule.tray.isOn() && UserDefaults.standard.bool(forKey: Pref.trayMenuBadge) ? items.count : 0 }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] count in MainActor.assumeIsolated { self?.showTrayCount(count) } }
    }

    /// Open and minimized Baskets, ready to restore.
    private func fillPocketMenu(_ item: NSMenuItem, pockets: [PocketStore.Pocket]) {
        item.isHidden = pockets.isEmpty
        let sub = NSMenu()
        for p in pockets {
            let first = p.urls.first?.lastPathComponent ?? ""
            let rest = p.paths.count > 1 ? String(localized: " and \(p.paths.count - 1) more") : ""
            let entry = sub.addItem(withTitle: (first.count > 30 ? first.prefix(30) + "…" : first) + rest,
                                    action: #selector(showPocket(_:)), keyEquivalent: "")
            entry.representedObject = p.id
            entry.state = p.minimized ? .off : .on
            entry.target = self
        }
        sub.addItem(.separator())
        sub.addItem(withTitle: String(localized: "Show All"), action: #selector(showAllPockets), keyEquivalent: "").target = self
        sub.addItem(withTitle: String(localized: "Close All"), action: #selector(closeAllPockets), keyEquivalent: "").target = self
        item.submenu = sub
    }

    @objc func showPocket(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { PocketController.shared.show(id) }
    }
    @objc func showAllPockets() { PocketController.shared.showAll() }
    @objc func closeAllPockets() { PocketStore.shared.closeAll() }

    /// Blue badge next to the icon showing the number of files on the Shelf.
    private func showTrayCount(_ count: Int) {
        guard let button = statusItem?.button else { return }
        button.imagePosition = count > 0 ? .imageLeading : .imageOnly
        button.attributedTitle = NSAttributedString(string: count > 0 ? "\(count)" : "", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold),
            .foregroundColor: NSColor.systemBlue,
        ])
        button.toolTip = count > 0 ? String(localized: "Beiral: \(count) in the Shelf") : "Beiral"
    }

    @objc func capture(_ sender: NSMenuItem) {
        if let action = (sender.representedObject as? String).flatMap(CaptureAction.init(rawValue:)) {
            CaptureCoordinator.shared.perform(action)
        }
    }

    @objc func pauseRecording() { RecordingController.shared.togglePause() }
    @objc func stopRecording() { RecordingController.shared.stop() }

    @objc func startTimer(_ sender: NSMenuItem) { TimerService.shared.start(minutes: Double(sender.tag)) }
    @objc func startStopwatch() { TimerService.shared.startStopwatch() }
    @objc func stopTimers() { TimerService.shared.cancelAll() }

    /// Only for testing with BEIRAL_DEBUG: opens the menu without the mouse.
    func openStatusMenu() { statusItem?.button?.performClick(nil) }

    @objc func openSettings() { SettingsWindowController.shared.show() }
    @objc func openAbout() { SettingsWindowController.shared.show(page: .about) }
    @objc func openPermissions() { SettingsWindowController.shared.show(page: .permissions) }
    @objc func openNotes() { AppWindowController.showNotes() }
    @objc func openTodos() { AppWindowController.showTodos() }
    @objc func openNews() { AppWindowController.showNews() }

    func setMenuBarIconVisible(_ visible: Bool) { statusItem?.isVisible = visible }
}
