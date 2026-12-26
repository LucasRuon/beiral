import AppKit
import Combine
import SwiftUI

/// iMessage/SMS messages read from the Messages database, with quick replies through Messages itself.
@MainActor
final class MessagesStore: ObservableObject {
    static let shared = MessagesStore()

    enum Access: Equatable { case unknown, ok, denied }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var chats: [ChatSummary] = []
    @Published private(set) var thread: [ChatMessage] = []
    @Published var selectedChat: Int64?
    /// Unsent reply drafts, per conversation (memory only: closing the notch does not lose them).
    @Published var drafts: [Int64: String] = [:]
    /// Selected, unsent file, per conversation.
    @Published var attachments: [Int64: URL] = [:]
    /// "Reply" on the card: the conversation whose field should receive keyboard focus.
    @Published var replyRequest: Int64?
    /// File picker is open: keep the notch waiting.
    @Published private(set) var choosingFile = false
    /// Views currently showing the selected conversation.
    private var visibleThreads = 0
    /// Last send failure, tied to its source conversation (`chat == nil` = new conversation).
    @Published private(set) var sendError: (chat: Int64?, text: String)?
    @Published private(set) var sending = false
    /// All conversations, loaded when searching or starting a new conversation.
    @Published private(set) var archive: [ChatSummary] = []
    @Published var query = ""
    /// New conversation in progress (stored here so closing the notch does not lose the draft).
    @Published var composing = false
    @Published var composeTo = ""
    @Published var composeText = ""
    @Published var composeService = SendService.iMessage
    /// First message sent: open the conversation as soon as it appears in the database.
    private var awaiting: (handle: String, until: Date)?

    private let db = MessagesDB()
    private let queue = DispatchQueue(label: "beiral.messages", qos: .utility)
    private let sendQueue = DispatchQueue(label: "beiral.messages.send", qos: .userInitiated)
    private var timer: Timer?
    private var lastRowID: Int64 = 0
    private let launchedAt = Date()
    private var started = false
    private var pollCount = 0
    private var polling = false          // a poll is in progress (prevents announcing the same message twice)
    private var pollFailures = 0
    private var defaultsObserver: Any?
    private var contactsSink: AnyCancellable?

    var unreadTotal: Int { chats.reduce(0) { $0 + $1.unread } }
    var selected: ChatSummary? { chats.first { $0.id == selectedChat } ?? archive.first { $0.id == selectedChat } }

