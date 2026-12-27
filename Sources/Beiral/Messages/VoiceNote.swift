import AVFoundation
import Foundation

/// Record voice notes to send through Messages (AAC in .m4a, which iPhone plays inline in the conversation). Sent
/// as an audio file: AppleScript cannot create a Messages "audio message".
@MainActor
final class VoiceRecorder: ObservableObject {
    static let shared = VoiceRecorder()
    static let limit: TimeInterval = 300

    enum State: Equatable {
        case idle
        /// Waiting for a response to the microphone prompt.
        case asking
        case recording(seconds: Int)
        /// Stopped at the time limit or sending failed: waiting to send or discard.
        case ready(URL, seconds: Int)
        /// Messages is reading the file: do not delete it.
        case sending(URL, seconds: Int)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    /// Conversation being recorded for: never send the note to another one.
    private(set) var chat: Int64?
    private var recorder: AVAudioRecorder?
    private var timer: Timer?

    /// Recording (or requesting microphone access): keep the notch open.
    var holdsNotch: Bool {
        switch state {
        case .asking, .recording: true
        default: false
        }
    }

    /// Messages is sandboxed and only attaches files from a few folders; ~/Pictures is one of them.
    nonisolated static var folder: URL {
        if MessagesDB.isTestDatabase {
            return URL(fileURLWithPath: MessagesDB.defaultPath).deletingLastPathComponent().appendingPathComponent("Notas de voz")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Beiral")
    }

    /// Delete old recordings: Messages has already copied sent ones to its own folder. Voice notes left in the folder
    /// under the old name are temporary too.
    nonisolated static func sweepLegacy() {
        guard !MessagesDB.isTestDatabase else { return }
        sweep(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/\(Rename.oldName)"))
    }

    nonisolated static func sweep(_ folder: URL = folder, olderThan age: TimeInterval = 86400) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        // Notes recorded in either language are swept, whatever the interface speaks now.
        let prefixes = [prefix(.english), prefix(.portuguese)]
        for f in files where prefixes.contains(where: { isOurs(f.lastPathComponent, prefix: $0) }) {
            // Only a regular file can be a recording: a folder or a link with the same name is not ours to delete.
            let values = try? f.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            if values?.isRegularFile == true, let date = values?.contentModificationDate,
               Date().timeIntervalSince(date) > age { try? FileManager.default.removeItem(at: f) }
        }
        // The folder exists only while it contains something.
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

    /// Stopped recordings from other conversations, each waiting in its own conversation.
    private var parked: [Int64: (url: URL, seconds: Int)] = [:]

    private func park() {
        guard case .ready(let url, let seconds) = state, let chat else { return }
        parked[chat] = (url, seconds)
        self.chat = nil
        state = .idle
    }

    /// Conversation changed: stop recording in the previous one, save stopped recordings, and restore this one's
    /// recording.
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

    /// Messages disabled: delete everything unsent.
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
                    // Canceled while the prompt was onscreen: do not record.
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
            _ = stop()      // reached the limit
        }
    }

    /// Stop recording and return the file (or `nil` if nothing is worth sending).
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

    /// View left: stop recording. A recording already stopped (time limit, failed send) waits in the conversation.
    func abandon() {
        if holdsNotch { cancel() }
    }

    /// Discard whatever is present.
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

    /// Success: reset without deleting the file, which Messages may still be copying. Failure: the recording waits
    /// again.
    func sendingEnded(ok: Bool) {
        guard case .sending(let url, let seconds) = state else { return }
        if ok { chat = nil; state = .idle } else { state = .ready(url, seconds: seconds) }
    }

    static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }
}

/// Play a received voice note (or one just recorded). One at a time.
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
