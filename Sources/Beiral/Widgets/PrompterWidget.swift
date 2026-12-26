import AppKit
import AVFoundation
import Speech
import SwiftUI

/// Teleprompter state: script, current word, and advance modes (fixed speed or voice).
@MainActor
final class PrompterService: ObservableObject {
    static let shared = PrompterService()

    enum Mode: CaseIterable {
        case speed, voice
        var title: String { self == .speed ? String(localized: "Speed") : String(localized: "Voice") }
    }
    enum VoiceState: Equatable { case off, starting, listening, denied(String) }

    /// `script` holds the loaded script text: keep it saved so an older app version can still open the file.
    struct Saved: Codable {
        var script: String; var wpm: Double; var fontSize: Double; var windowFontSize: Double?; var mirrored: Bool?
        var scripts: [PrompterScript]?; var selected: UUID?
    }

    @Published private(set) var library: PrompterLibrary {
        didSet {
            // Keep users in the editor if already there; a blank script opens the editor.
            if library.selected != oldValue.selected { pause(); position = 0; if library.text.isEmpty { isEditing = true } }
            if library.text != oldValue.text { reload() }
            save()
        }
    }
    /// The loaded script text.
    var script: String {
        get { library.text }
        set { library.text = newValue }
    }
    /// Countdown before scrolling (3, 2, 1); `nil` otherwise.
    @Published private(set) var countdown: Int?
    /// The latest recognized words, displayed on request.
    @Published private(set) var heard: [String] = []
    @Published var wpm: Double { didSet { save() } }
    @Published var fontSize: Double { didSet { save() } }
    @Published var mode: Mode = .speed
    /// Floating window font, separate from the notch font (the window is larger and farther from the eyes).
    @Published var windowFontSize: Double { didSet { save() } }
    /// Horizontally mirrored text for reading on teleprompter glass.
    @Published var mirrored: Bool { didSet { save() } }
    @Published var windowOpen = false
    @Published private(set) var words: [Word]
    /// Split the script into short chunks: redraw only the current chunk for each word, and scroll by chunk.
    @Published private(set) var blocks: [Block]
    @Published private(set) var position = 0
    @Published private(set) var isRunning = false
    @Published private(set) var voiceState: VoiceState = .off
    @Published var isEditing = true

    struct Word: Identifiable { let id: Int; let text: String; let key: String; let paragraph: Int }
    struct Block: Identifiable, Equatable {
        let id: Int
        let texts: [String]
        /// Index of the first word in the script.
        let start: Int
        let startsParagraph: Bool
        var end: Int { start + texts.count }
    }

    private var timer: Timer?
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var wantsVoice = false
    private var lastTranscriptCount = 0
    /// Identifies the current recognition session: ignore callbacks from old sessions.
    private var voiceSession = 0
    private var voiceFailures = 0
    private var configObserver: NSObjectProtocol?
    private var lastHeard = Date()
    /// After this long without a word, Voice mode pauses and releases the microphone.
    nonisolated static let silenceLimit: TimeInterval = 180

