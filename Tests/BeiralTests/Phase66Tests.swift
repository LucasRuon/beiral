import Foundation
import Testing
@testable import Beiral

struct Phase66Tests {
    private func defaults(_ dir: TempDir) throws -> UserDefaults { try #require(UserDefaults(suiteName: dir.path("prefs"))) }

    @Test func larguraEscolhidaValeMaisQueAFileira() {
        let row = NookLayout.defaults
        let auto = NookLayout.notchWidth(for: row, limit: 1700)
        #expect(auto == NookLayout.width(of: row) + NookLayout.margins)
        // Menor e maior que a fileira: as duas têm efeito.
        #expect(NookLayout.notchWidth(for: row, limit: 1700, chosen: 800) == 800)
        #expect(NookLayout.notchWidth(for: row, limit: 1700, chosen: 1500) == 1500)
        #expect(NookLayout.notchWidth(for: row, limit: 1200, chosen: 1500) == 1200)
        // O menu no cabeçalho continua mandando no mínimo.
        #expect(NookLayout.notchWidth(for: row, limit: 1700, chosen: 700, headerFloor: 728) == 728)
    }

    @Test func semEscolhaGravadaONookEAutomatico() throws {
        let dir = TempDir()
        let d = try defaults(dir)
        #expect(Tunable.nookWidth.chosen(d) == nil)
        #expect(Preferences.factory[Pref.nookWidth] == nil)
        d.set(5000.0, forKey: Pref.nookWidth)
        #expect(Tunable.nookWidth.chosen(d) == Tunable.nookWidth.range.upperBound)
        Preferences.resetAll(d)
        #expect(Tunable.nookWidth.chosen(d) == nil)
    }

    @Test func aPreviaMostraUmaAreaQueOAjusteMuda() throws {
        let dir = TempDir()
        let d = try defaults(dir)
        #expect(NotchPreview.closed.workspace(current: .nook, isOpen: true, d) == nil)
        #expect(NotchPreview.area(.tray).workspace(current: .nook, isOpen: false, d) == .tray)
        #expect(NotchPreview.open.workspace(current: .calendar, isOpen: true, d) == .nook)
        #expect(NotchPreview.open.workspace(current: .agents, isOpen: true, d) == .agents)
        #expect(NotchPreview.generalWidth.workspace(current: .agents, isOpen: true, d) == .agents)
        for current in [Workspace.nook, .tray, .music] {
            #expect(NotchPreview.generalWidth.workspace(current: current, isOpen: true, d) == .capture)
        }
        for key in [Pref.captureModule, Pref.agents, Pref.messages] { d.set(false, forKey: key) }
        #expect(NotchPreview.generalWidth.workspace(current: .nook, isOpen: false, d) == .widgets)
    }

    @Test func ajustesNoTextoViramLinkParaAPagina() {
        let text = SettingsText.linked("Ligue em Ajustes > Área de transferência ou Ajustes > Telas.")
        #expect(text.runs.compactMap(\.link).compactMap(SettingsText.page) == [.clipboard, .displays])
        #expect(SettingsText.linked("Ajustes do Sistema > Som").runs.allSatisfy { $0.link == nil })
        #expect(SettingsText.page(URL(string: "https://x.com")!) == nil)
    }

    @Test func aFileiraEncolheEmVezDeCortar() {
        let row = NookLayout.defaults
        let full = NookLayout.width(of: row)
        #expect(NookLayout.scale(for: row, available: full) == 1)
        #expect(NookLayout.scale(for: row, available: full + 200) == 1)
        #expect(abs(NookLayout.scale(for: row, available: full * 0.7) - 0.7) < 0.001)
        // Da menor largura que o controle aceita para cima, nada rola nem passa da borda.
        for items in [row, row + [.calendar, .notes], NookItem.allCases] {
            let space = NookLayout.notchWidth(for: items, limit: 5000, chosen: 640) - NookLayout.margins
            #expect(!NookLayout.scrolls(items, available: space))
            #expect(NookLayout.width(of: items) * NookLayout.scale(for: items, available: space) <= space + 0.5)
        }
        // Tela pequena demais para a fileira: aí rola.
        #expect(NookLayout.scrolls(NookItem.allCases, available: 1000))
    }

    @Test func aSessaoDoGhosttyEhReconhecida() throws {
        let ref = try #require(TerminalRef(headers: ["x-meunotch-tty": "ttys008", "x-meunotch-pid": "42",
                                                     "x-meunotch-term": "ghostty"]))
        #expect(ref.host == .ghostty)
        let bare = try #require(TerminalRef(headers: ["x-meunotch-tty": "ttys013", "x-meunotch-pid": "42", "x-meunotch-term": ""]))
        #expect(bare.host == .ghostty)
    }

    @Test @MainActor func aAreaAgentesCresceComAPergunta() {
        let base = NotchGeometry.openHeight
        #expect(NotchModel.agentsHeight(overflow: 0, limit: 900) == base)
        #expect(NotchModel.agentsHeight(overflow: 60, limit: 900) == base + 60)
        #expect(NotchModel.agentsHeight(overflow: 900, limit: 900) == 440)
        #expect(NotchModel.agentsHeight(overflow: 900, limit: 100) == base)
    }

    @Test func ladosDoNotchFechado() {
        #expect(ActivityLayout.inlineSide(for: .recording) >= Tunable.closedInlineSide.standard)
        #expect(ActivityLayout.inlineSide(for: .battery) == ActivityLayout.inlineWing)
        #expect(NotchPreview.closedSides.workspace(current: .nook, isOpen: true) == nil)
        #expect(Set(Tunable.all.map(\.key)).isSuperset(of: ["closedInlineSide", "closedCompactExtra"]))
    }
}
