import Foundation
import Testing
@testable import Beiral

@MainActor
struct Phase44Tests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: testSuiteName())! }

    @Test func nookDeFabricaTemPulseNoLugarDoCalendario() {
        #expect(NookLayout.defaults == [.media, .pulse, .pomodoro, .todos])
        #expect(Preferences.factory[WidgetKind.pulse.prefKey] as? Bool == true)
    }

    @Test func quemJaUsavaSemMexerFicaComONookAntigo() {
        let d = defaults()
        Preferences.migrateNook(d, existing: true)
        #expect(NookStore(defaults: d).items == NookLayout.previousDefaults)
    }

    @Test func instalacaoNovaFicaComONookDeFabrica() {
        let d = defaults()
        Preferences.migrateNook(d, existing: false)
        #expect(d.object(forKey: Pref.nookItems) == nil)
        // Na abertura seguinte o app já conta como usado: a marca impede a ordem antiga.
        Preferences.migrateNook(d, existing: true)
        #expect(NookStore(defaults: d).items == NookLayout.defaults)
    }

    @Test func fileiraGravadaNaoMudaERedefinirLevaAoNookAtual() {
        let d = defaults()
        d.set(["notes"], forKey: Pref.nookItems)
        Preferences.migrateNook(d, existing: true)
        #expect(NookStore(defaults: d).items == [.notes])
        Preferences.resetAll(d)
        Preferences.migrateNook(d, existing: true)
        #expect(NookStore(defaults: d).items == NookLayout.defaults)
    }

    @Test func oPlayerParadoOfereceOAppDaFonte() {
        #expect(MediaSource.system.inviteApp == .music && MediaSource.system.invitesYouTube)
        #expect(MediaSource.music.inviteApp == .music && !MediaSource.music.invitesYouTube)
        #expect(MediaSource.spotify.inviteApp == .spotify && !MediaSource.spotify.invitesYouTube)
    }

    @Test func aReguaSoApareceNoComecoDaFase() {
        #expect(PomodoroWidget.showsRuler(isRunning: false, started: false))
        #expect(!PomodoroWidget.showsRuler(isRunning: true, started: true))
        #expect(!PomodoroWidget.showsRuler(isRunning: false, started: true))
    }

    @Test func faseQueAcabouFechadaVoltaAComecar() {
        let now = Date()
        let saved = PomodoroService.Saved(phase: .focus, completedFocus: 0, countedOn: now,
                                          remaining: 60, endDate: now.addingTimeInterval(-1), started: true)
        #expect(PomodoroService.restore(saved, now: now, length: { _ in 900 }).saved.started == false)
    }
}