    private init() {
        let saved: Saved? = JSONStore.load("prompter")
        library = PrompterLibrary(scripts: saved?.scripts, selected: saved?.selected, legacy: saved?.script ?? "")
        wpm = saved?.wpm ?? 140
        fontSize = saved?.fontSize ?? 22
        windowFontSize = saved?.windowFontSize ?? 40
        mirrored = saved?.mirrored ?? false
        words = []
        blocks = []
        reload()
        // Mac locked or display off: nobody is reading, so release the microphone.
        for (center, name) in [(DistributedNotificationCenter.default() as NotificationCenter, Notification.Name("com.apple.screenIsLocked")),
                               (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, self.isRunning, self.mode == .voice { self.pause() } }
            }
        }
    }

    private func reload() {
        words = Self.tokenize(library.text)
        blocks = Self.blocks(words)
        position = min(position, words.count)
    }

    // MARK: Scripts

    func selectScript(_ id: UUID) { library.select(id) }
    @discardableResult
    func newScript() -> UUID { library.add() }
    func updateScript(_ id: UUID, name: String? = nil, text: String? = nil) { library.update(id, name: name, text: text) }
    func deleteScript(_ id: UUID) { library.delete(id) }
    func moveScripts(from: IndexSet, to: Int) { library.move(from: from, to: to) }

    private func save() {
        DelayedSaver.shared.schedule("prompter") {
            JSONStore.save(Saved(script: self.script, wpm: self.wpm, fontSize: self.fontSize,
                                 windowFontSize: self.windowFontSize, mirrored: self.mirrored,
                                 scripts: self.library.scripts, selected: self.library.selected), as: "prompter")
        }
    }

    /// Comparison key: lowercase, without accents or punctuation.
    nonisolated static func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
            .filter { $0.isLetter || $0.isNumber }
    }

    nonisolated static func tokenize(_ s: String) -> [Word] {
        var out: [Word] = []
        var paragraph = 0
        for (i, line) in s.components(separatedBy: "\n").enumerated() {
            if i > 0, line.trimmingCharacters(in: .whitespaces).isEmpty { paragraph += 1; continue }
            for w in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                out.append(Word(id: out.count, text: String(w), key: normalize(String(w)), paragraph: paragraph))
            }
        }
        return out
    }

    /// Split at paragraphs and, in long ones, at sentence endings after 25 words (or at 60 if the sentence does not
    /// end).
    nonisolated static func blocks(_ words: [Word], soft: Int = 25, hard: Int = 60) -> [Block] {
        var out: [Block] = []
        var texts: [String] = []
        var start = 0, newParagraph = true
        func flush(next: Int, paragraphEnds: Bool) {
            if !texts.isEmpty { out.append(Block(id: out.count, texts: texts, start: start, startsParagraph: newParagraph)) }
            texts = []; start = next; newParagraph = paragraphEnds
        }
        for (i, w) in words.enumerated() {
            if i > 0, words[i - 1].paragraph != w.paragraph { flush(next: i, paragraphEnds: true) }
            texts.append(w.text)
            let sentenceEnds = w.text.last.map { ".!?…".contains($0) } ?? false
            if texts.count >= hard || (texts.count >= soft && sentenceEnds) { flush(next: i + 1, paragraphEnds: false) }
        }
        flush(next: words.count, paragraphEnds: true)
        return out
    }

    /// The chunk containing word `position` (the last chunk at the end of the script).
    nonisolated static func blockIndex(_ blocks: [Block], at position: Int) -> Int {
        var lo = 0, hi = blocks.count
        while lo < hi { let mid = (lo + hi) / 2; if blocks[mid].end <= position { lo = mid + 1 } else { hi = mid } }
        return max(0, min(lo, blocks.count - 1))
    }

    var progress: Double { words.isEmpty ? 0 : Double(position) / Double(words.count) }
    var finished: Bool { !words.isEmpty && position >= words.count }

    // MARK: Control

    func play() {
        guard !words.isEmpty else { return }
        if isRunning && mode == .voice && wantsVoice { return }   // already listening
        if finished { position = 0 }
        isEditing = false
        isRunning = true
        if mode == .voice { startVoice() }
        else if UserDefaults.standard.bool(forKey: Pref.prompterCountdown) { startCountdown() }
        else { startTimer() }
    }

    private func startCountdown() {
        countdown = 3
        timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let left = self.countdown else { return }
                if left > 1 { self.countdown = left - 1 }
                else { self.countdown = nil; self.startTimer() }
            }
        }
        timer = t
    }

    func pause() {
        isRunning = false
        timer?.invalidate(); timer = nil
        countdown = nil
        stopVoice()
    }

    func toggle() { isRunning ? pause() : play() }
    func restart() { pause(); position = 0 }
    func jump(by n: Int) { position = max(0, min(words.count, position + n)) }
    func jump(to i: Int) { position = max(0, min(words.count, i)) }

    func setMode(_ m: Mode) {
        let was = isRunning
        pause()
        if case .denied = voiceState { voiceState = .off }
        mode = m
        if was { play() }
    }

    func perform(_ key: PrompterKey, inWindow: Bool) {
        switch key {
        case .toggle: toggle()
        case .restart: restart()
        case .slower: wpm = max(wpm - 10, 60)
        case .faster: wpm = min(wpm + 10, 300)
        case .up: jump(by: -10)
        case .down: jump(by: 10)
        case .size(let level):
            if inWindow { windowFontSize = Self.windowSizes[level - 1] } else { fontSize = Self.notchSizes[level - 1] }
        }
    }
    nonisolated static let notchSizes: [Double] = [18, 22, 30]
    nonisolated static let windowSizes: [Double] = [30, 40, 56]

    private func startTimer() {
        timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.01
        timer = t
        accumulator = 0
    }
    private var accumulator = 0.0
    private func tick() {
        accumulator += 0.05 * wpm / 60
        while accumulator >= 1 { accumulator -= 1; position += 1 }
        if position >= words.count { position = words.count; pause() }
    }

    // MARK: Voice

    private func startVoice() {
        voiceFailures = 0
        wantsVoice = true
        voiceState = .starting
        watchSilence()
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard status == .authorized else {
                        self.voiceState = .denied(String(localized: "No Speech Recognition permission. Allow Beiral in System Settings > Privacy & Security."))
                        self.isRunning = false; return
                    }
                    self.requestMic()
                }
            }
        }
    }

    nonisolated static func silenceExpired(last: Date, now: Date) -> Bool { now.timeIntervalSince(last) >= silenceLimit }

    /// Silence is not a recognizer failure: without this, the microphone would reopen forever.
    private func watchSilence() {
        lastHeard = Date()
        timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, !self.isRunning || Self.silenceExpired(last: self.lastHeard, now: Date()) { self.pause() }
            }
        }
        t.tolerance = 5
        timer = t
    }

    private func requestMic() {
        func go(_ ok: Bool) {
            guard wantsVoice else { return }
            if ok { beginRecognition() } else {
                voiceState = .denied(String(localized: "No microphone permission. Allow Beiral in System Settings > Privacy & Security > Microphone."))
                isRunning = false
            }
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: go(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { MainActor.assumeIsolated { go(ok) } }
            }
        default: go(false)
        }
    }

    private func beginRecognition() {
        guard wantsVoice else { return }
        let language = PrompterLanguages.chosen()
        if recognizer?.locale.identifier(.bcp47) != language { recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)) }
        let name = PrompterLanguages.name(language)
        guard let rec = recognizer, rec.isAvailable else {
            voiceState = .denied(String(localized: "Speech recognition in \(name) isn’t available right now."))
            isRunning = false; return
        }
        // Privacy: recognize audio only on the Mac. Without a local model, do not use Apple's servers.
        guard rec.supportsOnDeviceRecognition else {
            voiceState = .denied(String(localized: "On-device speech recognition in \(name) isn’t available, and Beiral doesn’t send your audio to Apple. Download the dictation language in System Settings > Keyboard > Dictation."))
            isRunning = false; return
        }
        let eng = engine ?? AVAudioEngine()
        engine = eng
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        request = req
        voiceSession += 1
        let session = voiceSession
        if configObserver == nil {
            // Changing headphones or microphones changes the engine format: restart recognition.
            configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: eng, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, self.wantsVoice { self.restartRecognition() } }
            }
        }
        lastTranscriptCount = 0
        let input = eng.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            voiceState = .denied(String(localized: "No microphone available."))
            isRunning = false; return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in req.append(buffer) }
        eng.prepare()
        do { try eng.start() } catch {
            voiceState = .denied(String(localized: "The microphone couldn’t be opened."))
            isRunning = false; return
        }
        voiceState = .listening
        task = rec.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            // "No speech detected" (1110) and cancellation (216) are normal and do not count as failures.
            let code = (error as NSError?)?.code
            let hadError = error != nil
            let failed = hadError && code != 1110 && code != 216
            let done = (result?.isFinal ?? false) || hadError
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.wantsVoice, self.voiceSession == session else { return }
                    if let text, !text.isEmpty { self.voiceFailures = 0; self.consume(transcript: text) }
                    if done {
                        if failed && (text ?? "").isEmpty { self.voiceFailures += 1 }
                        self.restartRecognition()
                    }
                }
            }
        }
    }

    /// The recognizer limits each request to ~1 min: start another without releasing the microphone.
    private func restartRecognition() {
        voiceSession += 1                 // the canceled task's callback is now ignored (does not count as a failure)
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        guard wantsVoice else { return }
        // Consecutive errors without speech: use increasing delays, then give up (avoid repeatedly opening and closing the
        // microphone).
        if voiceFailures >= 4 {
            voiceState = .denied(String(localized: "Speech recognition stopped responding. Try again in a moment."))
            wantsVoice = false; isRunning = false; return
        }
        let delay = 0.2 * pow(2.0, Double(voiceFailures))
        let session = voiceSession
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated {
            if self.wantsVoice, self.voiceSession == session { self.beginRecognition() }
        } }
    }

    private func stopVoice() {
        wantsVoice = false
        voiceSession += 1
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        if case .denied = voiceState {} else { voiceState = .off }
        heard = []
    }

    private func consume(transcript: String) {
        if UserDefaults.standard.bool(forKey: Pref.prompterShowWords) {
            heard = transcript.split(separator: " ").suffix(8).map(String.init)
        }
        let spoken = transcript.split(separator: " ").map { Self.normalize(String($0)) }.filter { !$0.isEmpty }
        guard spoken.count > lastTranscriptCount else { return }
        let fresh = spoken[lastTranscriptCount...]
        lastTranscriptCount = spoken.count
        lastHeard = Date()
        position = Self.advance(from: position, hearing: fresh, in: words)
        if position >= words.count { pause() }
    }

    /// Find each newly spoken word up to 8 words ahead, and advance to the last match.
    nonisolated static func advance(from position: Int, hearing spoken: ArraySlice<String>, in words: [Word]) -> Int {
        var p = position
        for w in spoken {
            let end = min(words.count, p + 8)
            guard p < end else { break }
            if let hit = (p..<end).first(where: { words[$0].key == w || (w.count > 3 && words[$0].key.hasPrefix(w)) }) { p = hit + 1 }
        }
        return p
    }
}

