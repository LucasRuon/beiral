import CoreGraphics
import Foundation

/// Uma gravação em trechos: começar, pausar, retomar, reiniciar e parar, um pedido de cada vez
/// (cliques seguidos não se atropelam). Não mexe na tela: quem faz isso é o `RecordingController`.
@MainActor
final class RecordingSession {
    enum Phase: Equatable { case idle, recording, paused, stopped }

    let folder: RecordingFolder
    private(set) var phase = Phase.idle
    private let makeRecorder: (URL) -> SegmentRecorder
    private let trash: (URL) -> Void
    private let now: () -> Date
    private var recorder: SegmentRecorder?
    private var segmentURL: URL?
    private var nextSegment = 1
    private var accumulated: TimeInterval = 0
    private var segmentStart: Date?
    private var tail = Task<Void, Never> {}
    /// A gravação parou sozinha.
    var onFailure: ((Error) -> Void)?

    init(folder: RecordingFolder, makeRecorder: @escaping (URL) -> SegmentRecorder,
         trash: @escaping (URL) -> Void = { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
         now: @escaping () -> Date = Date.init) {
        self.folder = folder
        self.makeRecorder = makeRecorder
        self.trash = trash
        self.now = now
    }

    /// Tempo gravado, sem contar as pausas.
    var elapsed: TimeInterval { accumulated + (segmentStart.map { now().timeIntervalSince($0) } ?? 0) }

    func include(_ windows: Set<CGWindowID>) async { await recorder?.include(windows) }

    func start() async throws {
        try await serial { [self] in
            guard phase == .idle else { return }
            try await beginSegment()
        }
    }

    func pause() async throws {
        try await serial { [self] in
            guard phase == .recording else { return }
            phase = .paused
            await endSegment()
        }
    }

    func resume() async throws {
        try await serial { [self] in
            guard phase == .paused else { return }
            try await beginSegment()
        }
    }

    /// Joga o gravado na Lixeira (dá para buscar de volta) e começa de novo.
    func restart() async throws {
        try await serial { [self] in
            guard phase == .recording || phase == .paused else { return }
            await endSegment()
            folder.segments.forEach(trash)
            accumulated = 0
            phase = .paused
            try await beginSegment()
        }
    }

    func stop() async {
        try? await serial { [self] in
            guard phase != .stopped else { return }
            phase = .stopped
            await endSegment()
        }
    }

    private func serial(_ work: @escaping @MainActor () async throws -> Void) async throws {
        let previous = tail
        let next = Task { @MainActor () -> Result<Void, Error> in
            await previous.value
            do { try await work(); return .success(()) } catch { return .failure(error) }
        }
        tail = Task { _ = await next.value }
        try await next.value.get()
    }

    private func beginSegment() async throws {
        let url = folder.segmentURL(nextSegment)
        let recorder = makeRecorder(url)
        segmentURL = url
        nextSegment += 1
        recorder.onFailure = { [weak self, weak recorder] error in
            guard let self, recorder === self.recorder, self.phase == .recording else { return }
            self.onFailure?(error)
        }
        self.recorder = recorder
        do {
            try await recorder.start()
        } catch {
            self.recorder = nil
            throw error
        }
        segmentStart = now()
        phase = .recording
    }

    private func endSegment() async {
        let length = segmentStart.map { now().timeIntervalSince($0) }
        accumulated += length ?? 0
        segmentStart = nil
        let current = recorder
        recorder = nil
        // Um trecho que falhou ao fechar fica na pasta: o que abrir entra no resultado.
        try? await current?.stop()
        // Retomar e pausar quase no mesmo instante deixa um arquivo sem nada dentro: não é um trecho perdido.
        if let url = segmentURL, let length, length < 0.5, !(await RecordingAssembly.isPlayable(url)) {
            try? FileManager.default.removeItem(at: url)
        }
        segmentURL = nil
    }
}
