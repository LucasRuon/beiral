import AppKit
import SwiftUI
import Combine
import SwiftTerm

/// One notch window per selected display.
@MainActor
final class NotchWindowController {
    let model: NotchModel
    let panel: NotchPanel
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?

    private var hideWork: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    private var keyObserver: Any?

    init(screen: NSScreen) {
        let geometry = NotchGeometry(screen: screen)
        model = NotchModel(geometry: geometry)
        panel = NotchPanel(frame: geometry.windowFrame)
        let root = NotchRootView()
            .environmentObject(model)
            .environmentObject(NowPlayingService.shared)
        let host = NotchHostingView(rootView: root)
        host.sizingOptions = []
        // In edit mode, the window covers the entire screen.
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.orderFrontRegardless()
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endTyping() }
        }
        // The file picker closed: the mouse is far away and the notch must not collapse before sending.
        MessagesStore.shared.$choosingFile.dropFirst().filter { !$0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.holdAfterFilePanel() }
            .store(in: &cancellables)
        // A message can appear under a stationary mouse, without any movement event.
        LiveActivityService.shared.$visible.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.holdMessageUnderMouse() }
            .store(in: &cancellables)
        panel.isNotchOpen = { [weak self] in self?.model.isOpen == true }
        panel.onKeyDown = { [weak self] e in self?.keyDown(e) ?? false }
        model.onEditStarted = { [weak self] in
            // After the context menu closes: requesting the keyboard during it leaves focus in the frontmost app, which gets
            // Esc.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard let self, self.model.isEditingNook else { return }
                self.panel.makeKeyAndOrderFront(nil)
            }
        }
        model.onExitEditing = { [weak self] in self?.exitEditing() }
        // On the next cycle: resizing before the value changes would redraw the notch with the old value.
        model.$isEditingNook.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.editingChanged(on) }
            .store(in: &cancellables)
        model.onReply = { [weak self] in
            guard let self else { return }
            self.panel.makeKey()
            self.typing = true
        }
        // As with keyboard opening: stays until the mouse passes over it, a click outside, or the shortcut.
        model.onEditFinished = { [weak self] in
            guard let self, self.model.isOpen else { return }
            // Switching areas ends editing: the grace area keeps it open until the mouse leaves.
            self.heldByKeyboard = self.areaGrace == nil && !self.isOverOpenNotch(NSEvent.mouseLocation)
        }
        model.onAreaWillChange = { [weak self] in
            guard let self, self.model.openContains(NSEvent.mouseLocation) else { return }
            let old = self.model.geometry.rect(for: self.model.openSize)
            self.areaGrace = self.areaGrace.map { $0.union(old) } ?? old
        }
        panel.onLockShortcut = { [weak self] in self?.toggleLock() ?? false }
        model.onToggleLock = { [weak self] in _ = self?.toggleLock() }
        // The notification precedes the change: check next cycle, with the new value.
        model.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateVisibility() }
            .store(in: &cancellables)
    }

    /// The window grows for the editing gallery and returns to notch size after the gallery disappears.
    private func editingChanged(_ on: Bool) {
        if on {
            openWork?.cancel(); openWork = nil
            closeWork?.cancel(); closeWork = nil
            panel.setFrame(model.geometry.screen.frame, display: true)
            panel.ignoresMouseEvents = false
        } else {
            // When closed, the window passes clicks through: the next mouse movement decides otherwise.
            panel.ignoresMouseEvents = !(model.isOpen && isOverOpenNotch(NSEvent.mouseLocation))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, !self.model.isEditingNook else { return }
                self.panel.setFrame(self.model.geometry.windowFrame, display: true)
            }
        }
    }

    private func exitEditing() {
        guard model.isEditingNook else { return }
        model.isEditingNook = false
        guard !model.isLocked else { return }
        typing = false
        // A stationary mouse over the notch does not immediately reopen it.
        hoverBlocked = true
        close()
    }

    private func holdAfterFilePanel() {
        guard model.isOpen, model.workspace == .messages else { return }
        closeWork?.cancel(); closeWork = nil
        heldByKeyboard = !isOverOpenNotch(NSEvent.mouseLocation)
        panel.makeKey()
        // With the cursor still over the notch, the keyboard rule is insufficient: treat it as active typing.
        typing = true
        MessagesStore.shared.replyRequest = MessagesStore.shared.selectedChat
    }

    func takeKeyboard() {
        guard model.isOpen else { return }
        panel.makeKey()
    }

    /// A text field appeared in the open notch (renaming): take keyboard focus and stay open while typing.
    func beginTyping() {
        guard model.isOpen else { return }
        panel.makeKey()
        typing = true
    }

    private func holdMessageUnderMouse() {
        guard shown, !model.isOpen, model.closedActivity?.kind == .message,
              model.geometry.rect(for: model.closedSize).insetBy(dx: -6, dy: 0).contains(NSEvent.mouseLocation) else { return }
        // A click without mouse movement also belongs to the alert, not the app underneath.
        panel.ignoresMouseEvents = false
        LiveActivityService.shared.hold("message", by: self, true)
    }

    /// Opens the notch in Shelf (copied video link, file saved by Basket). `held`: explicitly requested with the mouse
    /// elsewhere; stays until the mouse passes over it or a click outside. When opened by the app, stays for a few
    /// seconds; otherwise, the first mouse movement would close it.
    func showTray(held: Bool) {
        // Do not open over a fullscreen app.
        guard !model.isFullscreen, AppModule.tray.isOn() else { return }
        openWork?.cancel(); openWork = nil
        // The mouse had already left: after canceling closure, collapse when the preview ends.
        let closing = closeWork != nil
        closeWork?.cancel(); closeWork = nil
        let wasOpen = model.isOpen
        model.open(showing: .tray)
        guard !isOverOpenNotch(NSEvent.mouseLocation) else { return }
        if held {
            previewWork?.cancel(); previewWork = nil
            model.isPreviewing = false
            previewReturn = nil
            heldByKeyboard = true
        } else if !wasOpen || closing || previewWork != nil {
            // End already scheduled: another arrival extends the deadline. A control being dragged has no deadline and gets
            // none.
            model.isPreviewing = true
            schedulePreviewEnd(after: 5)
        }
    }

    // MARK: Fullscreen

    /// The Terminal session is shared across displays: end it only when no other notch is open.
    private func endTerminalIfAsked() {
        guard TerminalSession.exists,
              !NSApp.windows.contains(where: { $0 !== panel && $0.isVisible && ($0 as? NotchPanel)?.isNotchOpen?() == true })
        else { return }
        TerminalSession.shared.notchClosed()
    }

    /// The window is on screen.
    private(set) var shown = true

    /// An app entered or left fullscreen on this display; entering also closes the open notch.
    func setFullscreen(_ on: Bool) {
        if on != model.isFullscreen {
            if on {
                openWork?.cancel(); closeWork?.cancel(); openWork = nil; closeWork = nil
                typing = false
                heldByKeyboard = false
                model.close()
                endTerminalIfAsked()
                model.hoveringClosed = false
                setHoverZone(nil)
                panel.ignoresMouseEvents = true
            }
            model.isFullscreen = on
            if on && model.isHidden { hideNow() }
        }
        updateVisibility()
    }

    /// In fullscreen, the window exists only while there is something allowed to display.
    private func updateVisibility() {
        guard model.isHidden else {
            hideWork?.cancel(); hideWork = nil
            if !shown { shown = true; panel.orderFrontRegardless() }
            return
        }
        guard shown, hideWork == nil else { return }
        // Let the activity collapse before removing the window.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWork = nil
            if self.model.isHidden { self.hideNow() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func hideNow() {
        hideWork?.cancel(); hideWork = nil
        shown = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
    }

    // MARK: Typing

    /// Typing started in a notch field: keep it open even with the mouse outside, until a click outside, Esc (except in
    /// Terminal, which uses the key), or focus moves to another window.
    private var typing = false
    /// Opened by keyboard with the mouse outside: only hovering over it, clicking outside, or the shortcut restores
    /// normal behavior.
    private var heldByKeyboard = false
    /// The notch's previous bounds with the mouse inside, before switching to a narrower area: it stays open there.
    private var areaGrace: NSRect?
    var isTyping: Bool { typing && panel.isKeyWindow && panel.textFocus != nil && Preferences.keepOpenTyping }

    /// After closing or dismissing with a swipe, a mouse still hovering does not reopen it.
    private var hoverBlocked = false

    // MARK: Lock

    /// ⌘L, the context menu, and the header padlock.
    @discardableResult
    func toggleLock() -> Bool {
        guard shown, model.isLocked || !model.isFullscreen else { return false }
        if model.isLocked {
            model.isLocked = false
            handleMouse(at: NSEvent.mouseLocation, dragging: false)
        } else {
            openWork?.cancel(); openWork = nil
            closeWork?.cancel(); closeWork = nil
            model.open()
            model.isLocked = true
        }
        return true
    }

    // MARK: Gestures

    /// The mouse is where a swipe applies to this notch.
    func takesSwipe(at p: NSPoint) -> Bool {
        guard shown else { return false }
        let g = model.geometry
        if model.isOpen { return model.openContains(p) }
        let atTop = p.y >= g.screen.frame.maxY - 2 && p.y <= g.screen.frame.maxY
        return g.rect(for: model.closedSize).insetBy(dx: -6, dy: 0).contains(p)
            || (atTop && abs(p.x - g.screen.frame.midX) < g.rect(for: model.closedSize).width / 2)
    }

    func swipe(_ swipe: Swipe, at p: NSPoint) {
        // No gestures over a permission request or the HUD.
        guard model.closedActivity?.kind != .agentApproval, !model.showsHUD else { return }
        let music = ClosedMusicService.shared
        let activities = LiveActivityService.shared
        let context = SwipeAction.Context(isOpen: model.isOpen, vertical: Preferences.gesturesVertical,
                                          horizontal: Preferences.gesturesHorizontal, invert: Preferences.gesturesInvert,
                                          hasDismissed: music.dismissed && music.recent || activities.hasDismissed,
                                          message: model.closedActivity?.kind == .message)
        switch SwipeAction.resolve(swipe, context) {
        case .open:
            openWork?.cancel(); openWork = nil
            hoverBlocked = false
            model.openFromClosed()
        case .close:
            guard !model.isLocked, !model.isEditingNook, !isTyping, !isRecording, !scrollsVertically(at: p) else { return }
            typing = false
            hoverBlocked = true
            close()
        case .dismiss:
            let shown = model.shownActivities
            let showedMusic = model.musicInSight
            if showedMusic { music.dismiss() }
            guard activities.dismiss(shown) || showedMusic else { return }
            openWork?.cancel(); openWork = nil
            hoverBlocked = true
            setHoverZone(nil)
            feedback()
        case .restore:
            if model.isOpen {
                // Only in the header (where the mouse lands on opening); in the content, downward movement scrolls.
                guard isOverHeader(p), !model.isLocked, !model.isEditingNook, !isTyping, !isRecording else { return }
                typing = false
                close()
            }
            music.restore()
            activities.restoreDismissed()
            openWork?.cancel(); openWork = nil
            hoverBlocked = true
            feedback()
        case .dismissMessage:
            activities.remove("message")
            openWork?.cancel(); openWork = nil
            hoverBlocked = true
            setHoverZone(nil)
            feedback()
        case .next:
            guard NowPlayingService.shared.track != nil else { return }
            NowPlayingService.shared.next()
            feedback()
        case .previous:
            guard NowPlayingService.shared.track != nil else { return }
            NowPlayingService.shared.previous()
            feedback()
        case nil: break
        }
    }

    private func feedback() {
        guard Preferences.hapticOnOpen else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func isOverHeader(_ p: NSPoint) -> Bool {
        p.y >= model.geometry.screen.frame.maxY - model.geometry.screenTopGap
            - max(model.geometry.notchSize.height, 30) * model.geometry.scale
    }

    /// Over a scrolling list (or Terminal), an upward swipe scrolls rather than closing.
    private func scrollsVertically(at p: NSPoint) -> Bool {
        guard let content = panel.contentView else { return false }
        // `hitTest` takes a point in superview coordinates; the content is flipped and would mirror Y.
        let inWindow = panel.convertPoint(fromScreen: p)
        var view = content.hitTest(content.superview?.convert(inWindow, from: nil) ?? inWindow)
        while let v = view {
            if v is TerminalView { return true }
            if let ruler = v as? DurationRulerView, !ruler.horizontalOnly { return true }
            if let s = v as? NSScrollView, let doc = s.documentView, doc.frame.height > s.contentView.bounds.height + 1 { return true }
            view = v.superview
        }
        return false
    }

    private func setHoverZone(_ zone: ClosedZone?) {
        if model.hoverZone != zone { model.hoverZone = zone }
        ClosedMusicService.shared.hold(self, zone != nil)
    }

    private func keyDown(_ e: NSEvent) -> Bool {
        if e.keyCode == 53, model.isEditingNook {
            exitEditing()
            return true
        }
        if panel.textFocus == nil, prompterKey(e) { return true }
        if panel.textFocus == nil, model.isOpen, model.workspace == .tray, AppModule.tray.isOn(), TrayKeyboard.handle(e) { return true }
        guard model.isOpen, let focus = panel.textFocus else { return false }
        if e.keyCode == 53, focus == .field {
            guard !panel.isComposing else { return false }
            typing = false
            close()
        } else {
            typing = true
            closeWork?.cancel(); closeWork = nil
            if Preferences.lockWhileTyping && !model.isLocked { model.isLocked = true }
        }
        return false
    }

    /// ⌘P, ⌘R, ⇧arrows, and ⌘1-3 while Prompter is reading in the notch.
    private func prompterKey(_ e: NSEvent) -> Bool {
        let p = PrompterService.shared
        guard model.isOpen, model.workspace == .widgets, !p.isEditing,
              // When disabled, the area shows another widget, but the saved selection remains Prompter.
              NookStore.shared.outside.contains(.prompter),
              UserDefaults.standard.string(forKey: Pref.widgetSelected) == WidgetKind.prompter.rawValue,
              let key = PrompterKey.from(keyCode: e.keyCode, characters: e.charactersIgnoringModifiers, flags: e.modifierFlags)
        else { return false }
        p.perform(key, inWindow: false)
        return true
    }

    func isOverOpenNotch(_ p: NSPoint) -> Bool { model.openContains(p) }

    private var demoWork: DispatchWorkItem?
    /// Opens and closes automatically to demonstrate the speed or menu just chosen in Settings.
    func demo() {
        guard shown, !model.isFullscreen else { return }
        demoWork?.cancel()
        let wasOpen = model.isOpen && demoWork == nil
        if wasOpen { return }
        close()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.heldByKeyboard = true
            self.model.open()
            let end = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.demoWork = nil
                if !self.isOverOpenNotch(NSEvent.mouseLocation) && !self.model.isLocked && !self.isTyping { self.close() }
            }
            self.demoWork = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6 * Preferences.animationSpeed.factor, execute: end)
        }
        demoWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Preferences.animationSpeed.factor, execute: work)
    }

    private var previewWork: DispatchWorkItem?
    /// The area before the preview, if the preview opened the notch. Retained until restored.
    private var previewReturn: Workspace?

    /// A size or appearance setting is changing: show it on the real notch. `held` while dragging the control; once
    /// released, the preview disappears automatically.
    func preview(_ target: NotchPreview, held: Bool) {
        sampleSides(target == .closedSides, held: held)
        guard shown, !model.isFullscreen, !model.isEditingNook, !isTyping, !isRecording else {
            if !held && model.isPreviewing { schedulePreviewEnd(after: 2) }
            return
        }
        previewWork?.cancel(); previewWork = nil
        demoWork?.cancel(); demoWork = nil
        guard let area = target.workspace(current: model.workspace, isOpen: model.isOpen) else { return endPreview() }
        openWork?.cancel(); openWork = nil
        closeWork?.cancel(); closeWork = nil
        if !model.isOpen {
            previewReturn = previewReturn ?? model.workspace
            model.isPreviewing = true
            model.workspace = area
            model.open(preferred: false)
        } else {
            if previewReturn == nil && !model.isPreviewing { previewReturn = model.workspace }
            model.isPreviewing = true
        }
        if model.workspace != area { model.workspace = area }
        guard !held else { return }
        schedulePreviewEnd(after: 2)
    }

    private var sampleWork: DispatchWorkItem?

    /// Before any preview condition: releasing the control always schedules the sample to end.
    private func sampleSides(_ on: Bool, held: Bool) {
        sampleWork?.cancel(); sampleWork = nil
        if model.closedSample != on { withAnimation(NotchModel.openAnimation) { model.closedSample = on } }
        guard on, !held else { return }
        let work = DispatchWorkItem { [weak self] in withAnimation(NotchModel.openAnimation) { self?.model.closedSample = false } }
        sampleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func schedulePreviewEnd(after seconds: Double) {
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endPreview() }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func endPreview() {
        previewWork?.cancel(); previewWork = nil
        guard model.isPreviewing else { return }
        model.isPreviewing = false
        let back = previewReturn
        // In use, locked with ⌘L, or hovered: stay open in the current area.
        guard model.isOpen, !model.isLocked, !isTyping, !isRecording, !heldByKeyboard, !model.isEditingNook,
              !DurationRulerView.isDragging, !isOverOpenNotch(NSEvent.mouseLocation) else { previewReturn = nil; return }
        close()
        // Another preview before restoration still needs the original area, not the one currently shown.
        previewReturn = back
        // After collapsing: switching now would change the content mid-animation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.model.isPreviewing else { return }
            self.previewReturn = nil
            if let back, !self.model.isOpen { self.model.workspace = back }
        }
    }

    /// Click outside the notch or focus another window: restore mouse-based behavior.
    func endTyping() {
        guard typing || heldByKeyboard || areaGrace != nil || model.isEditingNook else { return }
        areaGrace = nil
        model.isEditingNook = false
        typing = false
        heldByKeyboard = false
        handleMouse(at: NSEvent.mouseLocation, dragging: false)
    }

    /// ⌃⌘number shortcut: opens the requested area; repeating it in the already open area closes it.
    func toggle(_ workspace: Workspace) {
        guard shown, !model.isFullscreen else { return }
        openWork?.cancel(); openWork = nil
        if model.isOpen && model.workspace == workspace {
            typing = false
            heldByKeyboard = false
            close()
            return
        }
        closeWork?.cancel(); closeWork = nil
        heldByKeyboard = !isOverOpenNotch(NSEvent.mouseLocation)
        model.workspace = workspace
        if !model.isOpen {
            model.open(preferred: false)
            // Normal opening restores the area from before a detour; here, use the requested area.
            model.workspace = workspace
        }
    }

    private func close() {
        closeWork?.cancel(); closeWork = nil
        previewWork?.cancel(); previewWork = nil
        previewReturn = nil
        if model.isPreviewing { model.isPreviewing = false }
        heldByKeyboard = false
        areaGrace = nil
        setHoverZone(nil)
        model.close()
        endTerminalIfAsked()
        // After closing, the panel passes clicks through again.
        panel.ignoresMouseEvents = true
        guard panel.isKeyWindow else { return }
        // Return keyboard focus to the frontmost app: a closed panel has nowhere to type.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.model.isOpen, self.panel.isKeyWindow else { return }
            self.panel.orderOut(nil)
            if self.shown { self.panel.orderFrontRegardless() }
        }
    }

    func move(to geometry: NotchGeometry) {
        model.geometry = geometry
        let frame = model.isEditingNook ? geometry.screen.frame : geometry.windowFrame
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        model.objectWillChange.send()
    }

    func tearDown() {
        // Removing the window does not always notify the view that was recording.
        if model.isOpen { VoiceRecorder.shared.abandon() }
        ClosedMusicService.shared.hold(self, false)
        LiveActivityService.shared.hold("message", by: self, false)
        model.close()
        if let o = keyObserver { NotificationCenter.default.removeObserver(o); keyObserver = nil }
        cancellables.removeAll()
        openWork?.cancel(); closeWork?.cancel(); hideWork?.cancel()
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    /// The deepest the closed notch reaches below its top inset: the tallest card plus the summary under it.
    nonisolated static func closedDepth(notchHeight: CGFloat) -> CGFloat {
        notchHeight + ActivityLayout.approvalExtraHeight + ActivityLayout.peekHeight
    }

    /// Too low, or off the window, for the closed notch or its bubble. The screen's top edge counts as near.
    nonisolated static func isAway(_ point: NSPoint, window: NSRect, screenTop: CGFloat, depth: CGFloat) -> Bool {
        point.y < screenTop - depth || point.y > screenTop || point.x < window.minX || point.x > window.maxX
    }

    /// Called on every mouse movement (global coordinates).
    func handleMouse(at point: NSPoint, dragging: Bool) {
        guard shown else { return }
        let g = model.geometry
        // Every mouse movement on the Mac lands here: far from the closed notch nothing below can match, so skip
        // measuring the notch and the bubble.
        let depth = g.screenTopGap + Self.closedDepth(notchHeight: g.notchSize.height) * g.scale
        if !dragging, !model.isOpen, Self.isAway(point, window: panel.frame, screenTop: g.screen.frame.maxY, depth: depth) {
            panel.ignoresMouseEvents = true
            hoverBlocked = false
            setHoverZone(nil)
            LiveActivityService.shared.hold("message", by: self, false)
            if model.hoveringClosed { model.hoveringClosed = false }
            openWork?.cancel(); openWork = nil
            return
        }
        // The hot zone reaches the top of the screen and extends slightly past the closed notch's sides.
        let shapeRect = g.rect(for: model.closedSize).insetBy(dx: -6, dy: 0)
        let closedRect = model.bubbleRect.map { shapeRect.union($0) } ?? shapeRect
        if model.isOpen { setHoverZone(nil) }

        switch model.state {
        case .closed:
            // The upper bound prevents a mouse on a display stacked above from counting as this display's top edge.
            let atTop = point.y >= g.screen.frame.maxY - 2 && point.y <= g.screen.frame.maxY
            let inside = closedRect.contains(point) || (atTop && abs(point.x - g.screen.frame.midX) < shapeRect.width / 2)
            panel.ignoresMouseEvents = !inside
            if !inside { hoverBlocked = false }
            // Hovering over a music or activity tab shows information; the center cutout still opens the notch.
            var zone: ClosedZone?
            // The second bubble sits on the right, outside the tabs: normal opening behavior applies, and it stays in place.
            let onBubble = model.bubbleRect?.contains(point) ?? false
            // Timers have buttons in the tab: they work even when the hover summary is disabled.
            let hasControls = model.closedActivity.map { ActivityControls.isRunning($0) != nil || $0.kind == .message || $0.kind == .recording || $0.kind == .trayFiles && Preferences.trayBesideStyle == .thumbnails } ?? false
            // The Shelf icon and count are clickable: without reserving the tabs, hovering would open the notch before a
            // click.
            let countsTray = model.closedActivity?.kind == .trayFiles && Preferences.trayBesideStyle == .count
            if inside && !onBubble && !dragging && (Preferences.hoverPeek || hasControls || countsTray) && !model.showsHUD && (model.closedActivity != nil || model.showsClosedMusic)
                && !(model.closedActivity.map { ActivityLayout.isCard($0, style: Preferences.closedStyle) } ?? false) {
                let z = ClosedZone.at(point, midX: g.screen.frame.midX, top: g.screen.frame.maxY - g.screenTopGap,
                                      notch: g.notchSize.width * g.scale, strip: model.stripSize.height * g.scale)
                // Without the summary, only the button tab responds; the other still opens the notch.
                if Preferences.hoverPeek || countsTray ? z != .center : z == .trailing { zone = z }
            }
            setHoverZone(hoverBlocked ? nil : zone)
            // Hovering over the message keeps it waiting for you.
            LiveActivityService.shared.hold("message", by: self, inside && model.closedActivity?.kind == .message)
            let hovering = inside && zone == nil
            if model.hoveringClosed != hovering { model.hoveringClosed = hovering }
            // With a button card open (timer, meeting, request), hovering does not open the notch, allowing time to click
            // Stop/Repeat.
            let cardShowing = model.closedActivity.map {
                [.timerDone, .eventNow, .agentApproval].contains($0.kind) || ActivityLayout.isCard($0, style: Preferences.closedStyle)
            } ?? false
            // In fullscreen, the top edge belongs to the frontmost app: only clicking the activity opens the notch. Dragging
            // with the suppression key held, or from an ignored app, leaves the notch unchanged.
            if inside && !model.isFullscreen && !TrayShortcut.isDragging && !(dragging && PocketController.dragHasContent && DragRules.suppressesDrag())
                && ((Preferences.openOnHover && !cardShowing && zone == nil && !hoverBlocked) || dragging) {
                scheduleOpen(forDrag: dragging)
            } else {
                openWork?.cancel(); openWork = nil
            }
        case .open:
            LiveActivityService.shared.hold("message", by: self, false)
            // The window is larger than the notch: clicks in the transparent margin go to the app underneath.
            let over = model.openContains(point, margin: CGSize(width: 12, height: 14))
            panel.ignoresMouseEvents = !over && !DurationRulerView.isDragging && !model.isEditingNook
            if over || areaGrace?.contains(point) != true { areaGrace = nil }
            if over {
                closeWork?.cancel(); closeWork = nil
                heldByKeyboard = false
            } else if areaGrace != nil {
                closeWork?.cancel(); closeWork = nil
            } else if !DurationRulerView.isDragging && !isTyping && !isRecording && !heldByKeyboard && !model.isEditingNook && !model.isLocked && !model.isPreviewing {
                scheduleClose()
            }
        }
    }

    private func scheduleOpen(forDrag: Bool) {
        guard openWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.openWork = nil
            // Dragging files to the notch opens Shelf directly. Dragged files always go to Shelf: opening the conversation
            // would attach them for the sender.
            if forDrag, AppModule.tray.isOn(), UserDefaults.standard.bool(forKey: Pref.trayOpenOnDrag), PocketController.dragHasContent {
                self.model.open(showing: .tray)
            } else {
                self.model.openFromClosed(onBubble: self.model.bubbleRect?.contains(NSEvent.mouseLocation) == true)
            }
        }
        openWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Preferences.openDelay, execute: work)
    }

    /// Recording a voice note here: moving the mouse outside does not close the notch.
    private var isRecording: Bool {
        model.workspace == .messages && (VoiceRecorder.shared.holdsNotch || MessagesStore.shared.choosingFile)
    }

    private func scheduleClose() {
        guard closeWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.closeWork = nil
            if !DurationRulerView.isDragging && !self.isTyping && !self.isRecording && !self.model.isEditingNook && !self.model.isLocked && !self.model.isPreviewing { self.close() }
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Preferences.closeDelay, execute: work)
    }
}

