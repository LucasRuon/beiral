import Accelerate
import AVFoundation
import CoreGraphics
import ScreenCaptureKit

/// Espectro do áudio que o Mac está tocando: captura o áudio do sistema com o ScreenCaptureKit
/// (exige a permissão "Gravação de Tela e Áudio do Sistema"), faz uma FFT e entrega bandas
/// de frequência já suavizadas. Fica desligado até o usuário ativar nos Ajustes e só captura
/// enquanto há música tocando.
final class SpectrumAnalyzer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let shared = SpectrumAnalyzer()

    static let bandCount = 8
    private static let fftSize = 1024
    private static let sampleRate = 48_000.0

    private let lock = NSLock()
    private var _bands = [Float](repeating: 0, count: bandCount)
    private var _lastFrame = Date.distantPast

    private var stream: SCStream?
    private var wanted = false
    private var starting = false
    private var stoppedByUser = false   // parada pelo indicador do macOS: só volta na próxima música
    private let audioQueue = DispatchQueue(label: "Beiral.spectrum", qos: .userInteractive)

    // FFT
    private let log2n = vDSP_Length(log2(Double(fftSize)))
    private lazy var fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
    private var window = [Float](repeating: 0, count: fftSize)
    private var samples: [Float] = []
    private var bandEdges: [Int] = []

    override init() {
        super.init()
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        // Bandas espaçadas em escala logarítmica, de 60 Hz a 12 kHz.
        let binHz = Self.sampleRate / Double(Self.fftSize)
        let lo = 60.0, hi = 12_000.0
        bandEdges = (0...Self.bandCount).map { i in
            let f = lo * pow(hi / lo, Double(i) / Double(Self.bandCount))
            return max(1, Int((f / binHz).rounded()))
        }
        for i in 1..<bandEdges.count where bandEdges[i] <= bandEdges[i - 1] { bandEdges[i] = bandEdges[i - 1] + 1 }
    }

    // MARK: Permissão

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    // MARK: Estado público

    /// Há dados recentes (a captura está viva e chegando áudio).
    var isLive: Bool {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(_lastFrame) < 1.5
    }

    /// Todas as barras de uma vez, com uma só tomada do lock por quadro.
    func levels(count: Int) -> [Double] {
        lock.lock(); defer { lock.unlock() }
        let n = _bands.count
        return (0..<count).map { index in
            let start = index * n / count
            let end = max(start + 1, (index + 1) * n / count)
            var m: Float = 0
            for i in start..<min(end, n) { m = max(m, _bands[i]) }
            return Double(m)
        }
    }

    /// Nível (0...1) da barra `index` de `count`, reamostrando as bandas.
    func level(_ index: Int, of count: Int) -> Double {
        lock.lock(); defer { lock.unlock() }
        let n = _bands.count
        let start = index * n / count
        let end = max(start + 1, (index + 1) * n / count)
        var m: Float = 0
        for i in start..<min(end, n) { m = max(m, _bands[i]) }
        return Double(m)
    }

    // MARK: Ciclo de vida

    func setActive(_ on: Bool) {
        audioQueue.async { [self] in
            wanted = on
            if on { startIfNeeded() } else { stopStream() }
        }
    }

    /// Começou outra música: vale tentar de novo mesmo que o usuário tenha parado a captura.
    func resume() {
        audioQueue.async { [self] in
            guard stoppedByUser else { return }
            stoppedByUser = false
            if wanted { startIfNeeded() }
        }
    }

    static func isUserStop(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == SCStreamErrorDomain && e.code == SCStreamError.Code.userStopped.rawValue
    }

    private var retryAfter = Date.distantPast   // espera após uma falha: sem tentativa (e sem log) a cada evento

    private func startIfNeeded() {
        guard stream == nil, !starting, !stoppedByUser, Self.hasPermission, Date() >= retryAfter else { return }
        starting = true
        Task { [self] in
            defer { audioQueue.async { self.starting = false } }
            do {
                let content = try await SCShareableContent.current
                guard let display = content.displays.first else { audioQueue.async { self.retryAfter = Date().addingTimeInterval(10) }; return }
                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                let cfg = SCStreamConfiguration()
                cfg.capturesAudio = true
                cfg.excludesCurrentProcessAudio = true
                cfg.sampleRate = Int(Self.sampleRate)
                cfg.channelCount = 2
                // Só o áudio interessa: vídeo mínimo e raro, para custar quase nada.
                cfg.width = 2; cfg.height = 2
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                cfg.showsCursor = false
                let s = SCStream(filter: filter, configuration: cfg, delegate: self)
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: audioQueue)
                try await s.startCapture()
                audioQueue.async {
                    if self.wanted { self.stream = s } else { Task { try? await s.stopCapture() } }
                }
            } catch {
                NSLog("Beiral: espectro indisponível: \(error.localizedDescription)")
                audioQueue.async { self.retryAfter = Date().addingTimeInterval(10) }
            }
        }
    }

    private func stopStream() {
        guard let s = stream else { return }
        stream = nil
        samples.removeAll()
        lock.lock(); _bands = [Float](repeating: 0, count: Self.bandCount); lock.unlock()
        Task { try? await s.stopCapture() }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        audioQueue.async {
            if self.stream === stream { self.stream = nil }
            if Self.isUserStop(error) { self.stoppedByUser = true; return }
            if self.wanted {
                // Tenta de novo (ex.: a tela mudou).
                self.audioQueue.asyncAfter(deadline: .now() + 2) { self.startIfNeeded() }
            }
        }
    }

    // MARK: Processamento

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid, wanted else { return }
        try? sb.withAudioBufferList { list, _ in
            // Mistura para mono (aceita buffers separados por canal ou intercalados).
            let buffers = list.compactMap { b -> (samples: UnsafeBufferPointer<Float>, channels: Int)? in
                guard let d = b.mData?.assumingMemoryBound(to: Float.self) else { return nil }
                return (UnsafeBufferPointer(start: d, count: Int(b.mDataByteSize) / MemoryLayout<Float>.size), Int(b.mNumberChannels))
            }
            ingest(Self.mixdown(buffers))
        }
    }

    /// Média de todos os canais, venham eles em buffers separados ou intercalados no mesmo buffer.
    static func mixdown(_ buffers: [(samples: UnsafeBufferPointer<Float>, channels: Int)]) -> [Float] {
        let parts = buffers.map { (samples: $0.samples, channels: max($0.channels, 1)) }
        let total = parts.reduce(0) { $0 + $1.channels }
        guard total > 0, let frames = parts.map({ $0.samples.count / $0.channels }).min(), frames > 0 else { return [] }
        var mono = [Float](repeating: 0, count: frames)
        for p in parts {
            for c in 0..<p.channels {
                vDSP_vadd(mono, 1, p.samples.baseAddress! + c, vDSP_Stride(p.channels), &mono, 1, vDSP_Length(frames))
            }
        }
        var scale = 1 / Float(total)
        vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(frames))
        return mono
    }

    /// Recebe amostras mono (48 kHz) e atualiza as bandas.
    func ingest(_ mono: [Float]) {
        samples.append(contentsOf: mono)
        while samples.count >= Self.fftSize { analyze(); samples.removeFirst(Self.fftSize / 2) }
    }

    private func analyze() {
        let n = Self.fftSize
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(n))

        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }
        // Normaliza a magnitude (a FFT real escala por 2 e por n).
        var norm = 2 / Float(n)
        vDSP_vsmul(mags, 1, &norm, &mags, 1, vDSP_Length(n / 2))

        var fresh = [Float](repeating: 0, count: Self.bandCount)
        for b in 0..<Self.bandCount {
            let lo = bandEdges[b], hi = min(bandEdges[b + 1], n / 2)
            guard lo < hi else { continue }
            var peak: Float = 0
            vDSP_maxv(Array(mags[lo..<hi]), 1, &peak, vDSP_Length(hi - lo))
            let db = 20 * log10(max(peak, 1e-7))
            // -66 dB (quase silêncio) → 0; -12 dB → 1. Graves tocam mais forte, então o
            // agudo ganha um pouco de ganho para as barras não ficarem só à esquerda.
            let tilt = Float(b) * 1.6
            fresh[b] = min(max((db + 66 + tilt) / 54, 0), 1)
        }

        lock.lock()
        for b in 0..<Self.bandCount {
            // Ataque rápido, queda suave.
            _bands[b] = fresh[b] > _bands[b] ? _bands[b] + (fresh[b] - _bands[b]) * 0.7
                                              : _bands[b] + (fresh[b] - _bands[b]) * 0.18
        }
        _lastFrame = Date()
        lock.unlock()
    }
}