/// Teleprompter: edit the script and read it aloud, advancing at a fixed speed or following your voice.
struct PrompterWidget: View {
    @ObservedObject private var p = PrompterService.shared

    var body: some View {
        Group {
            if p.isEditing { editor } else { PrompterReader(inWindow: false) }
        }
        // With the floating window open, closing the notch does not stop reading.
        .onDisappear { if p.isRunning && !p.windowOpen { p.pause() } }
    }

    private var editor: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Script", selection: Binding(get: { p.library.selected }, set: { p.selectScript($0) })) {
                        ForEach(p.library.scripts) { Text($0.title).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("New script") { p.newScript() }
                } label: {
                    Label(p.library.current.title, systemImage: "doc.text").lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer(minLength: 0)
                Button { AppWindowController.showScripts() } label: {
                    Label("Scripts…", systemImage: "macwindow").font(.system(size: 11))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.white.opacity(0.12), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Write and organize scripts in a window")
            }
            .font(.system(size: 11, weight: .medium))
            ZStack(alignment: .topLeading) {
                TextEditor(text: $p.script)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                if p.script.isEmpty {
                    Text("Paste or write the script here. Blank lines separate paragraphs.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 12).allowsHitTesting(false)
                }
            }
            .widgetCard(padding: 4)
            HStack(spacing: 10) {
                Text("\(p.words.count) words · ~\(Self.minutes(p.words.count, p.wpm)) min")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button { p.play() } label: {
                    Label("Read", systemImage: "play.fill").font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(p.words.isEmpty ? Color.white.opacity(0.1) : Color.accentColor, in: Capsule())
                        .contentShape(Capsule())   // the entire capsule is clickable, not just the text glyphs
                }
                    .buttonStyle(.plain)
                    .disabled(p.words.isEmpty)
            }
        }
    }

