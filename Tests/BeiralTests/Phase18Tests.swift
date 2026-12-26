import AppKit
import Testing
@testable import Beiral

@Suite struct LockScreenTests {
    @Test @MainActor func semAAPIPrivadaNaoHaEspaco() {
        #expect(SkyLightSpace(library: "/nao/existe") == nil)
        // Biblioteca que abre mas não tem as funções.
        #expect(SkyLightSpace(library: "/usr/lib/libSystem.B.dylib") == nil)
    }

    @Test func soApareceBloqueadoELigado() {
        func show(enabled: Bool = true, locked: Bool = true, preview: Bool = false, asleep: Bool = false, inactive: Bool = false) -> Bool {
            LockScreenOverlay.shouldPresent(enabled: enabled, locked: locked, preview: preview, asleep: asleep, inactive: inactive)
        }
        #expect(show())
        #expect(!show(enabled: false))
        #expect(!show(locked: false))
        #expect(!show(asleep: true))
        #expect(!show(inactive: true))
        #expect(show(enabled: false, locked: false, preview: true))
    }

    @Test func cartoesCentradosEntreASenhaEORelogio() {
        let screen = CGRect(x: 1728, y: -100, width: 1920, height: 1080)
        let f = LockLayoutMath.cards(in: screen, position: LockLayoutMath.defaultPosition, wide: false)
        #expect(f.midX == screen.midX)
        #expect(f.minY >= screen.minY + screen.height * 0.2)
        #expect(f.maxY <= screen.maxY - screen.height * 0.17)
    }

    private func event(_ id: Int, from: TimeInterval, to: TimeInterval, allDay: Bool = false, now: Date) -> DayEvent {
        DayEvent(id: id, title: "E\(id)", start: now.addingTimeInterval(from), end: now.addingTimeInterval(to), isAllDay: allDay, color: nil)
    }

    @Test func proximoCompromissoIgnoraDiaInteiroEOQueAcabou() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let events = [event(1, from: -7200, to: -3600, now: now), event(2, from: -3600, to: 3600, allDay: true, now: now),
                      event(3, from: 7200, to: 9000, now: now), event(4, from: 600, to: 900, now: now)]
        #expect(NextEvent.pick(events, now: now)?.id == 4)
        #expect(NextEvent.pick([events[0], events[1]], now: now) == nil)
    }

    @Test func blocoEmAndamentoNaoEscondeAReuniao() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let office = event(1, from: -4 * 3600, to: 4 * 3600, now: now)
        let meeting = event(2, from: 300, to: 3900, now: now)
        #expect(NextEvent.pick([office, meeting], now: now)?.id == 2)
        #expect(NextEvent.pick([office], now: now)?.id == 1)
        // Começou há pouco: segue na tela em vez de pular para o seguinte.
        let started = event(3, from: -120, to: 1800, now: now)
        #expect(NextEvent.pick([office, meeting, started], now: now)?.id == 3)
    }

    @Test func quandoComeca() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 22))!
        #expect(NextEvent.when(start: now.addingTimeInterval(-60), now: now, calendar: cal) == "Now")
        #expect(NextEvent.when(start: now.addingTimeInterval(4 * 3600), now: now, calendar: cal).hasPrefix("Tomorrow "))
        #expect(!NextEvent.when(start: now.addingTimeInterval(1800), now: now, calendar: cal).hasPrefix("Tomorrow"))
    }
}
