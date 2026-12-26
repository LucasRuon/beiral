import AppKit
import SwiftUI
import ApplicationServices

enum HUDStyle: String, CaseIterable, Identifiable {
    case classic, inline
    var id: String { rawValue }
    var title: String { self == .classic ? String(localized: "Classic") : String(localized: "Inline") }
}

enum HUDKind { case volume, brightness, capsLock }

struct HUDEvent: Equatable {
    var kind: HUDKind
    /// 0...1 (volume e brilho).
    var value: Double
    var muted = false
    var capsOn = false

    var title: String {
        switch kind {
        case .volume: String(localized: "Volume")
        case .brightness: String(localized: "Brightness")
        case .capsLock: String(localized: "Caps Lock")
        }
    }

    var symbol: String {
        switch kind {
        case .volume:
            if muted || value <= 0 { return "speaker.slash.fill" }
            return value < 0.34 ? "speaker.wave.1.fill" : value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        case .brightness: return value < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .capsLock: return capsOn ? "capslock.fill" : "capslock"
        }
    }
}

/// Observa volume, brilho e Caps Lock e publica o HUD que o notch mostra.
/// Sem permissões o HUD aparece junto com o do macOS; com Acessibilidade e a opção
/// "Substituir o HUD do sistema", as teclas de mídia são interceptadas e só o notch responde.
@MainActor
final class HUDService: ObservableObject {
    static let shared = HUDService()

    @Published private(set) var event: HUDEvent?

    private var audioObserver: SystemAudio.Observer?
    private var timer: Timer?
    private var hideWork: DispatchWorkItem?
    private var lastVolume: Float?
    private var lastMuted: Bool?
    private var lastBrightness: Float?
    private var lastCaps: Bool?
    private var ticks = 0
    private let keyTap = MediaKeyTap()
    private var startedAt = Date.distantPast

    private init() {}

    /// Está mostrando algum HUD que o notch deve desenhar.
    var isShowing: Bool { event != nil && Preferences.hudEnabled }