/// Creates and recreates notches as displays connect or disconnect, and forwards mouse input to them.
@MainActor
final class NotchManager {
    private(set) var controllers: [NotchWindowController] = []
    private var monitors: [Any] = []

    init() {
        WorkspaceHotKeys.shared.onPress = { [weak self] ws in self?.toggle(ws) }
        WorkspaceHotKeys.shared.start()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildIfDisplaysChanged() }
        }
        // Only one opens: the notch on the mouse's display, or the first if that display has none.
        NotificationCenter.default.addObserver(forName: .beiralShowTray, object: nil, queue: .main) { [weak self] note in
            let held = note.userInfo?["held"] as? Bool == true
            MainActor.assumeIsolated { self?.controllerAtMouse?.showTray(held: held) }
        }
        FullscreenMonitor.shared.onChange = { [weak self] in self?.applyFullscreen() }
        FullscreenMonitor.shared.start()
        // Basket baseline: without this, the first drag after launching the app would count as stale.
        PocketController.dragEnded()
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .leftMouseDown, .rightMouseDown, .scrollWheel]
        func handle(_ e: NSEvent, inApp: Bool) {
            if e.type == .scrollWheel { scrolled(e); return }
            if e.type == .leftMouseDown || e.type == .rightMouseDown {
                // A click here always starts a new drag (a drag from this app may not report its end).
                if inApp { PocketController.dragEnded() }
                PocketController.draggingFromPocket = false
                TrayShortcut.isDragging = false
                DragRules.mouseDown()
                TrayStore.isDraggingOut = false
                // During editing, the entire window belongs to the notch: the gallery handles background clicks.
                for c in controllers where !inApp || e.window !== c.panel
                    || (!c.isOverOpenNotch(NSEvent.mouseLocation) && !c.model.isEditingNook) { c.endTyping() }
                return
            }
            // Releasing the button ends the drag: anything left on the drag pasteboard becomes stale.
            if e.type == .leftMouseUp {
                let afterDrag = PocketController.dragHasContent
                PocketController.dragEnded()
                TrayShortcut.isDragging = false
                PocketController.shared.mouseReleased(afterDrag: afterDrag)
                return
            }
            mouseMoved(dragging: e.type == .leftMouseDragged)
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { e in
            MainActor.assumeIsolated { handle(e, inApp: false) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { e in
            MainActor.assumeIsolated { handle(e, inApp: true) }
            return e
        }) { monitors.append(l) }
    }

    private var lastConfig = ""
    private var swipes = SwipeRecognizer()

    private func scrolled(_ e: NSEvent) {
        // Trackpad and Magic Mouse only; a regular scroll wheel does not trigger gestures.
        guard e.hasPreciseScrollingDeltas else { return }
        let p = NSEvent.mouseLocation
        // Do not even accumulate outside the notch: this monitor sees all scrolling on the Mac.
        guard let c = controllers.first(where: { $0.takesSwipe(at: p) }) else { return }
        if let s = swipes.feed(dx: e.scrollingDeltaX, dy: e.scrollingDeltaY, inverted: e.isDirectionInvertedFromDevice,
                               began: e.phase.contains(.began), ended: e.phase.contains(.ended) || e.phase.contains(.cancelled),
                               momentum: !e.momentumPhase.isEmpty, at: e.timestamp) {
            c.swipe(s, at: p)
        }
    }

    /// The notch on the mouse's display or, if it has none, the first one outside fullscreen.
    private var controllerAtMouse: NotchWindowController? {
        let screens = NSScreen.screens.map(\.frame)
        let here = ScreenPick.index(of: NSEvent.mouseLocation, in: screens)
        return controllers.first { ScreenPick.index(of: CGPoint(x: $0.panel.frame.midX, y: $0.panel.frame.midY), in: screens) == here }
            ?? controllers.first { !$0.model.isFullscreen }
    }

    func demo() { controllerAtMouse?.demo() }

    /// The notch previewing a setting as it changes. During a drag, it stays the same even if the mouse changes
    /// displays.
    func preview(_ target: NotchPreview, held: Bool = false) {
        let c = controllers.first { $0.model.isPreviewing || $0.model.closedSample } ?? controllers.first { $0.model.isOpen } ?? controllerAtMouse
        c?.preview(target, held: held)
    }

    /// Maximum open notch width on its current display.
    var maxOpenWidth: CGFloat? { controllers.map(\.model.geometry.maxOpenWidth).max() }
    /// The current Home width, whether explicitly selected or not.
    var nookWidth: CGFloat? { controllers.first?.model.openWidth(for: .nook) }

    /// ⌃⌘6 with "open in notch": the widget in the Home row or Widgets area, enabling it if needed. `false` when there
    /// is nowhere to open (fullscreen): use the Clipboard panel instead.
    func showClipboard() -> Bool {
        guard let c = controllers.first(where: { $0.model.isOpen }) ?? controllerAtMouse, c.shown, !c.model.isFullscreen else { return false }
        let d = UserDefaults.standard
        if !d.bool(forKey: WidgetKind.clipboard.prefKey) { d.set(true, forKey: WidgetKind.clipboard.prefKey) }
        if NookStore.shared.visible.contains(.clipboard) { c.toggle(.nook); return true }
        // Only close if history is already visible; if another widget is open, switch to history.
        let other = d.string(forKey: Pref.widgetSelected) != WidgetKind.clipboard.rawValue
        d.set(WidgetKind.clipboard.rawValue, forKey: Pref.widgetSelected)
        if !(other && c.model.isOpen && c.model.workspace == .widgets) { c.toggle(.widgets) }
        return true
    }

    /// Keyboard focus goes to the clicked notch without keeping it open (Shelf shortcuts).
    func takeKeyboard() {
        let p = NSEvent.mouseLocation
        controllers.first { $0.model.isOpen && $0.isOverOpenNotch(p) }?.takeKeyboard()
    }

    func endTyping() { controllers.forEach { $0.endTyping() } }

    /// In the open notch under the mouse, or the first open notch.
    func beginTyping() {
        let p = NSEvent.mouseLocation
        (controllers.first { $0.model.isOpen && $0.isOverOpenNotch(p) } ?? controllers.first { $0.model.isOpen })?.beginTyping()
    }

    var isAnyOpen: Bool { controllers.contains { $0.model.isOpen } }

    /// Closes open notches before capture so they do not cover the content being captured.
    func closeAll() {
        for c in controllers where c.model.isOpen { c.toggle(c.model.workspace) }
    }

    private func toggle(_ ws: Workspace) {
        // An already open notch receives the shortcut, even if the mouse has moved to another display.
        (controllers.first { $0.model.isOpen } ?? controllerAtMouse)?.toggle(ws)
    }

    /// Everything whose changes require recreating the windows.
    private var config: String {
        "\(Preferences.displays.rawValue)|\(Preferences.chosenDisplays.sorted())|\(Preferences.islandMode.rawValue)"
    }

    private func rebuildIfDisplaysChanged() {
        if lastConfig != config { rebuild() }
        // Notch size changed in Settings: reuse the window with the new dimensions.
        for c in controllers {
            let geometry = NotchGeometry(screen: c.model.geometry.screen)
            if !c.model.geometry.sameShape(as: geometry) { c.move(to: geometry) }
        }
        // Closed notch style and items allowed in full screen change what the notch currently shows.
        for c in controllers { c.model.objectWillChange.send() }
        applyFullscreen()
    }

    /// Match notches to displays: leave unchanged ones as they are (including the open area), reposition moved ones,
    /// and create or remove the rest.
    func rebuild() {
        lastConfig = config
        var old = controllers
        var next: [NotchWindowController] = []
        var created: [(NotchWindowController, NotchWindowController?)] = []
        for screen in targetScreens() {
            let geometry = NotchGeometry(screen: screen)
            let index = old.firstIndex { $0.model.geometry.screen.displayID == screen.displayID }
            let previous = index.map { old.remove(at: $0) }
            if let previous, previous.model.geometry.sameShape(as: geometry) {
                previous.move(to: geometry)
                next.append(previous)
            } else {
                if let previous { old.append(previous) }
                let fresh = NotchWindowController(screen: screen)
                next.append(fresh)
                created.append((fresh, previous))
            }
        }
        // Removing a window does not always notify its view: release the camera, measurements, and microphone here. Only
        // do so when a notch is removed and none of the remaining ones is open, to avoid stopping content visible on
        // another display.
        if !old.isEmpty && !next.contains(where: { $0.model.isOpen }) { WidgetResources.releaseAll() }
        for c in old { c.tearDown() }
        for (fresh, previous) in created { if let previous { fresh.model.workspace = previous.model.workspace } }
        controllers = next
        applyFullscreen()
    }

    static weak var current: NotchManager?
    /// Whether any notch can show this now (on displays with a notch, not every display on the Mac).
    func canShow(_ item: FullscreenItem) -> Bool { controllers.contains { $0.model.allows(item) } }

    /// There is a notch outside full screen that can be opened at any time.
    var hasWindowedNotch: Bool { controllers.contains { !$0.model.isFullscreen } }

    /// Hide or show each notch based on whether its display has a full-screen app.
    func applyFullscreen() {
        for c in controllers { c.setFullscreen(FullscreenMonitor.shared.isFullscreen(c.model.geometry.screen)) }
        NowPlayingService.shared.updateSpectrum()
        // Full screen started after the request: with nowhere to show the card, pending approvals fall back to the
        // terminal prompt.
        if !canShow(.approvals) { AgentStore.shared.dropApprovalsWithoutNotch() }
        if !hasWindowedNotch { AgentStore.shared.closeAllReplies() }
    }

    private func targetScreens() -> [NSScreen] {
        let screens = NSScreen.screens
        // Without a display (a desktop with its monitor off), there is nowhere to put the notch.
        guard !screens.isEmpty else { return [] }
        switch Preferences.displays {
        case .allScreens: return screens
        case .mainScreen: return [NSScreen.main ?? screens[0]]
        case .chosen:
            let ids = Preferences.chosenDisplays
            let picked = screens.filter { $0.stableID.map(ids.contains) ?? false }
            return picked.isEmpty ? [NSScreen.main ?? screens[0]] : picked
        case .notchScreen:
            if let s = screens.first(where: { $0.safeAreaInsets.top > 0 }) { return [s] }
            return [NSScreen.main ?? screens[0]]
        }
    }

    private func mouseMoved(dragging: Bool) {
        let p = NSEvent.mouseLocation
        if dragging { PocketController.shared.track(p) }
        for c in controllers { c.handleMouse(at: p, dragging: dragging) }
    }
}
