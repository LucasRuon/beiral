import AVFoundation
import Foundation

/// Gravação de nota de voz para enviar pelo Mensagens (AAC em .m4a, que o iPhone toca na própria conversa).
/// Vai como arquivo de áudio: o AppleScript não cria a "mensagem de áudio" do app Mensagens.
@MainActor
final class VoiceRecorder: ObservableObject {
    static let shared = VoiceRecorder()
    static let limit: TimeInterval = 300

    enum State: Equatable {
        case idle
        /// Esperando a resposta do aviso de microfone.
        case asking
        case recording(seconds: Int)
        /// Parou no limite de tempo ou o envio falhou: esperando enviar ou descartar.
        case ready(URL, seconds: Int)
        /// O Mensagens está lendo o arquivo: ninguém o apaga.
        case sending(URL, seconds: Int)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    /// Conversa para a qual se está gravando: a nota nunca vai para outra.
    private(set) var chat: Int64?
    private var recorder: AVAudioRecorder?
    private var timer: Timer?

    /// Gravando (ou pedindo o microfone): o notch fica aberto.
    var holdsNotch: Bool {
        switch state {
        case .asking, .recording: true
        default: false
        }
    }

    /// O app Mensagens roda em sandbox e só anexa arquivos de poucas pastas; ~/Pictures é uma delas.
    nonisolated static var folder: URL {
        if MessagesDB.isTestDatabase {
            return URL(fileURLWithPath: MessagesDB.defaultPath).deletingLastPathComponent().appendingPathComponent("Notas de voz")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Beiral")
    }

    /// Apaga gravações antigas: o Mensagens já copiou as enviadas para a pasta dele.
    /// As notas de voz que ficaram na pasta do nome antigo também são passageiras.
    nonisolated static func sweepLegacy() {
        guard !MessagesDB.isTestDatabase else { return }
        sweep(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/\(Rename.oldName)"))
    }

    nonisolated static func sweep(_ folder: URL = folder, olderThan age: TimeInterval = 86400) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        // Notes recorded in either language are swept, whatever the interface speaks now.
        let prefixes = [prefix(.english), prefix(.portuguese)]
        for f in files where prefixes.contains(where: { isOurs(f.lastPathComponent, prefix: $0) }) {
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, Date().timeIntervalSince(date) > age { try? FileManager.default.removeItem(at: f) }
        }
        // A pasta só existe enquanto há algo nela.
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Only the exact name Beiral writes: the folder is shared with captures, and a person may keep their own
    /// "Voice note meeting.m4a" there.
    nonisolated static func isOurs(_ name: String, prefix: String) -> Bool {
        name.hasPrefix(prefix)
            && name.dropFirst(prefix.count).wholeMatch(of: #/\d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2}\.m4a/#) != nil
    }

    /// Start of a note's file name. Whoever receives the note sees it, so it follows the interface language.
    nonisolated static func prefix(_ language: AppLanguage = .current) -> String {
        language == .portuguese ? "Nota de voz " : "Voice note "
    }

    /// Gravações paradas de outras conversas, esperando cada uma na sua.
    private var parked: [Int64: (url: URL, seconds: Int)] = [:]

    private func park() {
        guard case .ready(let url, let seconds) = state, let chat else { return }
        parked[chat] = (url, seconds)
        self.chat = nil
        state = .idle
    }

    /// Trocou de conversa: para de gravar na anterior, guarda o que estava parado e traz o que é desta.
    func switchChat(to id: Int64?) {
        if case .sending = state { return }
        if chat == id, id != nil { return }
        abandon()
        park()
        chat = nil
        state = .idle
        guard let id, let note = parked.removeValue(forKey: id),
              FileManager.default.fileExists(atPath: note.url.path) else { return }
        chat = id
        state = .ready(note.url, seconds: note.seconds)
    }

    /// Mensagens desligadas: apaga tudo o que não foi enviado.
    func discardAll() {
        cancel()
        for note in parked.values { try? FileManager.default.removeItem(at: note.url) }
        parked = [:]
    }

    func start(chat: Int64) {
        if case .sending = state { return }
        park()
        cancel()
        self.chat = chat
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: record()
        case .notDetermined:
            state = .asking
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    // Cancelado enquanto o aviso estava na tela: não grava.
                    let r = VoiceRecorder.shared
                    guard r.state == .asking, r.chat == chat else { return }
                    if ok { r.record() } else { r.state = .failed(Self.denied) }
                } }
            }
        default: state = .failed(Self.denied)
        }
    }

    private static let denied = String(localized: "No microphone access: allow it in System Settings > Privacy & Security > Microphone.")

    private func record() {
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Self.sweep(folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = folder.appendingPathComponent(Self.prefix() + stamp.string(from: Date()) + ".m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
        guard let r = try? AVAudioRecorder(url: url, settings: settings), r.record(forDuration: Self.limit) else {
            state = .failed(String(localized: "Couldn’t record. Is a microphone connected?"))
            return
        }
        recorder = r
        state = .recording(seconds: 0)
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { VoiceRecorder.shared.tick() }
        }
        timer?.tolerance = 0.1
    }

    private var seconds = 0

    private func tick() {
        guard let r = recorder, case .recording = state else { return }
        if r.isRecording {
            seconds = Int(r.currentTime)
            state = .recording(seconds: seconds)
        } else {
            _ = stop()      // chegou ao limite
        }
    }

    /// Encerra a gravação e devolve o arquivo (ou `nil` se não há nada que valha enviar).
    @discardableResult
    func stop() -> URL? {
        if case .ready(let url, _) = state { return url }
        guard let r = recorder else { return nil }
        let url = r.url
        let duration = max(Int(r.currentTime.rounded()), seconds)
        r.stop()
        timer?.invalidate(); timer = nil
        recorder = nil
        seconds = 0
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0 else { try? FileManager.default.removeItem(at: url); state = .idle; return nil }
        state = .ready(url, seconds: duration)
        return url
    }

    /// A tela saiu: para de gravar. Uma gravação já parada (limite, envio que falhou) fica esperando na conversa.
    func abandon() {
        if holdsNotch { cancel() }
    }

    /// Descarta o que houver.
    func cancel() {
        if case .sending = state { return }
        if let r = recorder { r.stop(); r.deleteRecording() }
        if case .ready(let url, _) = state { try? FileManager.default.removeItem(at: url) }
        recorder = nil
        timer?.invalidate(); timer = nil
        seconds = 0
        chat = nil
        state = .idle
    }

    func sendingStarted() {
        if case .ready(let url, let seconds) = state { state = .sending(url, seconds: seconds) }
    }

    /// Deu certo: volta ao começo sem apagar o arquivo, que o Mensagens ainda pode estar copiando.
    /// Falhou: a gravação volta a esperar.
    func sendingEnded(ok: Bool) {
        guard case .sending(let url, let seconds) = state else { return }
        if ok { chat = nil; state = .idle } else { state = .ready(url, seconds: seconds) }
    }

    static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }
}

/// Toca uma nota de voz recebida (ou a que acabou de ser gravada). Uma por vez.
@MainActor
final class AudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = AudioPlayback()
    @Published private(set) var playing: URL?
    @Published private(set) var failed: URL?
    private var player: AVAudioPlayer?

    func toggle(_ url: URL) {
        if playing == url { stop(); return }
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else { failed = url; return }
        p.delegate = self
        guard p.play() else { failed = url; return }
        player = p
        playing = url
        failed = nil
    }

    func stop() {
        player?.stop()
        player = nil
        if playing != nil { playing = nil }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { MainActor.assumeIsolated { AudioPlayback.shared.stop() } }
    }
}