    /// Reading time, with the interface's decimal separator.
    nonisolated static func minutes(_ n: Int, _ wpm: Double, language: AppLanguage = .current) -> String {
        String(format: "%.1f", locale: language.locale, Double(n) / max(wpm, 1))
    }

}

/// Reading view: scrolling text and controls. Shared by the notch and floating window.
struct PrompterReader: View {
    let inWindow: Bool
    @ObservedObject private var p = PrompterService.shared

    private var fontSize: Double { inWindow ? p.windowFontSize : p.fontSize }

    var body: some View {
        VStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(p.blocks) { b in
                            BlockText(block: b, read: min(max(p.position - b.start, 0), b.texts.count),
                                      isCurrent: b.id == currentBlock, fontSize: fontSize)
                                .equatable()
                                .id(b.id)
                        }
                    }
                    .padding(.vertical, inWindow ? 120 : 40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, inWindow ? 24 : 10)
                }
                .onChange(of: currentBlock) { _, v in
                    withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(v, anchor: .center) }
                }
                .onChange(of: fontSize) { _, _ in proxy.scrollTo(currentBlock, anchor: .center) }
                .onAppear { proxy.scrollTo(currentBlock, anchor: .center) }
            }
            .scaleEffect(x: p.mirrored ? -1 : 1, y: 1)   // text only: controls remain readable
            .widgetCard(padding: 0)
            .overlay {
                if let n = p.countdown {
                    Text("\(n)")
                        .font(.system(size: inWindow ? 90 : 44, weight: .bold, design: .rounded))
                        .padding(.horizontal, inWindow ? 40 : 20)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if p.mode == .voice && !p.heard.isEmpty {
                    Text(p.heard.joined(separator: " "))
                        .font(.system(size: 10)).lineLimit(1).truncationMode(.head)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.black.opacity(0.7), in: Capsule())
                        .padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    cornerButton("arrow.left.and.right.righttriangle.left.righttriangle.right", String(localized: "Mirror the text"), on: p.mirrored) { p.mirrored.toggle() }
                    if !inWindow {
                        cornerButton("macwindow.on.rectangle", String(localized: "Read in a floating window"), on: p.windowOpen) { PrompterWindowController.shared.toggle() }
                    }
                }
                .padding(5)
            }
            .overlay(alignment: .topLeading) {
                if p.mode == .voice, case .denied(let msg) = p.voiceState {
                    Text(msg).font(.system(size: 10)).padding(6)
                        .background(.red.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                        .padding(6).frame(maxWidth: 260)
                }
            }
            controls
        }
    }

    private var currentBlock: Int { PrompterService.blockIndex(p.blocks, at: p.position) }

    private var controls: some View {
        HStack(spacing: 6) {
            if !inWindow { roundButton("pencil", String(localized: "Edit script")) { p.pause(); p.isEditing = true } }
            roundButton("backward.end.fill", String(localized: "Back to the beginning")) { p.restart() }
            roundButton("gobackward.10", String(localized: "Back 10 words")) { p.jump(by: -10) }
            Button { p.toggle() } label: {
                Image(systemName: p.isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 30, height: 24)
                    .background(Color.accentColor, in: Capsule())
            }.buttonStyle(.plain)
            roundButton("goforward.10", String(localized: "Forward 10 words")) { p.jump(by: 10) }

            HStack(spacing: 0) {
                ForEach(PrompterService.Mode.allCases, id: \.self) { m in
                    Button { p.setMode(m) } label: {
                        Text(m.title).font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 8).frame(height: 22)
                            .background(p.mode == m ? Color.accentColor : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }
            .background(.white.opacity(0.1), in: Capsule())

            if p.mode == .speed {
                Slider(value: $p.wpm, in: 60...300, step: 5).controlSize(.mini).frame(width: inWindow ? 110 : 70)
                Text("\(Int(p.wpm)) wpm").font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            } else {
                Image(systemName: p.voiceState == .listening ? "mic.fill" : "mic.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(p.voiceState == .listening ? .green : .secondary)
                Text(voiceLabel).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "textformat.size").font(.system(size: 10)).foregroundStyle(.secondary)
            if inWindow {
                Slider(value: $p.windowFontSize, in: 18...96, step: 2).controlSize(.mini).frame(width: 90)
            } else {
                Slider(value: $p.fontSize, in: 14...40, step: 1).controlSize(.mini).frame(width: 50)
            }
        }
        .foregroundStyle(.white)
        .frame(height: 26)
    }

    private var voiceLabel: String {
        switch p.voiceState {
        case .off: String(localized: "Press ▶ and speak")
        case .starting: String(localized: "Starting…")
        case .listening: String(localized: "Listening")
        case .denied: String(localized: "No access")
        }
    }

    private func roundButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11))
                .frame(width: 24, height: 24)
                .background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain).help(help)
    }

    private func cornerButton(_ symbol: String, _ help: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 20)
                .background(on ? Color.accentColor : .black.opacity(0.6), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).help(help)
    }
}

/// A script chunk: read text (dimmed), current word (yellow), and remaining text. Because it is `Equatable`,
/// unchanged chunks are not rebuilt as reading advances.
private struct BlockText: View, Equatable {
    let block: PrompterService.Block
    /// Number of words already read in the chunk.
    let read: Int
    let isCurrent: Bool
    let fontSize: Double

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold))
            .lineSpacing(fontSize * 0.2)
            .padding(.top, block.id == 0 ? 0 : fontSize * (block.startsParagraph ? 0.7 : 0.2))
    }

    private var text: AttributedString {
        func run(_ words: ArraySlice<String>, _ color: Color) -> AttributedString {
            var s = AttributedString(words.isEmpty ? "" : words.joined(separator: " ") + " ")
            s.foregroundColor = color
            return s
        }
        let t = block.texts
        let current = isCurrent && read < t.count ? 1 : 0
        return run(t[..<read], .white.opacity(0.3)) + run(t[read..<(read + current)], .yellow) + run(t[(read + current)...], .white)
    }
}
