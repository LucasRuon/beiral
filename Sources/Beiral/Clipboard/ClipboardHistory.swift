import AppKit
import SwiftUI

/// Watch the clipboard and maintain its history. By default, history stays in memory; saving to disk is an option
/// in Settings. Items marked sensitive or copied while an ignored app is frontmost are never added.
@MainActor
final class ClipboardHistory: ObservableObject {
    static let shared = ClipboardHistory(pasteboard: defaultPasteboard, archive: .standard)

    @Published private(set) var library = ClipLibrary()
    @Published private(set) var saveFailed = false
    /// Saved history could not be opened: leave everything on disk untouched until resolved.
    @Published private(set) var locked: ClipArchive.Problem?
    var entries: [ClipItem] { library.items }

    /// `BEIRAL_PASTEBOARD` (only with BEIRAL_DEBUG=1) replaces the clipboard for testing without touching the real one.
    static var defaultPasteboard: NSPasteboard {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let name = env["BEIRAL_PASTEBOARD"] { return NSPasteboard(name: .init(name)) }
        return .general
    }

    private let pasteboard: NSPasteboard
    private let archive: ClipArchive
    private let defaults: UserDefaults
    /// How unreadable history is moved to the Trash (replaced in tests).
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    private var lastChange: Int
    private var timer: Timer?
    /// Enforce expiration even while capture is paused.
    private var expiry: Timer?
    /// Resume capture when the pause ends.
    private var resume: Timer?
    /// Each newly captured copy (used by Stack).
    var onCapture: ((ClipItem) -> Void)?
    /// Items currently protected from the count limit (the Stack queue).
    var held: () -> Set<UUID> = { [] }
    /// Changes on every clear: an image still being converted cannot reappear afterward.
    private(set) var generation = 0
    /// An import is in progress: attachment cleanup waits.
    var importing = false
    private var observers: [NSObjectProtocol] = []
    private var persisting = false
    /// The "save to disk" choice already applied.
    private var wantedDisk = false
    /// Track when history was disabled.
    private var wasEnabled = false
    /// Delete expiring sensitive data at the right time.
    private var sensitiveExpiry: Timer?
    /// Images while history is kept only in memory.
    private var memory: [String: Data] = [:]
    /// Apps that were frontmost since the last check: the copy may have come from any of them.
    private var recentApps: Set<String> = []
    private var lastPrune = Date.distantPast
    private let thumbnails = NSCache<NSString, NSImage>()
    /// Read text from an image off the main thread (replaced in tests).
    var recognize: @Sendable (Data) -> String? = { ClipOCR.recognize($0) }
    /// Fetch a link's title and image (replaced in tests: none use the network).
    var fetchPreview: @MainActor (URL) async -> LinkMetadata.Result = { await LinkMetadata.fetch($0) }
    private var ocrQueue: [UUID] = []
    /// The current reading task.
    private(set) var reading: Task<Void, Never>?
    private var wantedOCR = false
    /// Links being fetched.
    private(set) var fetching: [UUID: Task<Void, Never>] = [:]
    /// Keep only a few images in memory (each would be stored there in full).
    private static let memoryImages = 8, diskImages = 1000

    init(pasteboard: NSPasteboard, archive: ClipArchive, defaults: UserDefaults = .standard) {
        self.pasteboard = pasteboard
        self.archive = archive
        self.defaults = defaults
        lastChange = pasteboard.changeCount
    }

