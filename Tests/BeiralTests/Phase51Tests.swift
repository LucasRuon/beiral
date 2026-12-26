import Foundation
import Testing
@testable import Beiral

@Suite struct Phase51Tests {
    private func defaults() -> (UserDefaults, () -> Void) {
        let name = "beiral-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        return (d, { d.removePersistentDomain(forName: name) })
    }

    @Test func cartaoDeConclusaoSegueAEscolhaEEsperaQuemPrecisaResponder() {
        #expect(DoneCardTime.seconds(3, waitingReply: false) == 3)
        #expect(DoneCardTime.seconds(10, waitingReply: false) == 10)
        #expect(DoneCardTime.seconds(0, waitingReply: false) == 3)
        #expect(DoneCardTime.seconds(6, waitingReply: true) == 12)
    }

    @Test func quemJaUsavaFicaComSeisSegundosEOArco() {
        let (old, dropOld) = defaults()
        defer { dropOld() }
        Preferences.migrateAgentStyles(old, existing: true)
        #expect(old.integer(forKey: Pref.agentDoneSeconds) == 6)
        #expect(old.string(forKey: Pref.agentThinkingIcon) == ThinkingIcon.ring.rawValue)

        let (new, dropNew) = defaults()
        defer { dropNew() }
        Preferences.migrateAgentStyles(new, existing: false)
        #expect(new.object(forKey: Pref.agentDoneSeconds) == nil)
        // Depois da primeira vez não grava de novo: a redefinição leva aos valores de fábrica.
        Preferences.migrateAgentStyles(new, existing: true)
        #expect(new.object(forKey: Pref.agentThinkingIcon) == nil)
        #expect(Preferences.factory[Pref.agentDoneSeconds] as? Int == 3)
        #expect(Preferences.factory[Pref.agentThinkingIcon] as? String == ThinkingIcon.orbits.rawValue)
    }

    @Test func abrirNaAreaDeTransferenciaUsaAFileiraOuOWidget() {
        let (d, drop) = defaults()
        defer { drop() }
        d.set(true, forKey: Pref.clipboardHistory)
        d.set(true, forKey: WidgetKind.clipboard.prefKey)
        #expect(Preferences.clipboardStart(d, inRow: true) == nil)
        d.set(Pref.openClipboard, forKey: Pref.openWorkspace)
        #expect(Preferences.clipboardStart(d, inRow: true) == .nook)
        #expect(Preferences.clipboardStart(d, inRow: false) == .widgets)
        #expect(d.string(forKey: Pref.widgetSelected) == WidgetKind.clipboard.rawValue)
        d.set(false, forKey: WidgetKind.clipboard.prefKey)
        #expect(Preferences.clipboardStart(d, inRow: false) == nil)
        d.set(false, forKey: Pref.clipboardHistory)
        #expect(Preferences.clipboardStart(d, inRow: true) == nil)
    }

    @Test func particulasAndamPelaCurvaETerminamNoLugar() {
        let curve = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 30)]
        let points = ParticleSwarm.sample(curve, count: 5)
        #expect(points == [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10),
                           CGPoint(x: 10, y: 20), CGPoint(x: 10, y: 30)])
        #expect(ParticleSwarm.sample([CGPoint(x: 1, y: 2)], count: 5).count == 1)

        let size = CGSize(width: 100, height: 50), target = CGPoint(x: 40, y: 20)
        for i in 0..<50 {
            let start = ParticleSwarm.position(i, target: target, progress: 0, in: size)
            #expect(start.x >= 0 && start.x <= 100 && start.y >= 0 && start.y <= 50)
            #expect(ParticleSwarm.position(i, target: target, progress: 1, in: size) == target)
        }
    }

    @Test func globoCabeNoCirculo() {
        #expect(AgentLayers.globePoints.count == 21)
        #expect(AgentLayers.globePoints.allSatisfy { $0.x * $0.x + $0.y * $0.y <= 1.0001 && (0...1).contains($0.phase) })
    }

    /// A linha 0 é a de baixo (y para cima na camada): nenhuma de cima acende mais que ela.
    @Test func ondaEncheDeBaixoParaCima() {
        for column in 0..<32 {
            let lights = (0..<AgentLayers.matrixRows).map { AgentLayers.swell(column: column, row: $0, moment: 0.3) }
            #expect(lights == lights.sorted(by: >))
        }
    }

    @Test func efeitosDaMatrizNuncaApagamDeTodoNemPassamDoMaximo() {
        for effect in [AgentLayers.twinkle, AgentLayers.swell, AgentLayers.comet] {
            for column in 0..<40 {
                for row in 0..<AgentLayers.matrixRows {
                    for moment in stride(from: 0.0, to: 1, by: 0.05) {
                        #expect((0.15...1.0001).contains(effect(column, row, moment)))
                    }
                }
            }
        }
    }
}
