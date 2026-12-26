import AppKit
import AVFoundation

/// Sons feitos em código (nada gravado vem no app): os avisos de fim e a chuva ou o ruído da pausa.
enum SoundSynth {
    static let rate = 44_100

    /// Gerador com semente: o mesmo som a cada vez.
    struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Float(state >> 40) / Float(1 << 23) - 1   // -1...1
        }
        mutating func unit() -> Float { (next() + 1) / 2 }
    }

    /// Uma nota que decai: parciais (múltiplo da frequência, peso, velocidade do decaimento).
    private static func add(_ out: inout [Float], at start: Double, frequency: Double, length: Double,
                            partials: [(Double, Float, Double)], gain: Float) {
        let first = Int(start * Double(rate)), count = Int(length * Double(rate))
        for i in 0..<count where first + i < out.count {
            let t = Double(i) / Double(rate)
            // Ataque de 4 ms e saída de 20 ms, para não estalar.
            let envelope = Float(min(t / 0.004, 1) * min((length - t) / 0.02, 1))
            var v: Float = 0
            for (multiple, weight, decay) in partials {
                v += weight * Float(sin(2 * .pi * frequency * multiple * t) * exp(-t * decay))
            }
            out[first + i] += v * envelope * gain
        }
    }

    /// `rising` falso toca as notas de cima para baixo (fim da pausa).
    static func chime(_ sound: AlarmSound, rising: Bool = true) -> [Float] {
        let notes: [Double], step: Double, length: Double, partials: [(Double, Float, Double)], seconds: Double
        switch sound {
        case .bell:
            notes = [659.3, 830.6, 987.8]; step = 0.16; length = 1.4; seconds = 1.8
            partials = [(1, 1, 3), (2.76, 0.35, 6), (5.4, 0.12, 10)]
        case .marimba:
            notes = [523.3, 659.3, 784, 1046.5]; step = 0.11; length = 0.5; seconds = 0.9
            partials = [(1, 1, 9), (3.9, 0.25, 25)]
        case .digital:
            notes = [1318.5, 1318.5, 1318.5]; step = 0.18; length = 0.11; seconds = 0.55
            partials = [(1, 1, 0.5), (3, 0.3, 0.5)]
        case .system, .none:
            return []
        }
        var out = [Float](repeating: 0, count: Int(seconds * Double(rate)))
        for (i, f) in (rising ? notes : notes.reversed()).enumerated() {
            add(&out, at: Double(i) * step, frequency: f, length: length, partials: partials, gain: 1)
        }
        return normalized(out, to: 0.7)
    }

    /// Chuva: um chiado suave que ondula, mais pingos curtos espalhados. Emenda em laço sem estalo.
    static func rain(seconds: Double, seed: UInt64 = 7) -> [Float] {
        let count = Int(seconds * Double(rate)), fade = rate / 2
        var noise = Noise(state: seed)
        var out = [Float](repeating: 0, count: count + fade)
        var low: Float = 0, lower: Float = 0, swell: Float = 0
        for i in out.indices {
            let white = noise.next()
            // Passa-faixa barato: tira o grave do ruído já abafado.
            low += 0.22 * (white - low)
            lower += 0.02 * (low - lower)
            swell += 0.00008 * (noise.next() - swell)
            out[i] = (low - lower) * (0.55 + min(abs(swell) * 18, 0.25))
        }
        for _ in 0..<Int(seconds * 55) {
            let at = Int(noise.unit() * Float(out.count - 1))
            let frequency = 1200 + Double(noise.unit()) * 3800
            let loud = 0.03 + noise.unit() * noise.unit() * 0.22
            for i in 0..<Int(0.012 * Double(rate)) where at + i < out.count {
                let t = Double(i) / Double(rate)
                out[at + i] += Float(sin(2 * .pi * frequency * t) * exp(-t * 380)) * loud
            }
        }
        return normalized(looped(out, fade: fade), to: 0.5)
    }

    /// Ruído marrom: grave e contínuo, para o foco.
    static func brown(seconds: Double, seed: UInt64 = 11) -> [Float] {
        let count = Int(seconds * Double(rate)), fade = rate / 2
        var noise = Noise(state: seed)
        var out = [Float](repeating: 0, count: count + fade)
        var v: Float = 0
        for i in out.indices {
            v = (v + 0.02 * noise.next()) * 0.998
            out[i] = v
        }
        return normalized(looped(out, fade: fade), to: 0.5)
    }

    /// Mistura a sobra do fim no começo (potência constante): a última amostra continua na primeira.
    private static func looped(_ s: [Float], fade: Int) -> [Float] {
        let count = s.count - fade
        var out = Array(s[0..<count])
        for i in 0..<fade {
            let t = Float(i) / Float(fade)
            out[i] = s[i] * t.squareRoot() + s[count + i] * (1 - t).squareRoot()
        }
        return out
    }

    private static func normalized(_ s: [Float], to peak: Float) -> [Float] {
        let max = s.reduce(0) { Swift.max($0, abs($1)) }
        return max > 0 ? s.map { $0 * peak / max } : s
    }

    /// WAV mono de 16 bits.
    static func wav(_ samples: [Float]) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func text(_ s: String) { data.append(contentsOf: s.utf8) }
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(36 + samples.count * 2); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        text("data"); u32(samples.count * 2)
        for s in samples {
            withUnsafeBytes(of: Int16(Swift.max(-1, Swift.min(1, s)) * 32767).littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}

/// O aviso de fim do timer e das fases do Pomodoro.
enum AlarmSound: String, CaseIterable, Identifiable {
    case bell, marimba, digital, system, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bell: String(localized: "Bell")
        case .marimba: String(localized: "Marimba")
        case .digital: String(localized: "Digital")
        case .system: String(localized: "Glass (macOS)")
        case .none: String(localized: "No sound")
        }
    }

    static var current: AlarmSound { AlarmSound(rawValue: UserDefaults.standard.string(forKey: Pref.timerSound) ?? "") ?? .bell }

    @MainActor private static var playing: NSSound?

    @MainActor func play(rising: Bool = true) {
        Self.playing?.stop()
        switch self {
        case .none: Self.playing = nil
        case .system: Self.playing = NSSound(named: "Glass")
        default: Self.playing = NSSound(data: SoundSynth.wav(SoundSynth.chime(self, rising: rising)))
        }
        Self.playing?.play()
    }
}

