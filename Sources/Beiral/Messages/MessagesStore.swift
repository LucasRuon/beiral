import AppKit
import Combine
import SwiftUI

/// Mensagens do iMessage/SMS lidas do banco do app Mensagens, com resposta rápida pelo próprio app Mensagens.
@MainActor
final class MessagesStore: ObservableObject {
    static let shared = MessagesStore()

    enum Access: Equatable { case unknown, ok, denied }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var chats: [ChatSummary] = []
    @Published private(set) var thread: [ChatMessage] = []
    @Published var selectedChat: Int64?
    /// Respostas começadas e não enviadas, por conversa (só na memória: o notch pode fechar sem perdê-las).
    @Published var drafts: [Int64: String] = [:]
    /// Arquivo escolhido e ainda não enviado, por conversa.
    @Published var attachments: [Int64: URL] = [:]
    /// "Responder" no cartão: a conversa cujo campo deve pegar o teclado.
    @Published var replyRequest: Int64?
    /// A janela de escolher arquivo está aberta: o notch espera.
    @Published private(set) var choosingFile = false
    /// Telas mostrando a conversa escolhida agora.
    private var visibleThreads = 0
    /// Falha do último envio, presa a de onde ele saiu (`chat == nil` = conversa nova).
    @Published private(set) var sendError: (chat: Int64?, text: String)?
    @Published private(set) var sending = false
    /// Todas as conversas, lidas quando se busca ou se começa uma conversa nova.
    @Published private(set) var archive: [ChatSummary] = []
    @Published var query = ""
    /// Conversa nova em andamento (guardada aqui para o notch poder fechar sem perder o que foi escrito).
    @Published var composing = false
    @Published var composeTo = ""
    @Published var composeText = ""
    @Published var composeService = SendService.iMessage
    /// Enviou a primeira mensagem: abre a conversa assim que ela aparecer no banco.
    private var awaiting: (handle: String, until: Date)?

    private let db = MessagesDB()
    private let queue = DispatchQueue(label: "beiral.messages", qos: .utility)
    private let sendQueue = DispatchQueue(label: "beiral.messages.send", qos: .userInitiated)
    private var timer: Timer?
    private var lastRowID: Int64 = 0
    private let launchedAt = Date()
    private var started = false
    private var pollCount = 0
    private var polling = false          // há um poll em andamento (evita anunciar a mesma mensagem duas vezes)
    private var pollFailures = 0
    private var defaultsObserver: Any?
    private var contactsSink: AnyCancellable?

    var unreadTotal: Int { chats.reduce(0) { $0 + $1.unread } }
    var selected: ChatSummary? { chats.first { $0.id == selectedChat } ?? archive.first { $0.id == selectedChat } }

    /// O que a lista mostra: as recentes ou o resultado da busca, que alcança também as antigas.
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

