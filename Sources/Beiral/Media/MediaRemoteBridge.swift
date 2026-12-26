import Foundation

/// Lê o "Tocando agora" do sistema (qualquer player) pelo MediaRemote.
/// O framework é privado e, a partir do macOS 15.4, só processos da Apple o usam; por isso
/// uma biblioteca nossa (Helper/mediabridge.m) roda dentro do /usr/bin/perl, que é da Apple.
/// Este tipo sobe esse processo, lê as linhas JSON que ele imprime e envia os comandos.
final class MediaRemoteBridge: @unchecked Sendable {
    struct State: Sendable {
        var bundleID: String?
        var playing: Bool
        var title, artist, album: String
        var duration, elapsed, rate: Double
        var timestamp: Double?
        var artwork: Artwork
    }

    enum Artwork: Sendable, Equatable { case unchanged, none, base64(String) }

    enum Event: Sendable {
        case state(State)
        case nothing   // nada tocando (não pode se chamar `none`: num Optional viraria nil)
        case failed    // a ponte não funciona (arquivos ausentes, MediaRemote bloqueado)
    }

    private let queue = DispatchQueue(label: "Beiral.mediabridge")
    private var process: Process?
    private var buffer = Data()
    private var stopped = false
    private var restarts = 0
    private let onEvent: @Sendable (Event) -> Void

    init(onEvent: @escaping @Sendable (Event) -> Void) { self.onEvent = onEvent }

    private static var dir: URL? { Bundle.main.resourceURL?.appendingPathComponent("mediabridge") }
    static var isAvailable: Bool {
        guard let d = dir else { return false }
        return FileManager.default.fileExists(atPath: d.appendingPathComponent("libmediabridge.dylib").path)
    }

    func start() {
        queue.async { self.launch() }
    }

    func stop() {
        queue.async {
            self.stopped = true
            self.process?.terminationHandler = nil
            self.process?.terminate()
            self.process = nil
        }
    }

    /// "play", "pause", "toggle", "next", "previous" ou "seek:<segundos>".
    func send(_ command: String) {
        guard let d = Self.dir else { return }
        queue.async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            p.arguments = [d.appendingPathComponent("mediabridge.pl").path,
                           d.appendingPathComponent("libmediabridge.dylib").path, "command"]
            p.environment = ["MN_CMD": command]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
        }
    }

    private func launch() {
        guard !stopped, let d = Self.dir, Self.isAvailable else { onEvent(.failed); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [d.appendingPathComponent("mediabridge.pl").path,
                       d.appendingPathComponent("libmediabridge.dylib").path, "stream"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        buffer = Data()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard let self, !data.isEmpty else { h.readabilityHandler = nil; return }
            self.queue.async { self.consume(data) }
        }
        p.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                self.restarts += 1
                if self.restarts > 5 { self.onEvent(.failed); return }
                self.queue.asyncAfter(deadline: .now() + 2) { self.launch() }
            }
        }
        do { try p.run(); process = p } catch { onEvent(.failed) }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let ev = Self.parse(Data(line)) { restarts = 0; onEvent(ev) }
        }
    }

    static func parse(_ line: Data) -> Event? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        if o["error"] != nil { return .failed }
        if o["none"] != nil { return .nothing }
        func s(_ k: String) -> String { o[k] as? String ?? "" }
        func n(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
        let title = s("title")
        if title.isEmpty && s("artist").isEmpty { return .nothing }
        return .state(State(
            bundleID: o["bundle"] as? String, playing: (o["playing"] as? NSNumber)?.boolValue ?? false,
            title: title, artist: s("artist"), album: s("album"),
            duration: n("duration"), elapsed: n("elapsed"), rate: o["rate"] == nil ? 1 : n("rate"),
            timestamp: (o["timestamp"] as? NSNumber)?.doubleValue,
            artwork: o["artwork"] == nil ? .unchanged : (o["artwork"] as? String).map(Artwork.base64) ?? .none))
    }
}
