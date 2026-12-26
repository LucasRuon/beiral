import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ClipboardSettings: View {
    @AppStorage(Pref.clipboardHistory) private var enabled = true
    @AppStorage(Pref.clipboardCapture) private var capture = true
    @AppStorage(Pref.clipboardSound) private var copySound = false
    @AppStorage(Pref.clipboardShortcut) private var shortcut = true
    @AppStorage(Pref.clipboardInNotch) private var inNotch = false
    @AppStorage(Pref.openWorkspace) private var openWorkspace = Workspace.nook.rawValue
    @AppStorage(Pref.clipboardPersist) private var persist = false
    @AppStorage(Pref.clipboardLimit) private var limit = 100
    @AppStorage(Pref.clipboardKeep) private var keep = ClipRetention.forever.rawValue
    @AppStorage(Pref.clipboardClearOnQuit) private var clearOnQuit = false
    @AppStorage(Pref.clipboardHideAfterCopy) private var hideAfterCopy = true
    @AppStorage(Pref.clipboardFocusSearch) private var focusSearch = false
    @AppStorage(Pref.clipboardCardSize) private var cardSize = ClipCardSize.medium.rawValue
    @AppStorage(Pref.clipboardShowFilters) private var filters = true
    @AppStorage(Pref.clipboardShowCategories) private var categories = true
    @AppStorage(Pref.clipboardShowIcons) private var icons = true
    @AppStorage(Pref.clipboardSensitive) private var sensitive = true
    @AppStorage(Pref.clipboardSensitiveAction) private var sensitiveAction = SensitiveAction.expire.rawValue
    @AppStorage(Pref.clipboardSensitiveSeconds) private var sensitiveSeconds = SensitiveAction.defaultSeconds
    @AppStorage(Pref.clipboardDetectPasswords) private var detectPasswords = true
    @AppStorage(Pref.clipboardDetectTokens) private var detectTokens = true
    @AppStorage(Pref.clipboardDetectCards) private var detectCards = true
    @AppStorage(Pref.clipboardDetectDocuments) private var detectDocuments = true
    @AppStorage(Pref.clipboardCleanLinks) private var cleanLinks = false
    @AppStorage(Pref.clipboardShowInSharing) private var showInSharing = false
    @AppStorage(Pref.clipboardPasteDirect) private var pasteDirect = true
    @AppStorage(Pref.clipboardPlainText) private var plainText = false
    @AppStorage(Pref.clipboardOCR) private var ocr = true
    @AppStorage(Pref.clipboardLinkPreviews) private var linkPreviews = false
    @AppStorage(Pref.clipboardLinkInteractive) private var linkInteractive: Bool?
    @AppStorage(Pref.clipboardImageQuality) private var imageQuality = ClipImageQuality.high.rawValue
    @AppStorage(Pref.clipboardKeepImages) private var keepImages = ClipImageRetention.history.rawValue
    @AppStorage(Pref.clipboardSpaceMB) private var spaceMB = ClipSpace.defaultMB
    @State private var confirmStartOver = false
    @State private var ignored: [String] = []
    @State private var confirmClear = false
    @ObservedObject private var history = ClipboardHistory.shared

    var body: some View {
        Section("Clipboard") {
            Toggle("Keep a history of what I copy", isOn: $enabled)
            Toggle("Capture new copies", isOn: $capture).disabled(!enabled)
            Toggle("Sound when storing a copy", isOn: $copySound).disabled(!enabled)
            if !enabled && persist {
                Text("When off, the saved history stays on disk as it was; the retention period applies again when you turn it back on.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if enabled, let until = history.pausedUntil {
                LabeledContent("Capture paused until \(until.formatted(date: .omitted, time: .shortened))") {
                    Button("Resume") { history.unpause() }
                }
                .foregroundStyle(.orange)
            }
            Toggle("Open the history with \(ShortcutAction.clipboard.label)", isOn: $shortcut).disabled(!enabled)
            Picker("The shortcut opens", selection: $inNotch) {
                Text("The Clipboard panel").tag(false)
                Text("The notch").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(!enabled || !shortcut)
            if enabled, shortcut, WorkspaceHotKeys.shared.failed.contains(.clipboard) {
                Text("Another app already uses \(ShortcutAction.clipboard.label): the shortcut wasn’t registered.").font(.callout).foregroundStyle(.orange)
            }
            // Só uma área é o ponto de partida: desmarcar volta ao Nook.
            Toggle("Open the notch on the clipboard", isOn: Binding(
                get: { openWorkspace == Pref.openClipboard },
                set: { on in
                    openWorkspace = on ? Pref.openClipboard : Workspace.nook.rawValue
                    // Fora da fileira do Nook, é o widget da área Widgets que mostra o histórico.
                    if on { UserDefaults.standard.set(true, forKey: WidgetKind.clipboard.prefKey) }
                }))
                .disabled(!enabled)
            Button("Open the Clipboard Panel Now") { ClipShelfController.shared.show() }.disabled(!enabled)
        }
        Section("Pasting") {
            Toggle("Paste directly into the app when choosing an item", isOn: $pasteDirect).disabled(!enabled)
            Text(pasteDirect
                 ? "Click, ↩ or ⌘1–⌘9 paste into the app you were in; with ⇧, without formatting. ⌘C only copies. The history inside the notch only copies."
                 : "Click, ↩ or ⌘1–⌘9 only copy. “Paste” remains in the right-click menu.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Always paste and drag without formatting", isOn: $plainText).disabled(!enabled)
            if pasteDirect, !HUDService.hasAccessibility {
                LabeledContent("Without Accessibility, the item is only copied") {
                    Button("Grant…") { HUDService.requestAccessibility() }
                }
                .foregroundStyle(.orange)
            }
            LabeledContent("Stack: each ⌘V pastes the next item (\(ShortcutAction.stack.label))") {
                Button("Turn On or Off") { ClipStackController.shared.toggle() }.disabled(!enabled)
            }
        }
        Section("History") {
            Toggle("Save history on this Mac", isOn: $persist)
            Text(persist
                 ? "It is encrypted in Application Support, with the key kept in the macOS Keychain, and excluded from Time Machine. Turning it off deletes the file (a locked history goes to the Trash)."
                 : "The history stays only in memory and is deleted when Beiral quits.")
                .font(.callout).foregroundStyle(.secondary)
            if let problem = history.locked {
                Text("\(problem.message) Nothing that is saved was changed; meanwhile, the new history stays only in memory.")
                    .font(.callout).foregroundStyle(.orange)
                HStack {
                    Button("Try Again") { history.retryUnlock() }
                    Spacer()
                    if problem.canStartOver {
                        Button("Start a New History…", role: .destructive) { confirmStartOver = true }
                    }
                }
            }
            Picker("Size", selection: $limit) {
                ForEach([30, 50, 100, 200, 500, 1000], id: \.self) { Text("\($0) items").tag($0) }
                Text("No limit").tag(0)
            }
            Picker("Keep items for", selection: $keep) {
                ForEach(ClipRetention.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Clear the history on quit", isOn: $clearOnQuit)
            HStack {
                Text("\(history.entries.count) item(s) stored")
                Spacer()
                Button("Clear History") { history.clearHistory() }
                Button("Clear Everything…", role: .destructive) { confirmClear = true }
            }
            Text("Favorites and pinboard items are kept, unless you clear everything.").font(.callout).foregroundStyle(.secondary)
        }
        .onChange(of: limit) { _, _ in history.prune() }
        .onChange(of: keepImages) { _, _ in history.sync(); history.prune() }
        .onChange(of: spaceMB) { _, _ in history.prune() }
        .onChange(of: keep) { _, _ in history.prune() }
        .alert("Clear everything?", isPresented: $confirmClear) {
            Button("Clear All", role: .destructive) { history.clearAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Favorites, pinboards and their items are deleted too.")
        }
        .alert("Start a new history?", isPresented: $confirmStartOver) {
            Button("Start New", role: .destructive) { history.startOver() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The saved history, which couldn’t be opened, goes to the Trash.")
        }
        ClipBackupSettings()
        Section("Finding and Viewing") {
            Toggle("Read the text in images (OCR), for searching", isOn: $ocr).disabled(!enabled)
            Text("Copied images are read on this Mac, in the background (files copied in Finder aren’t opened). If the text has sensitive data, it isn’t kept. Turning it off deletes the text already read.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Fetch link titles and images", isOn: $linkPreviews).disabled(!enabled)
            Text("Uses the internet: when you copy a link, Beiral opens the page, and the site sees your IP address and the link (without the known tracking parameters). Sensitive links, local network links and those that look single-use are left out.")
                .font(.callout).foregroundStyle(linkPreviews ? .orange : .secondary)
            Toggle("Interactive preview in the large preview", isOn: Binding(get: { linkInteractive == true }, set: { linkInteractive = $0 }))
                .disabled(!enabled || !linkPreviews)
            Text("Search accepts app:, type: (text, link, color, image, file, sensitive) and date: (today, yesterday, week, month or dd/mm). Space opens the large preview.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Images") {
            Picker("Quality of new images", selection: $imageQuality) {
                ForEach(ClipImageQuality.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Keep images for", selection: $keepImages) {
                ForEach(ClipImageRetention.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Space limit", selection: $spaceMB) {
                ForEach(ClipSpace.choices, id: \.self) { Text(ClipSpace.title($0)).tag($0) }
            }
            Text("In use: \(history.storedBytes.formatted(.byteCount(style: .file))). Above the limit, the oldest images go; favorites and pinboard items stay. Pasting and dragging always come out as PNG.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Privacy") {
            Toggle("Recognize sensitive data", isOn: $sensitive)
            if sensitive {
                Picker("When copying one of them", selection: $sensitiveAction) {
                    ForEach(SensitiveAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if sensitiveAction == SensitiveAction.expire.rawValue {
                    Picker("Delete after", selection: $sensitiveSeconds) {
                        Text("1 minute").tag(60)
                        Text("5 minutes").tag(300)
                        Text("15 minutes").tag(900)
                        Text("1 hour").tag(3600)
                    }
                }
                Toggle("Passwords", isOn: $detectPasswords)
                Toggle("Keys and tokens", isOn: $detectTokens)
                Toggle("Cards", isOn: $detectCards)
                Toggle("CPF and CNPJ", isOn: $detectDocuments)
                Text("Detection is by format, on this Mac: it may miss some or hide too much. Passwords are only hidden, with no deadline. Favorites and pinboard items aren’t deleted.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Toggle("Clean tracking links when copying", isOn: $cleanLinks).disabled(!enabled || !capture)
            Toggle("Show the clipboard when sharing the screen", isOn: $showInSharing)
            Text("When off, the Clipboard panel and the history in the notch ask macOS to stay out of captures. Some call and recording apps ignore that request.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Clipboard Panel") {
            Picker("Card size", selection: $cardSize) {
                ForEach(ClipCardSize.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Toggle("Hide after only copying", isOn: $hideAfterCopy)
            Toggle("Focus the search on open", isOn: $focusSearch)
            Toggle("Show type filters", isOn: $filters)
            Toggle("Show pinboards", isOn: $categories)
            Toggle("Show the source app icon", isOn: $icons)
        }
        Section("Ignored Apps") {
            ForEach(ignored, id: \.self) { id in
                HStack {
                    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20) }
                    VStack(alignment: .leading) {
                        Text(url?.deletingPathExtension().lastPathComponent ?? id)
                        if url != nil { Text(id).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Button { save(ignored.filter { $0 != id }) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Stop Ignoring")
                }
            }
            HStack {
                Button("Add App…", action: addApp)
                Spacer()
                Button("Restore Default") {
                    UserDefaults.standard.removeObject(forKey: Pref.clipboardIgnored)
                    ignored = UserDefaults.standard.stringArray(forKey: Pref.clipboardIgnored) ?? []
                }
            }
            Text("What you copy with one of these apps in front is never kept. Items that password managers mark as sensitive are always ignored.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { ignored = UserDefaults.standard.stringArray(forKey: Pref.clipboardIgnored) ?? [] }
    }

    private func save(_ list: [String]) {
        ignored = list
        UserDefaults.standard.set(list, forKey: Pref.clipboardIgnored)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Ignore")
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { !ignored.contains($0) }
        save(ignored + new)
    }
}

/// Exportar e importar o histórico num .zip.
private struct ClipBackupSettings: View {
    @ObservedObject private var history = ClipboardHistory.shared
    @AppStorage(Pref.clipboardHistory) private var enabled = true
    @AppStorage(Pref.clipboardPersist) private var persist = false
    @State private var includeSensitive = false
    @State private var progress: Double?
    @State private var result: (text: String, failed: Bool)?

    var body: some View {
        Section("Backup") {
            Toggle("Include sensitive items when exporting", isOn: $includeSensitive)
            HStack {
                Button("Export .zip…", action: export).disabled(history.locked != nil || history.entries.isEmpty)
                Spacer()
                Button("Import .zip…", action: load).disabled(!enabled || !persist || history.locked != nil)
            }
            .disabled(progress != nil)
            if let progress { ProgressView(value: progress) }
            if let result { Text(result.text).font(.callout).foregroundStyle(result.failed ? .orange : .secondary) }
            Text(String(localized: "Imports the backup exported by Prancheta (its Settings > Backup) or by Beiral; the Prancheta database isn’t read or changed. The .zip isn’t encrypted: keep it somewhere safe.")
                 + (persist ? "" : String(localized: " To import, turn on “Save history on this Mac”.")))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "Beiral-historico-\(Date().formatted(.iso8601.year().month().day())).zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run {
            let done = try await history.exportBackup(to: url, includeSensitive: includeSensitive)
            return String(localized: "\(done.items) item(s) exported") + (done.skippedSensitive > 0 ? String(localized: "; \(done.skippedSensitive) sensitive items were left out.") : ".")
        }
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.prompt = String(localized: "Import")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { try await history.importBackup(url) { progress = $0 }.text }
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        progress = 0
        result = nil
        Task { @MainActor in
            do { result = (try await work(), false) } catch { result = (error.localizedDescription, true) }
            progress = nil
        }
    }
}
