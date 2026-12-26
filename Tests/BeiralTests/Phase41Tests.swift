import Foundation
import Testing
@testable import Beiral

struct Phase41Tests {
    @Test func trayTemLarguraPropriaEmCelulas() {
        let tray = NookLayout.areaWidth(cells: 10, general: 640, headerFloor: 0, limit: 1700)
        #expect(tray == 10 * NookLayout.cell + NookLayout.margins)
        // Cerca de metade do Nook de fábrica.
        let nook = NookLayout.notchWidth(for: NookLayout.defaults, limit: 1700)
        #expect(tray / nook > 0.45 && tray / nook < 0.55)
        #expect(NookLayout.areaWidth(cells: 20, general: 640, headerFloor: 0, limit: 800) == 800)
    }

    @Test func outrasAreasUsamALarguraGeral() {
        #expect(NookLayout.areaWidth(cells: nil, general: 900, headerFloor: 0, limit: 1700) == 900)
        #expect(NookLayout.areaWidth(cells: nil, general: 100, headerFloor: 0, limit: 1700) == NookLayout.minNotchWidth)
    }

    @Test func menuNoCabecalhoImpedeEstreitarDemais() {
        #expect(NookLayout.headerFloor(side: 0, notch: 200) == 0)
        let floor = NookLayout.headerFloor(side: 230, notch: 200)
        #expect(floor == 728)
        #expect(NookLayout.areaWidth(cells: 10, general: 640, headerFloor: floor, limit: 1700) == floor)
    }

    @Test func hudECadeadoAlargamOTrayEstreito() {
        // HUD (132) + cadeado + engrenagem num recorte de 200 pt não cabem em 584.
        let floor = NookLayout.headerFloor(side: 132 + 8 + 36 + 28, notch: 200)
        #expect(floor > NookLayout.areaWidth(cells: 10, general: 640, headerFloor: 0, limit: 1700))
    }

    // Sem `register(defaults:)`: o domínio de registro vale para o processo inteiro e vazaria para os outros testes.
    @Test func padroesDoOriginal() {
        #expect(Preferences.factory[Pref.openWorkspace] as? String == Workspace.nook.rawValue)
        #expect(Preferences.factory[Pref.displays] as? String == DisplayChoice.allScreens.rawValue)
        #expect(Preferences.factory[Tunable.trayWidth.key] as? Double == 10)
    }
}
