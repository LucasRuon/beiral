import SwiftUI

/// Messages area in the open notch: conversation list on the left, conversation with quick reply on the right.
struct MessagesView: View {
    @ObservedObject private var store = MessagesStore.shared
    @ObservedObject private var contacts = ContactNames.shared
    @AppStorage(Pref.messages) private var enabled = true

    var body: some View {
        content.onAppear { contacts.refreshStatus() }
    }

    @ViewBuilder private var content: some View {
        if !enabled {
            Placeholder(symbol: "message", title: String(localized: "Messages is off"), text: String(localized: "Turn it on in Settings > Messages."))
        } else {
            switch store.access {
            case .unknown:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .denied:
                AccessCard()
            case .ok:
                HStack(spacing: 10) {
                    ChatList().frame(width: 200)
                    Group {
                        if store.composing { ComposeView() } else { ThreadView() }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

struct Placeholder: View {
    let symbol: String, title: String, text: String
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 13, weight: .semibold))
            SettingsText(text).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The Messages database requires "Full Disk Access" to open.
private struct AccessCard: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.shield").font(.system(size: 22)).foregroundStyle(.secondary)
            Text("Full Disk Access required").font(.system(size: 13, weight: .semibold))
            Text("To read your conversations, Beiral needs Full Disk Access. After turning it on, come back and click Check.")
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack {
                Button("Open System Settings") { MessagesStore.openFullDiskAccess() }
                Button("Check") { MessagesStore.shared.retryAccess() }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ChatList: View {
    @ObservedObject private var store = MessagesStore.shared

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.secondary)
                    TextField("Search", text: $store.query)
                        .textFieldStyle(.plain).font(.system(size: 11))
                    if !store.query.isEmpty {
                        Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8).frame(height: 22)
                .background(.white.opacity(0.1), in: Capsule())
                Button { store.composing ? store.endCompose() : store.startCompose() } label: {
                    Image(systemName: "square.and.pencil").font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 22)
                        .background(.white.opacity(store.composing ? 0.22 : 0.1), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("New Conversation")
            }
            list
        }
        // Search also includes conversations outside the recent list.
        .onChange(of: store.query) { old, new in if old.isEmpty, !new.isEmpty { store.loadArchive() } }
    }

    @ViewBuilder private var list: some View {
        let chats = store.listed
        if chats.isEmpty {
            if store.query.isEmpty {
                Placeholder(symbol: "message", title: String(localized: "No conversations"), text: String(localized: "Recent messages show up here."))
            } else {
                Placeholder(symbol: "magnifyingglass", title: String(localized: "Nothing found"), text: String(localized: "Search looks at name, number and the last message."))
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(chats) { chat in
                        Button { store.select(chat.id) } label: { ChatRow(chat: chat, selected: store.selectedChat == chat.id) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}

private struct ChatRow: View {
    let chat: ChatSummary
    let selected: Bool
    @ObservedObject private var store = MessagesStore.shared
    @ObservedObject private var contacts = ContactNames.shared

    var body: some View {
        let name = store.displayName(for: chat) ?? String(localized: "Conversation")
        HStack(spacing: 8) {
            Avatar(name: name, group: chat.isGroup,
                   image: chat.isGroup ? nil : contacts.photo(for: chat.identifier))
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(name).font(.system(size: 12, weight: chat.unread > 0 ? .bold : .semibold)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(Self.time(chat.date)).font(.system(size: 9)).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Text((chat.fromMe ? String(localized: "You: ") : "") + chat.snippet)
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if chat.unread > 0 { Circle().fill(Color.blue).frame(width: 8, height: 8) }
                }
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(selected ? Color.white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    static func time(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return String(localized: "Yesterday") }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.abbreviated)).firstUpper }
        return d.formatted(.dateTime.day().month(.defaultDigits))
    }
}

struct Avatar: View {
    let name: String
    var group = false
    var size: CGFloat = 26
    var image: NSImage? = nil
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [.gray.opacity(0.7), .gray.opacity(0.4)], startPoint: .top, endPoint: .bottom))
            if let image { Image(nsImage: image).resizable().scaledToFill().clipShape(Circle()) }
            else if group { Image(systemName: "person.2.fill").font(.system(size: size * 0.42)) }
            else if let i = initials { Text(i).font(.system(size: size * 0.4, weight: .semibold)) }
            else { Image(systemName: "person.fill").font(.system(size: size * 0.45)) }
        }
        .frame(width: size, height: size)
    }
    private var initials: String? {
        let letters = name.split(separator: " ").prefix(2).compactMap { $0.first(where: \.isLetter) }
        return letters.isEmpty ? nil : String(letters).uppercased()
    }
}

private struct ThreadView: View {
    @ObservedObject private var store = MessagesStore.shared
    @FocusState private var focused: Bool

    var body: some View {
        if let chat = store.selected {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text(store.displayName(for: chat) ?? String(localized: "Conversation")).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(chat.service).font(.system(size: 9)).foregroundStyle(.secondary)
                    Spacer()
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(store.thread) { m in Bubble(message: m, group: chat.isGroup).id(m.id) }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: store.thread.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
                    .onAppear { if let id = store.thread.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
                }
                if let e = store.sendError, e.chat == chat.id { SendErrorText(e.text) }
                if let file = store.attachments[chat.id] { AttachmentChip(file: file) { store.attachments[chat.id] = nil } }
                ReplyBar(chat: chat.id, draft: draft(chat.id), focused: $focused)
            }
            // Files dropped onto the conversation become attachments (outside it, drops still go to the Shelf).
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: \.isFileURL) else { return false }
                store.attach(url, to: chat.id)
                return true
            }
            // "Reply" on the card: give the field keyboard focus.
            .task(id: store.replyRequest) {
                guard store.replyRequest == chat.id else { return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                focused = true
                store.replyRequest = nil
            }
            .background(WindowPresence { store.threadVisible($0) })
            // Leaving the conversation (another area, closed notch): stop recording and audio playback.
            .onDisappear { VoiceRecorder.shared.abandon(); AudioPlayback.shared.stop() }
        } else {
            Placeholder(symbol: "bubble.left.and.bubble.right", title: String(localized: "Choose a conversation"), text: String(localized: "Read and reply without leaving what you’re doing."))
        }
    }

    private func draft(_ chat: Int64) -> Binding<String> {
        Binding(get: { store.drafts[chat] ?? "" }, set: { store.drafts[chat] = $0.isEmpty ? nil : $0 })
    }
}

/// Notify when the view enters or leaves a window. `onDisappear` is not always called when the notch window is
/// recreated.
struct WindowPresence: NSViewRepresentable {
    let onChange: (Bool) -> Void
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.onChange = onChange }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.present = false }

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        var present = false {
            didSet { if present != oldValue { onChange?(present) } }
        }
        // On the next cycle: SwiftUI is still building the view when it enters the window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.present = self.window != nil } }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct SendErrorText: View {
    let message: String
    init(_ message: String) { self.message = message }
    var body: some View { Text(message).font(.system(size: 10)).foregroundStyle(.red).lineLimit(2) }
}