    var enabled: Bool { defaults.bool(forKey: Pref.clipboardHistory) }
    var recording: Bool { enabled && defaults.bool(forKey: Pref.clipboardCapture) && pausedUntil == nil }
    /// End of the timed pause (an indefinite pause means capture is disabled). Survives app restarts.
    var pausedUntil: Date? {
        let end = defaults.double(forKey: Pref.clipboardPausedUntil)
        return end > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: end) : nil
    }

    /// `nil` pauses until manually resumed.
    func pause(for duration: TimeInterval?) {
        if let duration {
            defaults.set(Date().timeIntervalSince1970 + duration, forKey: Pref.clipboardPausedUntil)
        } else {
            defaults.removeObject(forKey: Pref.clipboardPausedUntil)
            defaults.set(false, forKey: Pref.clipboardCapture)
        }
        objectWillChange.send()
        sync()
    }

    /// Exclude anything copied during the pause.
    func unpause() {
        defaults.removeObject(forKey: Pref.clipboardPausedUntil)
        defaults.set(true, forKey: Pref.clipboardCapture)
        objectWillChange.send()
        sync()
    }

    private func syncResume() {
        // Nothing to resume while disabled; the saved pause applies when the module returns.
        let end = enabled ? pausedUntil : nil
        guard resume?.fireDate != end || resume?.isValid != true else { return }
        resume?.invalidate()
        resume = nil
        guard let end else { return }
        let t = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.defaults.removeObject(forKey: Pref.clipboardPausedUntil)
                self.objectWillChange.send()
                self.sync()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        resume = t
    }
    private var wantsDisk: Bool { defaults.bool(forKey: Pref.clipboardPersist) }
    private var limit: Int { defaults.integer(forKey: Pref.clipboardLimit) }
    private var retention: ClipRetention { ClipRetention(rawValue: defaults.string(forKey: Pref.clipboardKeep) ?? "") ?? .forever }
    private var cleansLinks: Bool { defaults.bool(forKey: Pref.clipboardCleanLinks) }
    private var sensitiveAction: SensitiveAction {
        SensitiveAction(rawValue: defaults.string(forKey: Pref.clipboardSensitiveAction) ?? "") ?? .expire
    }
    private var sensitiveCategories: SensitiveCategories { .current(defaults) }
    private var sensitiveEnabled: Bool { defaults.object(forKey: Pref.clipboardSensitive) as? Bool ?? true }
    private var ocrEnabled: Bool { defaults.bool(forKey: Pref.clipboardOCR) }
    var linkPreviewsEnabled: Bool { defaults.bool(forKey: Pref.clipboardLinkPreviews) }
    private var imageQuality: ClipImageQuality {
        ClipImageQuality(rawValue: defaults.string(forKey: Pref.clipboardImageQuality) ?? "") ?? .original
    }
    private var imageRetention: ClipImageRetention {
        ClipImageRetention(rawValue: defaults.string(forKey: Pref.clipboardKeepImages) ?? "") ?? .history
    }
    private var maxBytes: Int { defaults.integer(forKey: Pref.clipboardSpaceMB) * 1024 * 1024 }
    /// Space occupied by stored images and attachments.
    var storedBytes: Int { library.items.reduce(0) { $0 + ($1.bytes ?? 0) } }
    private var ignored: Set<String> { Set(defaults.stringArray(forKey: Pref.clipboardIgnored) ?? []) }

    func start() {
        guard observers.isEmpty else { return }
        ClipShare.purge()
        ClipBackup.purge()
        wantedDisk = wantsDisk
        if wantedDisk { attach() } else { archive.destroy() }
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        })
        sync()
        prune()
    }

    func sync() {
        defer { syncOCR() }
        if wantsDisk != wantedDisk {
            wantedDisk = wantsDisk
            if wantedDisk { attach() } else { detach() }
        }
        // Apply retention once more when disabling; then leave saved data as is until reenabled.
        if !enabled { flushExpiring(retaining: wasEnabled) }
        wasEnabled = enabled
        syncExpiry()
        syncResume()
        guard recording else {
            timer?.invalidate(); timer = nil
            unwatchApps()
            // Disabling history clears memory-only data; disk data stays until explicitly cleared.
            if !enabled, !persisting, library != ClipLibrary() { library = ClipLibrary(); memory = [:]; scheduleSensitive() }
            return
        }
        guard timer == nil else { return }
        // Exclude anything copied while capture was disabled.
        lastChange = pasteboard.changeCount
        recentApps = []
        watchApps()
        // When returning from a disabled module, remove items that expired meanwhile and read pending items.
        prune()
        enqueuePendingOCR()
        let t = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Frontmost apps matter only while capture is enabled.
    private var activation: NSObjectProtocol?
    var watchesApps: Bool { activation != nil }
    /// Whether any timer is active (tests check the disabled module).
    var hasLiveTimers: Bool { [timer, expiry, resume, sensitiveExpiry].contains { $0?.isValid == true } }

    private func watchApps() {
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { if let id { self?.recentApps.insert(id) } }
        }
    }

    private func unwatchApps() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
    }

    /// A disabled module leaves no timers: delete expiring sensitive data now rather than waiting for its deadline.
    private func flushExpiring(retaining: Bool) {
        if retaining { change(animated: false, retaining: true) { _ in } }
        ocrQueue = []
        for task in fetching.values { task.cancel() }
        fetching = [:]
        guard library.items.contains(where: { $0.expiresAt != nil }) else { return }
        change(animated: false) { $0.items.removeAll { $0.expiresAt != nil } }
    }

    private func syncExpiry() {
        // While disabled, apply retention when the module returns or the app restarts.
        guard enabled else { expiry?.invalidate(); expiry = nil; return }
        guard retention.maxAge != nil || imageRetention.maxAge != nil else { expiry?.invalidate(); expiry = nil; return }
        guard expiry == nil else { return }
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
        t.tolerance = 120
        RunLoop.main.add(t, forMode: .common)
        expiry = t
    }

    /// Open saved history and merge in what is already in memory.
    private func attach() {
        do {
            var merged = try archive.open()
            // Files copied from folders under the old name now point to the new copy.
            for i in merged.items.indices { merged.items[i].paths = merged.items[i].paths.map { Rename.relocated($0) } }
            locked = nil
            persisting = true
            for b in library.pinboards where !merged.pinboards.contains(where: { $0.id == b.id }) { merged.pinboards.append(b) }
            for item in library.items.reversed() { merged.unite(item) }
            library = merged
            for (name, data) in memory { archive.saveImage(data, as: name) }
            memory = [:]
            measure()
            prune()
            save()
            enqueuePendingOCR()
        } catch {
            persisting = false
            locked = error
        }
    }

    private func detach() {
        if persisting {
            for name in library.items.flatMap(\.dataFiles) { memory[name] = archive.image(name) }
        }
        persisting = false
        saveFailed = false
        // When locked, the contents are unknown: move to the Trash instead of deleting.
        if locked != nil { saveFailed = !archive.setAside(trash: trash) } else { archive.destroy() }
        locked = nil
        prune()
    }

    /// Try again after unlocking or restoring the key.
    func retryUnlock() {
        guard wantedDisk, !persisting else { return }
        attach()
    }

    /// Give up on unreadable history: move it to the Trash and start fresh. Only when the key is unusable; otherwise,
    /// the saved data is fine and retrying is enough.
    func startOver() {
        guard wantedDisk, !persisting, locked?.canStartOver == true else { return }
        if archive.discardSealed(trash: trash) { attach() } else { saveFailed = true }
    }

    private func scheduleSensitive() {
        let next = library.items.compactMap(\.expiresAt).min()
        guard sensitiveExpiry?.fireDate != next || sensitiveExpiry?.isValid != true else { return }
        sensitiveExpiry?.invalidate()
        sensitiveExpiry = nil
        guard let next else { return }
        let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
        RunLoop.main.add(t, forMode: .common)
        sensitiveExpiry = t
    }

    func poll(frontmost: (id: String?, name: String?)? = nil) {
        if Date().timeIntervalSince(lastPrune) > 60 { prune() }
        let front = frontmost ?? NSWorkspace.shared.frontmostApplication.map { ($0.bundleIdentifier, $0.localizedName) } ?? (nil, nil)
        defer { recentApps = Set([front.id].compactMap { $0 }) }
        guard pasteboard.changeCount != lastChange else { return }
        lastChange = pasteboard.changeCount
        guard recording else { return }
        let remote = ClipPasteboard.isRemote(pasteboard)
        let declared = ClipPasteboard.declaredSource(pasteboard)
        // Content from the iPhone did not come from the app frontmost here.
        let involved = remote ? [] : recentApps.union([front.id, declared].compactMap { $0 })
        guard involved.isDisjoint(with: ignored), let content = ClipPasteboard.read(pasteboard) else { return }
        var (app, name) = front
        if remote {
            (app, name) = (ClipPasteboard.remoteSource, "iPhone ou iPad")
        } else if let declared, declared != app {
            app = declared
            name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: declared)?.deletingPathExtension().lastPathComponent
        }
        let quality = imageQuality, copied = Date()
        switch content {
        case .raw: convert(content, quality: quality, app: app, appName: name)
        case .image where quality != .original: convert(content, quality: quality, app: app, appName: name)
        default:
            var kept = content
            var rich: ClipRich?
            if case .text = content { rich = ClipPasteboard.rich(pasteboard) }
            // For a tracked link, keep the clean version in both history and the clipboard.
            if cleansLinks, case .text(let text) = content, ClipKind.of(text) == .link, let clean = LinkCleaner.clean(text) {
                // Rich formatting would still contain the tracked address.
                (kept, rich) = (.text(clean), nil)
                putText(clean)
            }
            // While an image is being converted, later copies wait their turn: preserve copy order.
            if pending > 0 { inOrder { $0.add(kept, rich: rich, app: app, appName: name, date: copied) } }
            else { add(kept, rich: rich, app: app, appName: name, date: copied) }
        }
    }

    private var pending = 0

    /// After queued work, and only if history has not been cleared in the meantime.
    private func inOrder(_ work: @escaping @MainActor (ClipboardHistory) async -> Void) {
        let asked = generation, previous = conversion
        pending += 1
        conversion = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { self.pending -= 1 }
            if self.generation == asked, self.enabled { await work(self) }
        }
    }

    /// The image conversion in progress.
    private(set) var conversion: Task<Void, Never>?

    /// Converting a large photo (or compressing a screenshot) takes time: run off the main thread, in order.
    private func convert(_ content: ClipPasteboard.Content, quality: ClipImageQuality, app: String?, appName: String?) {
        let copied = Date()
        inOrder { history in
            let done = await ClipOCR.offMain { () -> (ClipPasteboard.Content, ClipImage.Stored)? in
                var content = content
                if case .raw(let raw) = content {
                    guard let png = ClipPasteboard.png(fromRaw: raw) else { return nil }
                    content = png
                }
                guard case .image(let png, let w, let h) = content else { return nil }
                return (content, ClipImage.store(png: png, width: w, height: h, quality: quality))
            }
            guard let done, history.enabled else { return }
            history.add(done.0, stored: done.1, app: app, appName: appName, date: copied)
        }
    }

    private func add(_ content: ClipPasteboard.Content, stored: ClipImage.Stored? = nil, rich: ClipRich? = nil,
                     app: String?, appName: String?, date: Date) {
        var item = ClipPasteboard.item(content, app: app, appName: appName, date: date)
        if sensitiveEnabled, item.kind == .text || item.kind == .link,
           let kind = SensitiveDetector.detect(item.text, categories: sensitiveCategories) {
            if sensitiveAction == .skip { return }
            item.sensitive = kind.rawValue
            // Only hide passwords: detection also matches names and paths, so deleting could lose the item.
            if sensitiveAction == .expire, kind != .password {
                let chosen = defaults.integer(forKey: Pref.clipboardSensitiveSeconds)
                item.expiresAt = date.addingTimeInterval(TimeInterval(chosen > 0 ? chosen : SensitiveAction.defaultSeconds))
            }
        }
        let known = library.items.contains { $0.digest == item.digest && $0.imageFile != nil }
        if case .image(let png, let w, let h) = content, !known {
            let stored = stored ?? ClipImage.Stored(data: png, heic: false, width: w, height: h)
            let file = "\(item.digest).\(stored.fileExtension)"
            (item.imageFile, item.width, item.height, item.bytes) = (file, stored.width, stored.height, stored.data.count)
            if persisting { if !archive.saveImage(stored.data, as: file) { saveFailed = true; return } }
            else { memory[file] = stored.data }
        }
        // If formatting cannot be saved, keep the text.
        if let data = rich?.encoded {
            let file = ClipRich.fileName(data)
            if persisting { if archive.saveImage(data, as: file) { item.richFile = file } else { saveFailed = true } }
            else { memory[file] = data; item.richFile = file }
            if item.richFile != nil { item.bytes = data.count }
        }
        change { $0.insert(item) }
        // Use the identity of the retained item (duplicate copies keep the old identity).
        guard let kept = library.items.first, kept.digest == item.digest else { return }
        onCapture?(kept)
        if defaults.bool(forKey: Pref.clipboardSound) { NSSound(named: "Pop")?.play() }
        enqueueOCR(kept)
        fetchLink(kept)
    }

    /// Items saved before the space limit have no recorded size: read it from their files. If existing data exceeds the
    /// limit, disable it: updating the app must not delete anything.
    private func measure() {
        var legacy = false
        for i in library.items.indices where library.items[i].bytes == nil && !library.items[i].dataFiles.isEmpty {
            library.items[i].bytes = library.items[i].dataFiles.reduce(0) { total, name in
                total + ((persisting ? archive.imageSize(name) : memory[name]?.count) ?? 0)
            }
            legacy = true
        }
        if legacy, maxBytes > 0, storedBytes > maxBytes { defaults.set(0, forKey: Pref.clipboardSpaceMB) }
    }

    private func data(_ name: String) -> Data? { persisting ? archive.image(name) : memory[name] }

    // MARK: - OCR

    private func syncOCR() {
        guard ocrEnabled != wantedOCR else { return }
        wantedOCR = ocrEnabled
        if wantedOCR { return enqueuePendingOCR() }
        // When disabled, retain no text read from images.
        ocrQueue = []
        change(animated: false) { library in
            for i in library.items.indices { (library.items[i].ocr, library.items[i].ocrDone) = (nil, nil) }
        }
    }

    /// Images not yet read, newest first.
    private func enqueuePendingOCR() {
        for item in library.items { enqueueOCR(item) }
    }

    private func enqueueOCR(_ item: ClipItem) {
        // Images only: reading a file copied in Finder would request folder access without the user asking.
        guard enabled, ocrEnabled, item.ocrDone != true, item.kind == .image,
              !ocrQueue.contains(item.id) else { return }
        ocrQueue.append(item.id)
        guard reading == nil else { return }
        reading = Task { [weak self] in
            // One at a time, at low priority.
            while let self, !self.ocrQueue.isEmpty {
                let id = self.ocrQueue.removeFirst()
                guard let item = self.library.items.first(where: { $0.id == id }), item.ocrDone != true,
                      let source = self.imageData(item) else { continue }
                let recognize = self.recognize
                let text = await ClipOCR.offMain(on: ClipOCR.reading) { recognize(source) }
                guard self.ocrEnabled else { continue }
                let safe = text.flatMap {
                    self.sensitiveEnabled && ClipOCR.containsSensitive($0, categories: self.sensitiveCategories) ? nil : $0
                }
                self.change(animated: false) { $0.edit(id) { ($0.ocr, $0.ocrDone) = (safe, true) } }
            }
            self?.reading = nil
        }
    }

    // MARK: - Link previews

    /// Only when enabled: visit the page to get its title and image.
    func fetchLink(_ item: ClipItem) {
        guard enabled, linkPreviewsEnabled, item.linkDone != true, fetching[item.id] == nil, item.expiresAt == nil,
              let url = LinkMetadata.url(for: item) else { return }
        let id = item.id, asked = generation
        fetching[id] = Task { [weak self] in
            let result = await self?.fetchPreview(url)
            // Canceled because the item was edited: the result belongs to the old address.
            guard let self, !Task.isCancelled else { return }
            self.fetching[id] = nil
            // Without a response (offline, for example), retry on the next copy.
            guard let result, result.title != nil || result.image != nil, self.generation == asked, self.linkPreviewsEnabled,
                  self.library.items.contains(where: { $0.id == id }) else { return }
            var file: String?
            if let image = result.image {
                let name = ClipRich.fileName(image).replacingOccurrences(of: ".formato", with: ".previa")
                if !self.persisting { self.memory[name] = image; file = name }
                else if self.archive.saveImage(image, as: name) { file = name }
            }
            self.change(animated: false) {
                $0.edit(id) {
                    ($0.linkTitle, $0.linkDone) = (result.title, true)
                    if let file { ($0.linkImage, $0.bytes) = (file, ($0.bytes ?? 0) + (result.image?.count ?? 0)) }
                }
            }
        }
    }

    // MARK: - Actions

    /// Return the item to the clipboard. `false` if the file or image is missing. With `moveToTop` false, preserve
    /// history order (Stack).
    @discardableResult
    func copy(_ item: ClipItem, plain: Bool = false, moveToTop: Bool = true) -> Bool {
        // "Always use plain text" applies to every path: Clipboard panel, notch, and Stack.
        let plain = plain || defaults.bool(forKey: Pref.clipboardPlainText)
        guard ClipPasteboard.write(item, image: pngData(item), rich: plain ? nil : rich(item), to: pasteboard) else { return false }
        wrote()
        if moveToTop { change { $0.touch(item.id) } }
        return true
    }

    /// Multiple items at once, in the given order.
    @discardableResult
    func copy(_ items: [ClipItem]) -> Bool {
        guard items.count != 1 else { return copy(items[0]) }
        guard ClipPasteboard.write(items, image: pngData, to: pasteboard) else { return false }
        wrote()
        return true
    }

    /// The app's own write: do not add it to history again or count it as a newly copied link.
    private func wrote() {
        lastChange = pasteboard.changeCount
        if pasteboard.name == .general { VideoDownloader.shared.ignoreCurrentPasteboard() }
    }

    /// Changes whenever any app writes to the clipboard.
    var boardCount: Int { pasteboard.changeCount }

    /// Put the tracking-free link on the clipboard (the history item stays as originally copied).
    @discardableResult
    func copyCleanLink(_ item: ClipItem) -> Bool {
        guard item.kind == .link, let clean = LinkCleaner.clean(item.text) else { return false }
        putText(clean)
        wrote()
        return true
    }

    /// Copy text read from an image to the clipboard.
    func copyText(_ text: String) {
        putText(text)
        wrote()
    }

    private func putText(_ text: String) {
        pasteboard.clearForOwnWrite()
        pasteboard.setString(text, forType: .string)
        lastChange = pasteboard.changeCount
    }

    func remove(_ item: ClipItem) { ClipShare.purge(); change { $0.items.removeAll { $0.id == item.id } } }
    /// Batch deletion keeps favorites and pinboard items. Return the number retained.
    @discardableResult
    func removeLoose(_ items: [ClipItem]) -> Int {
        ClipShare.purge()
        let ids = Set(items.filter { !$0.pinned }.map(\.id))
        change { $0.items.removeAll { ids.contains($0.id) } }
        return items.count - ids.count
    }
    func toggleFavorite(_ item: ClipItem) { change { $0.update(item.id) { $0.favorite.toggle() } } }
    func pin(_ items: [ClipItem], to board: UUID, _ on: Bool) {
        change { for item in items { $0.pin(item.id, to: board, on) } }
    }
    func rename(_ item: ClipItem, to name: String) { change { $0.rename(item.id, to: name) } }

    @discardableResult
    func addPinboard(_ name: String) -> ClipPinboard? {
        var made: ClipPinboard?
        change { made = $0.addPinboard(name) }
        return made
    }
    func renamePinboard(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        change { if let i = $0.pinboards.firstIndex(where: { $0.id == id }) { $0.pinboards[i].name = name } }
    }
    func colorPinboard(_ id: UUID, _ color: String) {
        change { if let i = $0.pinboards.firstIndex(where: { $0.id == id }) { $0.pinboards[i].color = color } }
    }
    func removePinboard(_ id: UUID) { change { $0.removePinboard(id) } }

    // MARK: - Create and edit

    /// Detect sensitive data in text added without going through the clipboard.
    private func sensitiveKind(of text: String) -> SensitiveKind? {
        let kind = ClipKind.of(text)
        guard sensitiveEnabled, kind == .text || kind == .link else { return nil }
        return SensitiveDetector.detect(text, categories: sensitiveCategories)
    }

    /// A new item written by the user (Clipboard panel, Shortcuts, or Services menu): leave the clipboard untouched.
    /// Sensitive data stays hidden with no expiration (explicitly requested). `nil` if history is disabled or text is
    /// empty.
    @discardableResult
    func addText(_ text: String) -> ClipItem? {
        guard enabled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= ClipPasteboard.maxTextBytes else { return nil }
        var item = ClipPasteboard.item(.text(text), app: Bundle.main.bundleIdentifier, appName: "Beiral")
        item.sensitive = sensitiveKind(of: text)?.rawValue
        change { $0.insert(item) }
        guard let kept = library.items.first, kept.digest == item.digest else { return nil }
        fetchLink(kept)
        return kept
    }

    /// `false` if the text is invalid or the item has left history.
    @discardableResult
    func edit(_ id: UUID, text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= ClipPasteboard.maxTextBytes,
              let old = library.items.first(where: { $0.id == id }), old.isEditable else { return false }
        guard old.text != text else { return true }
        let kind = sensitiveKind(of: text)
        fetching.removeValue(forKey: id)?.cancel()
        change { library in
            library.setText(id, text)
            library.edit(id) { $0.sensitive = kind?.rawValue }
        }
        if let item = library.items.first(where: { $0.id == id }) { fetchLink(item) }
        return true
    }

    /// Keep favorites and categorized items.
    func clearHistory() { ClipShare.purge(); generation += 1; archive.removeBackups(); change { $0.clearHistory() } }
    func clearAll() { ClipShare.purge(); generation += 1; archive.removeBackups(); change { $0 = ClipLibrary() } }

    /// Before the app quits.
    func quit() {
        ClipShare.purge()
        ClipBackup.purge(includingOwn: true)
        if defaults.bool(forKey: Pref.clipboardClearOnQuit) { clearHistory() }
    }

    func prune() {
        lastPrune = Date()
        change(animated: false) { _ in }
    }

    /// While disabled, remove nothing for age or size (only on request), except with `retaining`.
    private func change(animated: Bool = true, retaining: Bool = false, _ edit: (inout ClipLibrary) -> Void) {
        var next = library
        edit(&next)
        if enabled || retaining {
            next.prune(limit: limit, maxImages: persisting ? Self.diskImages : Self.memoryImages, maxAge: retention.maxAge,
                       imageMaxAge: imageRetention.maxAge, maxBytes: maxBytes, held: held())
        }
        defer { scheduleSensitive() }
        // Include items that were never added (rejected by a limit): do not leave them in memory.
        if !memory.isEmpty {
            let used = Set(next.items.flatMap(\.dataFiles))
            memory = memory.filter { used.contains($0.key) }
        }
        guard next != library else { return }
        let dropped = Set(library.items.flatMap(\.dataFiles)).subtracting(next.items.flatMap(\.dataFiles))
        if animated { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { library = next } } else { library = next }
        for name in dropped { thumbnails.removeObject(forKey: name as NSString) }
        ClipSearchIndex.shared.keep(Set(library.items.map(\.id)))
        save()
    }

    private func save() {
        guard persisting else { return }
        // One per folder: the app has only one; in tests, each history saves its own.
        DelayedSaver.shared.schedule("clipboard-\(archive.dir.path)") { [weak self] in
            guard let self, self.persisting else { return }
            let ok = self.archive.save(self.library)
            // During an import, some saved attachments do not have an item yet.
            if !self.importing { self.archive.sweep(keeping: Set(self.library.items.flatMap(\.dataFiles))) }
            if self.saveFailed == ok { self.saveFailed = !ok }
        }
    }

    // MARK: - Import (ClipBackup)

    var isPersisting: Bool { persisting }
    var readsImages: Bool { ocrEnabled }

    var importRules: ClipImportRules {
        ClipImportRules(limit: limit, maxImages: Self.diskImages, maxAge: retention.maxAge,
                        imageMaxAge: imageRetention.maxAge, maxBytes: maxBytes)
    }

    /// What to detect (`nil` if detection is disabled), whether to skip saving, and how long before deletion.
    var importSensitiveRules: (categories: SensitiveCategories?, skips: Bool, expiry: Int?) {
        guard sensitiveEnabled else { return (nil, false, nil) }
        let chosen = defaults.integer(forKey: Pref.clipboardSensitiveSeconds)
        let expiry = sensitiveAction == .expire ? (chosen > 0 ? chosen : SensitiveAction.defaultSeconds) : nil
        return (sensitiveCategories, sensitiveAction == .skip, expiry)
    }

    func storeAttachment(_ data: Data, as name: String) -> Bool { persisting && archive.saveImage(data, as: name) }

    func mergeImported(_ items: [ClipItem], pinboards: [ClipPinboard])
        -> (added: Set<UUID>, alreadyPresent: Int, outside: Set<UUID>, unlimitSpace: Bool) {
        var next = library
        let result = next.merge(items, pinboards: pinboards, rules: importRules)
        // Before applying limits: otherwise, existing data would be deleted to make room for the import.
        if result.unlimitSpace { defaults.set(0, forKey: Pref.clipboardSpaceMB) }
        change { $0 = next }
        enqueuePendingOCR()
        return result
    }

    func saveSoon() { save() }

    /// Attachments as stored, for reading off the main thread.
    var attachmentReader: @Sendable (String) -> Data? {
        if persisting { return archive.reader() }
        let memory = memory
        return { memory[$0] }
    }

    // MARK: - Images and formatting

    func rich(_ item: ClipItem) -> ClipRich? {
        guard let name = item.richFile, let data = persisting ? archive.image(name) : memory[name] else { return nil }
        return ClipRich(encoded: data)
    }

    /// As stored (PNG or HEIC).
    func imageData(_ item: ClipItem) -> Data? { item.imageFile.flatMap { data($0) } }

    /// For pasting and dragging: always PNG.
    func pngData(_ item: ClipItem) -> Data? { imageData(item).flatMap { ClipImage.png($0) } }

    /// Thumbnail for cards (the full image is read only for copying and the large preview).
    func thumbnail(_ item: ClipItem) -> NSImage? { thumbnail(named: item.imageFile) }

    func linkImage(_ item: ClipItem) -> NSImage? { thumbnail(named: item.linkImage) }

    private func thumbnail(named name: String?) -> NSImage? {
        guard let name else { return nil }
        if let cached = thumbnails.object(forKey: name as NSString) { return cached }
        guard let data = data(name), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 520,
              ] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnails.setObject(image, forKey: name as NSString)
        return image
    }
}
