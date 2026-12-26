import AppKit
import ScreenCaptureKit
import Testing
@testable import Beiral

@Suite struct Phase20MediaTests {
    @Test func fallbackNaoAcordaComOsPlayersFechados() {
        #expect(NowPlayingService.fallbackDelay(running: false, playing: false) == nil)
        #expect(NowPlayingService.fallbackDelay(running: true, playing: false) == 5)
        #expect(NowPlayingService.fallbackDelay(running: true, playing: true) == 1)
    }

    @Test func espectroPrecisaDeBarrasNaTela() {
        func captures(bars: Int, locked: Bool = false, playing: Bool = true) -> Bool {
            NowPlayingService.capturesSpectrum(enabled: true, playing: playing, locked: locked, allowed: true, bars: bars)
        }
        #expect(captures(bars: 1))
        #expect(!captures(bars: 0))
        #expect(!captures(bars: 1, locked: true))
        #expect(!captures(bars: 1, playing: false))
    }

    @Test func soAParadaDoUsuarioSeguraACaptura() {
        func error(_ code: SCStreamError.Code) -> Error { NSError(domain: SCStreamErrorDomain, code: code.rawValue) }
        #expect(SpectrumAnalyzer.isUserStop(error(.userStopped)))
        #expect(!SpectrumAnalyzer.isUserStop(error(.failedToStart)))
    }

    @Test func proximasNoAleatorio() {
        #expect(ScriptRunner.parseUpcoming("shuffle") == nil)
        #expect(ScriptRunner.parseUpcoming("") == [])
        #expect(ScriptRunner.parseUpcoming("Faixa\u{1F}Artista\u{1E}") == [.init(id: 0, title: "Faixa", artist: "Artista")])
    }

    @Test func historicoAntigoNaoViraAviso() {
        let now = Date()
        let launch = now.addingTimeInterval(-86_400)
        // Chegou há uma hora, com o Mac dormindo: avisa.
        #expect(MessagesStore.isFresh(now.addingTimeInterval(-3600), since: launch, now: now))
        #expect(!MessagesStore.isFresh(now.addingTimeInterval(-13 * 3600), since: launch, now: now))
        // Histórico de antes de o app abrir.
        #expect(!MessagesStore.isFresh(now.addingTimeInterval(-3600), since: now.addingTimeInterval(-60), now: now))
    }

    @Test @MainActor func presencaSegueAJanela() async throws {
        var seen: [Bool] = []
        let probe = WindowPresence.Probe()
        probe.onChange = { seen.append($0) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(probe)
        try await Task.sleep(for: .milliseconds(50))
        probe.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(50))
        #expect(seen == [true, false])
    }
}