    /// Lê todas as conversas, para a busca e para achar a que já existe com um destinatário.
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
            // As gravações vencem em um dia mesmo com o app aberto há semanas ou com as Mensagens desligadas.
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
            // Um envio em andamento ainda está lendo a cópia: a limpeza de hora em hora pega depois.
            if !sending { AttachmentStaging.sweep(olderThan: -1) }
            ContactNames.shared.syncPhotos()
            LiveActivityService.shared.remove("message")
        }
    }

    /// Tenta abrir o banco (de novo, depois do usuário conceder o acesso total ao disco).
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

    // MARK: Consulta periódica

    private func poll() {
        guard started, access == .ok, !polling else { return }
        polling = true
        pollCount += 1
        let known = lastRowID
        let chat = selectedChat
        let full = pollCount % 5 == 0     // a cada ~10 s relê tudo (leituras feitas em outros aparelhos)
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
                // Erro de consulta (banco ocupado, por exemplo) não é falta de permissão: tenta de novo no próximo ciclo
                // e só desiste depois de 10 falhas seguidas.
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self else { return }
                    self.polling = false
                    self.pollFailures += 1
                    if self.started, self.pollFailures >= 10 { self.access = .denied; self.timer?.invalidate() }
                } }
            }
        }
    }

    /// Histórico antigo que o iCloud sincroniza agora não é mensagem nova. O que chegou com o Mac
    /// dormindo continua sendo: vale o que veio depois de o app abrir, nas últimas 12 h.
    nonisolated static func isFresh(_ date: Date, since launch: Date, now: Date = Date()) -> Bool {
        date >= max(launch.addingTimeInterval(-600), now.addingTimeInterval(-12 * 3600))
    }

    /// Texto curto do aviso no notch (o mesmo da prévia dos Ajustes).
    nonisolated static func noticeDetail(text: String, count: Int, hidden: Bool) -> String {
        count > 1 ? String(localized: "\(count) messages") : hidden ? String(localized: "New message") : text
    }

    /// Com o app Mensagens na frente você já está vendo: o notch fica quieto (se a opção estiver ligada).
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
        // No grupo, o cartão diz quem falou.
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
            // O cartão mostra o último texto; quantas vieram junto aparece ao lado do nome.
            a.detail = hidden ? String(localized: "New message") : text
        }
        return a
    }

    // MARK: Nomes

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

    /// Telefone brasileiro legível; o resto fica como veio.
    static func formatted(_ handle: String) -> String {
        guard handle.hasPrefix("+55") else { return handle }
        let d = handle.dropFirst(3).filter(\.isNumber)
        switch d.count {
        case 11: return "(\(d.prefix(2))) \(d.dropFirst(2).prefix(5))-\(d.suffix(4))"
        case 10: return "(\(d.prefix(2))) \(d.dropFirst(2).prefix(4))-\(d.suffix(4))"
        default: return handle
        }
    }

    // MARK: Seleção e leitura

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

    /// A conversa entrou ou saiu da tela.
    func threadVisible(_ visible: Bool) {
        visibleThreads = max(0, visibleThreads + (visible ? 1 : -1))
        if visible { markSeen() }
    }

    /// Conversa na tela conta como vista: zera o selo dela e tira a atividade. A que só ficou escolhida, com o
    /// notch fechado ou em outra área, segue avisando.
    private func markSeen() {
        guard visibleThreads > 0, let id = selectedChat, let i = chats.firstIndex(where: { $0.id == id }), chats[i].unread > 0 else { return }
        chats[i].unread = 0
        let last = chats[i].lastRowID
        queue.async { [db] in db.seen[id] = max(db.seen[id] ?? 0, last) }
        LiveActivityService.shared.remove("message")
    }

    // MARK: Enviar

    /// Envia pelo app Mensagens (AppleScript). A primeira vez o macOS pede permissão de Automação.
    /// `done(true)` só quando o Mensagens aceitou o envio: a interface só apaga o rascunho nesse caso.
    func send(_ text: String, done: @escaping (Bool) -> Void = { _ in }) {
        guard let chat = selected else { done(false); return }
        send(text, to: chat, done: done)
    }

    private func send(_ text: String, to chat: ChatSummary, done: @escaping (Bool) -> Void) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { done(false); return }
        deliver(Outgoing(content: .text(body), target: .chat(guid: chat.guid)), chat: chat.id, done: done)
    }

    /// O campo de resposta: o anexo escolhido vai primeiro, depois o texto. Cada um só some quando foi aceito.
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

    /// Guarda o arquivo na conversa; só sai quando você mandar.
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

    /// Encerra a gravação e manda o áudio para a conversa em que ela começou. Se falhar, fica para tentar de novo.
    func sendVoiceNote() {
        let recorder = VoiceRecorder.shared
        guard !sending, let chat = selected, recorder.chat == chat.id, let url = recorder.stop() else { return }
        AudioPlayback.shared.stop()
        recorder.sendingStarted()
        deliver(Outgoing(content: .file(url), target: .chat(guid: chat.guid)), chat: chat.id) { recorder.sendingEnded(ok: $0) }
    }

    // MARK: Conversa nova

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

    /// Manda a primeira mensagem. Se já existe uma conversa com a pessoa, usa a dela (e o serviço dela).
    func sendNew() {
        let body = composeText.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = composeTo, text = composeText
        guard !body.isEmpty, !sending, let handle = Recipient.resolve(to, in: chats + archive) else { return }
        let existing = Recipient.existingChat(handle, in: chats + archive)
        let target: Outgoing.Target = existing.map { .chat(guid: $0.guid) }
            ?? .new(handle: handle, service: handle.contains("@") ? .iMessage : composeService)
        deliver(Outgoing(content: .text(body), target: target), chat: nil) { [weak self] ok in
            // O envio pode demorar (aviso de Automação): só mexe na tela se ela ainda é a desta mensagem.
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
        // Quem já foi para outra conversa ou outra mensagem nova não é puxado de volta.
        if selectedChat == nil, !composing { select(chat.id) }
    }

    private func deliver(_ message: Outgoing, chat: Int64?, done: @escaping (Bool) -> Void) {
        guard !sending else { done(false); return }
        sending = true
        sendError = nil
        // Fila própria: o AppleScript pode esperar o aviso de Automação por muito tempo e não trava a leitura do banco.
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
                self.pollCount = 4   // o próximo poll relê tudo
                self.poll()
            }
        }
    }

    // MARK: Permissão

    static func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
    }
}
