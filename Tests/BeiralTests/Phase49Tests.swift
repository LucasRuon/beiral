import AppKit
import Testing
@testable import Beiral

struct Phase49Tests {
    @Test func oFatorSoValeNaTelaInternaEFicaEntre75e125() {
        let k = NotchGeometry.displayScale
        #expect(abs(k(1800, 1512, true) - 1.1905) < 0.001)
        #expect(k(1512, 1512, true) == 1)
        #expect(k(1800, 1512, false) == 1)
        #expect(k(3024, 1512, true) == 1.25)
        #expect(k(1024, 1512, true) == 0.75)
        #expect(k(1800, nil, true) == 1)
        #expect(k(1800, 0, true) == 1)
    }

    @Test func oRetanguloNaTelaAmpliaTamanhoEFolga() {
        let screen = NSRect(x: 0, y: 0, width: 1800, height: 1169)
        let r = NotchGeometry.rect(for: CGSize(width: 400, height: 200), screen: screen, topGap: 6, scale: 1.25)
        #expect(r == NSRect(x: 650, y: 1169 - 7.5 - 250, width: 500, height: 250))
    }

    private func height(_ content: CGFloat, base: CGFloat = 232, limit: CGFloat = 900) -> CGFloat {
        CalendarLayout.areaHeight(content: content, header: 32, margin: 12, base: base, limit: limit)
    }

    @Test func oCalendarioCresceComALista() {
        // Sem eventos (ou poucos) vale a altura do original.
        #expect(height(0) == CalendarLayout.minHeight)
        #expect(height(80) == CalendarLayout.minHeight)
        // 7 linhas de 36 com 4 de folga passam do mês: o notch cresce.
        #expect(height(276) == 354)
        #expect(height(2000) == CalendarLayout.maxHeight)
        // A tela baixa segura o crescimento, mas não passa abaixo do mínimo.
        #expect(height(2000, limit: 360) == 360)
        #expect(height(2000, limit: 200) == CalendarLayout.minHeight)
        // Quem escolheu uma altura maior nos Ajustes mantém.
        #expect(height(0, base: 320) == 320)
    }

    @Test func oMesInteiroCabeNaAlturaMinima() {
        // Cabeçalho de notch (32) + 6 em cima + margem 12 + 4 embaixo.
        #expect(CalendarLayout.monthHeight + 32 + 22 <= CalendarLayout.minHeight)
    }

    @Test @MainActor func aOpcaoVemLigada() {
        #expect(Preferences.factory[Pref.matchResolution] as? Bool == true)
    }
}