    /// What the list shows: recent conversations or search results, including older ones.
    var listed: [ChatSummary] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return chats }
        let recent = Set(chats.map(\.id))
        return (chats + archive.filter { !recent.contains($0.id) }).filter { chat in
            let name = displayName(for: chat) ?? ""
            if chat.snippet.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
            return (chat.participants + [chat.identifier]).contains { ContactIndex.matches(q, name: name, handle: $0) }
        }
    }

    /// Read all conversations for search and to find an existing conversation with a recipient.
    func loadArchive() {
        queue.async { [weak self, db] in
            let all = (try? db.conversations(limit: 5000)) ?? []
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self?.started == true { self?.archive = all }
            } }
        }
    }

    private init() {}

    func start() {
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyPreference() }
            }
            contactsSink = ContactNames.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            // Recordings expire after one day even if the app has been open for weeks or Messages is disabled.
            VoiceRecorder.sweep(); AttachmentStaging.sweep()
            VoiceRecorder.sweepLegacy()
            let sweeper = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in VoiceRecorder.sweep(); AttachmentStaging.sweep() }
            sweeper.tolerance = 300
        }
        applyPreference()
    }

    private func applyPreference() {
        if Preferences.messagesEnabled {
            guard !started else { return }
            started = true
            ContactNames.shared.syncPhotos()
            retryAccess()
        } else if started {
            started = false
            timer?.invalidate(); timer = nil
            queue.async { [db] in db.close() }
            chats = []; thread = []; selectedChat = nil; access = .unknown; drafts = [:]; attachments = [:]; replyRequest = nil
            archive = []; query = ""; endCompose(); awaiting = nil
            VoiceRecorder.shared.discardAll(); AudioPlayback.shared.stop()
            // An ongoing send is still reading the copy: the hourly cleanup will catch it later.
            if !sending { AttachmentStaging.sweep(olderThan: -1) }
            ContactNames.shared.syncPhotos()
            LiveActivityService.shared.remove("message")
        }
    }

    /// Try opening the database (again, after the user grants Full Disk Access).
    func retryAccess() {
        guard Preferences.messagesEnabled else { return }
        queue.async { [weak self, db] in
            do {
                try db.open()
                let max = try db.maxRowID()
                let chats = try db.conversations()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.started else { return }
                        self.access = .ok
                        self.pollFailures = 0
                        self.lastRowID = max
                        self.chats = chats
                        self.schedule()
                    }
                }
            } catch {
                DispatchQueue.main.async { MainActor.assumeIsolated { if self?.started == true { self?.access = .denied } } }
            }
        }
    }

    private func schedule() {
        timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 1
        timer = t
    }

    // MARK: Polling

    private func poll() {
        guard started, access == .ok, !polling else { return }
        polling = true
        pollCount += 1
        let known = lastRowID
        let chat = selectedChat
        let full = pollCount % 5 == 0     // reread everything every ~10 s (messages read on other devices)
        queue.async { [weak self, db] in
            do {
                let max = try db.maxRowID()
                guard max != known || full else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.polling = false; self?.pollFailures = 0 } }
                    return
                }
                var incoming = max > known ? try db.incoming(after: known) : []
                if !incoming.isEmpty { incoming = db.audible(incoming, muted: MutedChats.current()) }
                let chats = try db.conversations()
                let thread = chat.map { try? db.messages(chat: $0) } ?? nil
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.polling = false; self.pollFailures = 0
                        guard self.started else { return }
                        self.lastRowID = max
                        if self.chats != chats { self.chats = chats }
                        if let thread, self.selectedChat == chat, self.thread != thread { self.thread = thread }
                        let since = self.launchedAt
                        let fresh = incoming.filter { Self.isFresh($0.date, since: since) }
                        if let last = fresh.last { self.announce(last, count: fresh.count) }
                        if let chat, self.selectedChat == chat { self.markSeen() }
                        self.openAwaited()
                    }
                }
            } catch {
                // A query error (e.g. a busy database) is not missing permission: retry on the next cycle and give up only after
                // 10 consecutive failures.
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self else { return }
                    self.polling = false
                    self.pollFailures += 1
                    if self.started, self.pollFailures >= 10 { self.access = .denied; self.timer?.invalidate() }
                } }
            }
        }
    }

    /// Old history synced by iCloud now is not a new message. Messages received while the Mac was asleep still count:
    /// include those received after app launch, within the last 12 h.
    nonisolated static func isFresh(_ date: Date, since launch: Date, now: Date = Date()) -> Bool {
        date >= max(launch.addingTimeInterval(-600), now.addingTimeInterval(-12 * 3600))
    }

    /// Short notice text in the notch (also used by the Settings preview).
    nonisolated static func noticeDetail(text: String, count: Int, hidden: Bool) -> String {
        count > 1 ? String(localized: "\(count) messages") : hidden ? String(localized: "New message") : text
    }

    /// With Messages in front, the user is already viewing it: keep the notch quiet (if the option is enabled).
    nonisolated static func isQuiet(front bundle: String?, enabled: Bool) -> Bool {
        enabled && bundle == "com.apple.MobileSMS"
    }

    private func announce(_ m: IncomingMessage, count: Int) {
        guard Preferences.messagesEnabled,
              !Self.isQuiet(front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                            enabled: UserDefaults.standard.bool(forKey: Pref.messageQuiet)) else { return }
        let chat = chats.first { $0.id == m.chatID }
        let group = chat?.isGroup == true
        let who = displayName(for: chat) ?? displayName(handle: m.sender)
        let hidden = UserDefaults.standard.bool(forKey: Pref.messagesHideText)
        // In groups, the card identifies the sender.
        let text = group && !hidden && !m.sender.isEmpty ? "\(displayName(handle: m.sender)): \(m.text)" : m.text
        let notice = MessageNotice(chat: m.chatID, handle: m.sender, group: group, date: m.date, more: count - 1)
        LiveActivityService.shared.post(
            Self.activity(title: who, text: text, hidden: hidden, style: Preferences.messageStyle, notice: notice),
            duration: MessageStyle.duration(UserDefaults.standard.integer(forKey: Pref.messageSeconds)))
    }

    nonisolated static func activity(title: String, text: String, hidden: Bool, style: MessageStyle, notice: MessageNotice) -> LiveActivity {
        var a = LiveActivity(id: "message", kind: .message, symbol: "message.fill", tint: .green, title: title,
                             detail: noticeDetail(text: text, count: notice.more + 1, hidden: hidden),
                             progress: nil, priority: 50, target: String(notice.chat))
        a.notice = notice
        if style == .card {
            a.card = .message
            // The card shows the latest text; the count of messages received together appears beside the name.
            a.detail = hidden ? String(localized: "New message") : text
        }
        return a
    }

    // MARK: Names

    func displayName(for chat: ChatSummary?) -> String? {
        guard let chat else { return nil }
        if !chat.displayName.isEmpty { return chat.displayName }
        let people = chat.participants.isEmpty ? [chat.identifier] : chat.participants
        let names = people.map { displayName(handle: $0) }
        if names.count > 3 { return names.prefix(3).joined(separator: ", ") + " +\(names.count - 3)" }
        return names.joined(separator: ", ")
    }

    func displayName(handle: String) -> String {
        if handle.isEmpty { return String(localized: "Message") }
        return ContactNames.shared.name(for: handle) ?? Self.formatted(handle)
    }

    /// Readable Brazilian phone number; leave everything else as received.
    static func formatted(_ handle: String) -> String {
        guard handle.hasPrefix("+55") else { return handle }
        let d = handle.dropFirst(3).filter(\.isNumber)
        switch d.count {
        case 11: return "(\(d.prefix(2))) \(d.dropFirst(2).prefix(5))-\(d.suffix(4))"
        case 10: return "(\(d.prefix(2))) \(d.dropFirst(2).prefix(4))-\(d.suffix(4))"
        default: return handle
        }
    }

    // MARK: Selection and reading

    func select(_ id: Int64?) {
        selectedChat = id
        thread = []
        VoiceRecorder.shared.switchChat(to: id)
        AudioPlayback.shared.stop()
        guard let id else { return }
        composing = false
        queue.async { [weak self, db] in
            let msgs = (try? db.messages(chat: id)) ?? []
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.selectedChat == id else { return }
                    self.thread = msgs
                    self.markSeen()
                }
            }
        }
    }

    /// The conversation appeared on or left the screen.
    func threadVisible(_ visible: Bool) {
        visibleThreads = max(0, visibleThreads + (visible ? 1 : -1))
        if visible { markSeen() }
    }

    /// An onscreen conversation counts as seen: clear its badge and remove its activity. A merely selected
    /// conversation, with the notch closed or another area visible, still triggers notices.
    private func markSeen() {
        guard visibleThreads > 0, let id = selectedChat, let i = chats.firstIndex(where: { $0.id == id }), chats[i].unread > 0 else { return }
        chats[i].unread = 0
        let last = chats[i].lastRowID
        queue.async { [db] in db.seen[id] = max(db.seen[id] ?? 0, last) }
        LiveActivityService.shared.remove("message")
    }

    // MARK: Sending

    /// Send through Messages (AppleScript). macOS requests Automation permission the first time. Call `done(true)` only
    /// when Messages accepts the send: only then does the interface clear the draft.
    func send(_ text: String, done: @escaping (Bool) -> Void = { _ in }) {
        guard let chat = selected else { done(false); return }
        send(text, to: chat, done: done)
    }

    private func send(_ text: String, to chat: ChatSummary, done: @escaping (Bool) -> Void) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { done(false); return }
        deliver(Outgoing(content: .text(body), target: .chat(guid: chat.guid)), chat: chat.id, done: done)
    }

    /// Reply field: send the selected attachment first, then the text. Each disappears only once accepted.
    func reply() {
        guard !sending, let chat = selected else { return }
        let id = chat.id, typed = drafts[id] ?? ""
        let sendText: () -> Void = { [weak self] in
            guard let self, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.send(typed, to: chat) { ok in if ok, self.drafts[id] == typed { self.drafts[id] = nil } }
        }
        guard let file = attachments[id] else { sendText(); return }
        deliver(Outgoing(content: .attachment(file), target: .chat(guid: chat.guid)), chat: id) { [weak self] ok in
            guard ok, let self else { return }
            if self.attachments[id] == file { self.attachments[id] = nil }
            sendText()
        }
    }

    /// Keep the file in the conversation until the user sends it.
    func attach(_ url: URL, to chat: Int64) {
        guard AttachmentStaging.isSendable(url) else {
            sendError = (chat, String(localized: "You can only attach a file (compress folders and apps first)."))
            return
        }
        if sendError?.chat == chat { sendError = nil }
        attachments[chat] = url
    }

    func chooseFile(for chat: Int64) {
        guard !choosingFile else { return }
        choosingFile = true
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose the file to attach. It is only sent when you send it.")
        panel.prompt = String(localized: "Attach")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.choosingFile = false
                if response == .OK, let url = panel.url, self.started { self.attach(url, to: chat) }
            }
        }
    }

    /// Stop recording and send the audio to the conversation where recording started. Keep it for retry if sending
    /// fails.
    func sendVoiceNote() {
        let recorder = VoiceRecorder.shared
        guard !sending, let chat = selected, recorder.chat == chat.id, let url = recorder.stop() else { return }
        AudioPlayback.shared.stop()
        recorder.sendingStarted()
        deliver(Outgoing(content: .file(url), target: .chat(guid: chat.guid)), chat: chat.id) { recorder.sendingEnded(ok: $0) }
    }

    // MARK: New conversation

    func startCompose() {
        select(nil)
        composing = true
        query = ""
        loadArchive()
        ContactNames.shared.refreshStatus()
    }

    func endCompose() {
        composing = false
        composeTo = ""; composeText = ""; composeService = .iMessage
        if sendError?.chat == nil { sendError = nil }
    }

    /// Send the first message. If a conversation with the person exists, use it (and its service).
    func sendNew() {
        let body = composeText.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = composeTo, text = composeText
        guard !body.isEmpty, !sending, let handle = Recipient.resolve(to, in: chats + archive) else { return }
        let existing = Recipient.existingChat(handle, in: chats + archive)
        let target: Outgoing.Target = existing.map { .chat(guid: $0.guid) }
            ?? .new(handle: handle, service: handle.contains("@") ? .iMessage : composeService)
        deliver(Outgoing(content: .text(body), target: target), chat: nil) { [weak self] ok in
            // Sending may take time (Automation prompt): update the view only if it still belongs to this message.
            guard ok, let self, self.composeTo == to, self.composeText == text else { return }
            let stillHere = self.composing
            self.endCompose()
            guard stillHere else { return }
            if let existing { self.select(existing.id) } else { self.awaiting = (handle, Date().addingTimeInterval(30)) }
            self.pollNow(after: 0.8)
        }
    }

    private func openAwaited() {
        guard let wanted = awaiting else { return }
        if Date() > wanted.until { awaiting = nil; return }
        guard let chat = Recipient.existingChat(wanted.handle, in: chats) else { return }
        awaiting = nil
        // Do not pull users back if they have moved to another conversation or new message.
        if selectedChat == nil, !composing { select(chat.id) }
    }

    private func deliver(_ message: Outgoing, chat: Int64?, done: @escaping (Bool) -> Void) {
        guard !sending else { done(false); return }
        sending = true
        sendError = nil
        // Dedicated queue: AppleScript may wait a long time for the Automation prompt without blocking database reads.
        sendQueue.async { [weak self] in
            let err = message.run()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.sending = false
                    self.sendError = err.map { (chat, $0) }
                    done(err == nil)
                    if err == nil, let chat, self.selectedChat == chat { self.pollNow(after: 0.8) }
                }
            }
        }
    }

    private func pollNow(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pollCount = 4   // the next poll rereads everything
                self.poll()
            }
        }
    }

    // MARK: Permission

    static func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
    }
}