/// Round button in the reply field.
struct RoundButton: View {
    let symbol: String
    let color: Color
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 26, height: 26).background(color, in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Reply field with voice notes: with no text, the button is a microphone; while recording, the bar shows the
/// recording.
private struct ReplyBar: View {
    let chat: Int64
    @Binding var draft: String
    var focused: FocusState<Bool>.Binding
    @ObservedObject private var store = MessagesStore.shared
    @ObservedObject private var voice = VoiceRecorder.shared
    @ObservedObject private var playback = AudioPlayback.shared

    private var empty: Bool { draft.trimmingCharacters(in: .whitespaces).isEmpty && store.attachments[chat] == nil }

    var body: some View {
        switch voice.chat == chat ? voice.state : .idle {
        case .idle: field
        case .failed(let why):
            VStack(spacing: 4) {
                SendErrorText(why)
                field
            }
        case .asking:
            recording { Text("Allow the microphone in the macOS notice…") }
        case .recording(let seconds):
            recording {
                Circle().fill(.red).frame(width: 7, height: 7)
                Text("Recording \(VoiceRecorder.clock(seconds))").monospacedDigit()
            }
        case .ready(let url, let seconds):
            recording {
                Button { playback.toggle(url) } label: { Image(systemName: playback.playing == url ? "stop.fill" : "play.fill") }
                    .buttonStyle(.plain)
                Text("Voice note \(VoiceRecorder.clock(seconds))").monospacedDigit()
            }
        case .sending(_, let seconds):
            recording { Text("Sending voice note \(VoiceRecorder.clock(seconds))…").monospacedDigit() }
        }
    }

    private func recording<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) {
            if !store.sending {
                RoundButton(symbol: "xmark", color: .white.opacity(0.18), help: String(localized: "Discard")) { playback.stop(); voice.cancel() }
            }
            HStack(spacing: 6) { content(); Spacer(minLength: 0) }
                .font(.system(size: 12))
                .padding(.horizontal, 10).frame(height: 26)
                .background(.white.opacity(0.1), in: Capsule())
            if voice.state != .asking {
                RoundButton(symbol: store.sending ? "ellipsis" : "arrow.up", color: .blue, help: String(localized: "Send voice note")) { store.sendVoiceNote() }
                    .disabled(store.sending)
            }
        }
    }

    private var field: some View {
        HStack(spacing: 6) {
            RoundButton(symbol: "paperclip", color: .white.opacity(0.18), help: String(localized: "Attach file")) { store.chooseFile(for: chat) }
            TextField("Reply…", text: $draft)
                .textFieldStyle(.plain).font(.system(size: 12))
                .focused(focused)
                .padding(.horizontal, 10).frame(height: 26)
                .background(.white.opacity(0.1), in: Capsule())
                .onSubmit { if !store.sending { send() } }
            if empty && !store.sending {
                RoundButton(symbol: "mic.fill", color: .white.opacity(0.18), help: String(localized: "Record voice note")) { voice.start(chat: chat) }
            } else {
                RoundButton(symbol: store.sending ? "ellipsis" : "arrow.up", color: .blue, help: String(localized: "Send"), action: send)
                    .disabled(empty || store.sending)
                    .opacity(empty ? 0.4 : 1)
            }
        }
    }

    private func send() {
        guard !empty, !store.sending else { return }
        store.reply()
    }
}

private struct AttachmentChip: View {
    let file: URL
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "paperclip").font(.system(size: 10))
            Text(file.lastPathComponent).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
            Button(action: remove) { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                .buttonStyle(.plain).help("Remove attachment")
        }
        .padding(.horizontal, 10).padding(.vertical, 3)
        .background(.white.opacity(0.14), in: Capsule())
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