    static var hasAccessibility: Bool { AXIsProcessTrusted() }
    static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func start() {
        guard audioObserver == nil else { return }
        lastVolume = SystemAudio.volume()
        lastMuted = SystemAudio.isMuted()
        lastBrightness = DisplayBrightness.current()
        lastCaps = Self.capsLockOn
        audioObserver = SystemAudio.observe(
            onChange: { [weak self] in MainActor.assumeIsolated { self?.volumeChanged() } },
            onDeviceChange: { [weak self] in
                MainActor.assumeIsolated {
                    // Outro dispositivo tem outro volume: só ressincroniza, sem mostrar.
                    self?.lastVolume = SystemAudio.volume()
                    self?.lastMuted = SystemAudio.isMuted()
                }
            })
        keyTap.onKey = { [weak self] key in self?.route(key: key) ?? false }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncTimer() }
        }
        syncTimer()
        syncTap()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncTap() }
        }
    }

    /// Com o HUD desligado não há o que ler: nem o timer acorda o app.
    private func syncTimer() {
        guard Preferences.hudEnabled else {
            if timer != nil { timer?.invalidate(); timer = nil; syncTap() }
            return
        }
        guard timer == nil else { return }
        startedAt = Date()
        lastBrightness = DisplayBrightness.current()
        lastCaps = Self.capsLockOn
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        syncTap()
    }

    // MARK: Publicação

    func show(_ e: HUDEvent) {
        guard Preferences.hudEnabled else { return }
        switch e.kind {
        case .volume: guard Preferences.hudVolume else { return }
        case .brightness: guard Preferences.hudBrightness else { return }
        case .capsLock: guard Preferences.hudCapsLock else { return }
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { event = e }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { self.event = nil }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    // MARK: Leituras

    private static var capsLockOn: Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
    }

    private func volumeChanged(force: Bool = false) {
        guard let v = SystemAudio.volume() else { return }
        let muted = SystemAudio.isMuted() ?? false
        defer { lastVolume = v; lastMuted = muted }
        guard force || v != lastVolume || muted != lastMuted else { return }
        show(HUDEvent(kind: .volume, value: Double(muted ? 0 : v), muted: muted))
    }

    private func tick() {
        ticks += 1
        // Reavalia a interceptação das teclas (opção ligada/desligada, permissão concedida) a cada ~2 s.
        if ticks % 8 == 0 { syncTap() }
        let warmedUp = Date().timeIntervalSince(startedAt) > 1.5
        if Preferences.hudBrightness {
            if let b = DisplayBrightness.current() {
                if let last = lastBrightness, abs(b - last) > 0.005, warmedUp, brightnessLooksUserDriven {
                    show(HUDEvent(kind: .brightness, value: Double(b)))
                }
                lastBrightness = b
            }
        } else {
            lastBrightness = nil
        }
        if Preferences.hudCapsLock {
            let caps = Self.capsLockOn
            if caps != lastCaps, warmedUp { show(HUDEvent(kind: .capsLock, value: caps ? 1 : 0, capsOn: caps)) }
            lastCaps = caps
        }
    }

    /// Brilho automático e escurecimento por inatividade também mudam o valor sem ninguém apertar tecla:
    /// só vale como "usuário mexeu" se houve tecla ou toque na última 1,5 s.
    private var brightnessLooksUserDriven: Bool {
        let t = CGEventSourceStateID.combinedSessionState
        return [CGEventType.keyDown, .flagsChanged, .leftMouseDown, .scrollWheel].contains { CGEventSource.secondsSinceLastEventType(t, eventType: $0) < 1.5 }
            || CGEventSource.secondsSinceLastEventType(t, eventType: CGEventType(rawValue: 14)!) < 1.5
    }

    private func syncTap() {
        let want = Preferences.hudEnabled && Preferences.hudReplaceSystem
        if want && Self.hasAccessibility {
            keyTap.revive()
            keyTap.start()
        } else {
            keyTap.stop()
        }
    }

    // MARK: Teclas de mídia (só com o tap ativo)

    /// Retorna true quando a tecla foi tratada aqui (o evento é consumido e o HUD do sistema não aparece).
    private var passedDown: Set<Int> = []

    /// Tecla que deixamos passar ao sistema no key-down também passa no key-up (senão o sistema recebe um "down" sem "up").
    private func route(key: MediaKeyTap.Key) -> Bool {
        let id = Int(key.code.rawValue)
        if !key.isDown { if passedDown.remove(id) != nil { return false } }
        let consumed = handle(key: key)
        if key.isDown && !consumed { passedDown.insert(id) }
        return consumed
    }

    private func handle(key: MediaKeyTap.Key) -> Bool {
        // Tipo desligado em "O que mostrar": a tecla vai para o sistema, com o HUD dele.
        switch key.code {
        case .mute, .volumeUp, .volumeDown: if !Preferences.hudVolume { return false }
        case .brightnessUp, .brightnessDown: if !Preferences.hudBrightness { return false }
        }
        switch key.code {
        case .mute:
            guard SystemAudio.volume() != nil else { return false }
            guard key.isDown else { return true }
            let muted = !(SystemAudio.isMuted() ?? false)
            guard SystemAudio.setMuted(muted) else { return false }
            volumeChanged()
            return true
        case .volumeUp, .volumeDown:
            guard let v = SystemAudio.volume() else { return false }
            // O som toca ao soltar: um por toque, mesmo com a tecla segurada.
            guard key.isDown else { VolumeFeedback.play(shift: key.shift); return true }
            let step: Float = key.fine ? 1.0 / 64 : 1.0 / 16
            let delta = key.code == .volumeUp ? step : -step
            if key.code == .volumeUp, SystemAudio.isMuted() == true { SystemAudio.setMuted(false) }
            // Alinha à grade de passos antes de somar, como o macOS faz.
            let snapped = (v / step).rounded() * step
            let target = min(max(snapped + delta, 0), 1)
            guard SystemAudio.setVolume(target) else { return false }
            // No zero silencia de verdade: em alguns aparelhos o volume 0 ainda deixa passar um fio de som.
            if target == 0 { SystemAudio.setMuted(true) }
            volumeChanged(force: true)  // no limite (100%/0%) o valor não muda, mas a tecla foi consumida: mostra assim mesmo
            return true
        case .brightnessUp, .brightnessDown:
            guard let b = DisplayBrightness.current() else { return false }
            guard key.isDown else { return true }
            let step: Float = key.fine ? 1.0 / 64 : 1.0 / 16
            let delta = key.code == .brightnessUp ? step : -step
            let snapped = (b / step).rounded() * step
            guard DisplayBrightness.set(snapped + delta) else { return false }
            let nb = DisplayBrightness.current() ?? snapped + delta
            lastBrightness = nb
            show(HUDEvent(kind: .brightness, value: Double(nb)))
            return true
        }
    }
}