/// Som contínuo de uma fase do Pomodoro.
enum AmbientSound: String, CaseIterable, Identifiable {
    case off, rain, brown
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: String(localized: "None")
        case .rain: String(localized: "Rain")
        case .brown: String(localized: "Brown noise")
        }
    }

    static func saved(_ key: String, _ d: UserDefaults = .standard) -> AmbientSound {
        AmbientSound(rawValue: d.string(forKey: key) ?? "") ?? .off
    }

    /// O que deve estar tocando: só com o Pomodoro rodando, e cada fase com o som dela.
    static func wanted(running: Bool, focus: Bool, _ d: UserDefaults = .standard) -> AmbientSound {
        running ? saved(focus ? Pref.pomoFocusSound : Pref.pomoBreakSound, d) : .off
    }
}

/// Toca o som da fase em laço. O trecho é gerado uma vez, fora da thread principal.
@MainActor
final class AmbientPlayer {
    static let shared = AmbientPlayer()

    private var current = AmbientSound.off
    private var player: AVAudioPlayer?

    func play(_ sound: AmbientSound) {
        let volume = Float(min(max(UserDefaults.standard.double(forKey: Pref.ambientVolume), 0), 1))
        guard sound != current else {
            player?.volume = volume
            // Depois de o Mac dormir o laço pode ter parado.
            if let player, !player.isPlaying { player.play() }
            return
        }
        current = sound
        player?.stop()
        player = nil
        guard sound != .off else { return }
        Task.detached(priority: .userInitiated) {
            let data = SoundSynth.wav(sound == .rain ? SoundSynth.rain(seconds: 12) : SoundSynth.brown(seconds: 12))
            await AmbientPlayer.shared.start(data, sound)
        }
    }

    private func start(_ data: Data, _ sound: AmbientSound) {
        // Trocou ou parou enquanto o trecho era gerado.
        guard current == sound, player == nil, let p = try? AVAudioPlayer(data: data) else { return }
        p.numberOfLoops = -1
        p.volume = Float(UserDefaults.standard.double(forKey: Pref.ambientVolume))
        p.play()
        player = p
    }
}
