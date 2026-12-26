import AppKit
import SwiftUI
import Testing
@testable import Beiral

@Suite struct LiquidBubbleTests {
    private let m = LiquidMetrics(halfWidth: 200, notchHeight: 38, diameter: 34, gap: 8, inset: 6)

    /// Trecho entre a borda do notch e a gota, na altura do centro.
    private func bridged(_ p: CGFloat) -> Bool {
        let (c, r) = m.circle(at: p)
        let path = LiquidBubbleShape(metrics: m, progress: p).path(in: CGRect(x: -400, y: 0, width: 800, height: 40))
        let from = m.edge, to = c.x - r
        guard to > from else { return true }
        return stride(from: from, through: to, by: 0.5).allSatisfy { path.contains(CGPoint(x: $0, y: m.centerY)) }
    }

    @Test func comecaDentroETerminaSolta() {
        let start = m.circle(at: 0), end = m.circle(at: 1)
        #expect(start.center.x + start.radius <= m.edge)
        #expect(end.radius == 17)
        #expect(end.center.x - end.radius == m.halfWidth + m.gap)
    }

    @Test func pescocoArrebentaUmaVezSo() {
        let steps = stride(from: CGFloat(0), through: 1, by: 0.02).map(bridged)
        #expect(steps.first == true && steps.last == false)
        #expect(zip(steps, steps.dropFirst()).filter { $0 != $1 }.count == 1)
        // Fica presa em boa parte do caminho: é isso que parece líquido.
        #expect(steps.filter { $0 }.count > steps.count / 2)
    }

    @Test func soltaEUmCirculoPerfeito() {
        let b = LiquidBubbleShape(metrics: m, progress: 1).path(in: CGRect(x: -400, y: 0, width: 800, height: 40)).boundingRect
        #expect(abs(b.width - 34) < 0.01 && abs(b.height - 34) < 0.01 && abs(b.minX - 208) < 0.01)
    }
}

@Suite struct AccessoryBatteryTests {
    private func part(_ side: String, _ v: Int) -> [String: Any] {
        ["Part Identifier": side, "Current Capacity": v, "Max Capacity": 100, "Is Present": true]
    }

    @Test func airpodsComEstojo() throws {
        let r = AccessoryBattery.parse([
            ["Name": "Mouse", "Accessory Category": "Mouse", "Current Capacity": 20, "Max Capacity": 100],
            ["Name": "Estojo", "Accessory Category": "Audio Battery Case", "Group Identifier": "g", "Current Capacity": 60, "Max Capacity": 100],
            ["Name": "AirPods", "Accessory Category": "Headset", "Group Identifier": "g", "Current Capacity": 80, "Max Capacity": 100,
             "Combined Parts": [part("Left", 90), part("Right", 80)]],
        ])
        let h = try #require(r.first)
        #expect(r.count == 1 && h.name == "AirPods" && h.level == 80)
        #expect(h.summary == "E 90% D 80% · estojo 60%")
    }

    @Test func umLadoSoEFoneComum() {
        let r = AccessoryBattery.parse([
            ["Name": "A", "Accessory Category": "Headset", "Part Identifier": "Right", "Current Capacity": 15, "Max Capacity": 100],
            ["Name": "B", "Accessory Category": "Headset", "Current Capacity": 1, "Max Capacity": 2],
            ["Name": "C", "Accessory Category": "Headset"],
        ])
        #expect(r.map(\.name) == ["A", "B"])
        #expect(r[0].right == 15 && r[0].left == nil && r[0].summary == "15%")
        #expect(r[1].summary == "50%")
    }

    @Test func lerDeVerdadeNaoQuebra() { _ = AccessoryBattery.headsets() }
}

@Suite struct HUDTests {
    @Test func somDeVolume() {
        #expect(VolumeSound.system.plays(systemFeedback: true, shift: false))
        #expect(!VolumeSound.system.plays(systemFeedback: false, shift: false))
        #expect(VolumeSound.system.plays(systemFeedback: false, shift: true))    // ⇧ inverte
        #expect(!VolumeSound.always.plays(systemFeedback: false, shift: true))
        #expect(!VolumeSound.never.plays(systemFeedback: true, shift: false))
    }

    @Test func inlineComESemPalavras() {
        let n = CGSize(width: 200, height: 38)
        let with = HUDLayout.size(notch: n, style: .inline, labels: true), without = HUDLayout.size(notch: n, style: .inline, labels: false)
        #expect(with.height == 38 && without.height == 38 && with.width > without.width)
    }
}

@Suite struct FullscreenItemTests {
    @Test func padroesETiposCobertos() {
        #expect(FullscreenItem.allCases.filter(\.defaultValue) == [.hud, .timerDone, .recording])
        #expect(Set(FullscreenItem.allCases.map(\.prefKey)).count == FullscreenItem.allCases.count)
        #expect(LiveActivity.Kind.agentApproval.fullscreenItem == .approvals)
        #expect(LiveActivity.Kind.timer.fullscreenItem == .timer)
    }

    @Test @MainActor func telaCheiaEscondeOQueNaoFoiLiberado() throws {
        let m = NotchModel(geometry: NotchGeometry(screen: try #require(NSScreen.screens.first)))
        #expect(!m.isHidden && m.allows(.music) && m.allows(.approvals))
        m.isFullscreen = true
        #expect(m.isHidden && !m.allows(.music))     // sem música à vista o espectro também para
        m.open()
        #expect(!m.isHidden)
        m.close()
        #expect(m.isHidden)
    }

    @Test @MainActor func simbolosDosAjustesExistem() {
        for n in ["livephoto", "airpods", "capslock", "capslock.fill", "sun.min.fill", "speaker.slash.fill"] {
            #expect(NSImage(systemSymbolName: n, accessibilityDescription: nil) != nil)
        }
        #expect(FileManager.default.fileExists(atPath: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff"))
    }

    @Test func cartaoSoOndeNaoCabeNaLinha() {
        #expect(ActivityLayout.isCard(.timerDone, style: .compact))
        #expect(!ActivityLayout.isCard(.timerDone, style: .inline))
        #expect(ActivityLayout.isCard(.agentApproval, style: .inline))
        let n = CGSize(width: 200, height: 38)
        let a = LiveActivity(id: "t", kind: .timerDone, symbol: "", title: "", detail: "", priority: 1)
        #expect(ActivityLayout.size(notch: n, activity: a, style: .inline).height == 38)
        #expect(ActivityLayout.size(notch: n, activity: a, style: .compact).height > 38)
    }
}

@Suite(.serialized) @MainActor struct TypingTests {
    private func key(_ code: UInt16, _ chars: String, in w: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                      context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    @Test func focoDeTextoNoPainel() throws {
        let p = NotchPanel(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        #expect(p.textFocus == nil)
        let t = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        p.contentView?.addSubview(t)
        p.makeFirstResponder(t)
        #expect(p.textFocus == .field)
        t.isEditable = false                 // texto só selecionável (conversa) não conta
        #expect(p.textFocus == nil)
        t.isEditable = true
        var seen: [UInt16] = []
        p.onKeyDown = { seen.append($0.keyCode); return false }
        p.sendEvent(try key(0, "a", in: p))
        #expect(seen == [0] && t.string == "a")
        TerminalSession.shared.view.frame = NSRect(x: 0, y: 0, width: 100, height: 40)
        p.contentView?.addSubview(TerminalSession.shared.view)
        p.makeFirstResponder(TerminalSession.shared.view)
        #expect(p.textFocus == .terminal)
        TerminalSession.shared.view.removeFromSuperview()
    }
}
