import AppKit
import Testing
@testable import Beiral

@Suite struct Phase23Tests {
    /// Rolagem natural: dedos para baixo dão `dy` positivo.
    private func feed(_ r: inout SwipeRecognizer, _ dx: CGFloat, _ dy: CGFloat, inverted: Bool = true,
                      began: Bool = false, ended: Bool = false, momentum: Bool = false, at t: TimeInterval) -> Swipe? {
        r.feed(dx: dx, dy: dy, inverted: inverted, began: began, ended: ended, momentum: momentum, at: t)
    }

    @Test func umDisparoPorGestoNoEixoQuePredomina() {
        var r = SwipeRecognizer()
        #expect(feed(&r, 2, 20, began: true, at: 1) == nil)
        #expect(feed(&r, 2, 40, at: 1.01) == .down)
        #expect(feed(&r, 0, 90, at: 1.02) == nil)                    // mesmo gesto
        #expect(feed(&r, 0, 90, momentum: true, at: 2) == nil)       // inércia
        #expect(feed(&r, -60, 5, began: true, at: 3) == .left)
        #expect(feed(&r, 60, 0, ended: true, at: 4) == .right)       // pausa separa
        #expect(feed(&r, 0, -60, at: 4.01) == .up)
    }

    @Test func semRolagemNaturalADirecaoEADosDedos() {
        var r = SwipeRecognizer()
        #expect(feed(&r, 0, -60, inverted: false, began: true, at: 1) == .down)
        #expect(feed(&r, 60, 0, inverted: false, began: true, at: 2) == .left)
    }

    @Test func oQueCadaDeslizeFaz() {
        var c = SwipeAction.Context(isOpen: false)
        #expect(SwipeAction.resolve(.down, c) == .open)
        #expect(SwipeAction.resolve(.up, c) == .dismiss)
        #expect(SwipeAction.resolve(.left, c) == .next)
        #expect(SwipeAction.resolve(.right, c) == .previous)
        c.invert = true
        #expect(SwipeAction.resolve(.left, c) == .previous)
        c.hasDismissed = true
        #expect(SwipeAction.resolve(.down, c) == .restore)
        c.isOpen = true
        #expect(SwipeAction.resolve(.up, c) == .close)
        #expect(SwipeAction.resolve(.down, c) == .restore)           // abriu sob o mouse antes do deslize
        c.hasDismissed = false
        #expect(SwipeAction.resolve(.down, c) == nil)
        #expect(SwipeAction.resolve(.left, c) == nil)                // o player cuida
        c.isOpen = false; c.vertical = false; c.horizontal = false
        for s in [Swipe.up, .down, .left, .right] { #expect(SwipeAction.resolve(s, c) == nil) }
    }

    @Test func abasEMeioDoNotchFechado() {
        func z(_ x: CGFloat, _ y: CGFloat) -> ClosedZone {
            ClosedZone.at(CGPoint(x: x, y: y), midX: 500, top: 1000, notch: 200, strip: 32)
        }
        #expect(z(500, 990) == .center)
        #expect(z(380, 990) == .leading)
        #expect(z(620, 990) == .trailing)
        #expect(z(500, 950) == .card)
    }

    @Test func playerNaFrente() {
        #expect(ClosedMusicService.isFront(source: "com.spotify.client", front: "com.spotify.client"))
        #expect(ClosedMusicService.isFront(source: "com.google.Chrome.helper", front: "com.google.Chrome"))
        #expect(ClosedMusicService.isFront(source: "com.apple.WebKit.GPU", front: "com.apple.Safari"))
        #expect(!ClosedMusicService.isFront(source: "com.apple.Music", front: "com.apple.Safari"))
        #expect(!ClosedMusicService.isFront(source: nil, front: "com.apple.Safari"))
    }

    /// Só o andamento de vídeo, que não depende de preferência: registrar os padrões aqui vazaria para os outros testes.
    @Test @MainActor func dispensarEReexibirAtividades() {
        let s = LiveActivityService.shared
        for a in s.all { s.remove(a.id) }
        func a(_ id: String, _ p: Int = 10) -> LiveActivity {
            LiveActivity(id: id, kind: .videoDownload, symbol: "timer", title: id, detail: "1", priority: p)
        }
        func ids() -> [String] { s.visible.map(\.id) }
        let approval = LiveActivity(id: "ap23", kind: .agentApproval, symbol: "", title: "", detail: "", priority: 90)
        #expect(!s.dismiss([approval]))                              // pedido de permissão não se dispensa
        s.post(a("t23", 20))
        s.post(a("fila23", 1))
        #expect(s.dismiss([a("t23", 20)]))
        #expect(ids() == ["fila23"])                                 // o que não estava à vista fica
        var newer = a("t23", 20); newer.detail = "2"
        s.post(newer)                                                // andamento não traz de volta
        #expect(ids() == ["fila23"])
        s.restoreDismissed()
        #expect(ids() == ["t23", "fila23"])
        s.dismiss(s.visible)
        s.post(a("t23", 20), duration: 60)                           // novidade passageira volta
        #expect(ids() == ["t23"])
        s.dismiss(s.visible)
        s.remove("t23")
        s.post(a("t23", 20))                                         // acabou e recomeçou
        #expect(ids() == ["t23"])
        for x in s.all { s.remove(x.id) }
    }

    @Test func atrasosPadraoDoOriginal() {
        #expect(Preferences.defaultOpenDelay == 0)
        #expect(Preferences.defaultCloseDelay == 0.18)
    }

    @Test @MainActor func telaQueSoMudouDeLugarNaoRecria() throws {
        let screen = try #require(NSScreen.screens.first)
        #expect(NotchGeometry(screen: screen).sameShape(as: NotchGeometry(screen: screen)))
    }

    @Test @MainActor func bloqueioSoltaAoFechar() throws {
        let m = NotchModel(geometry: NotchGeometry(screen: try #require(NSScreen.screens.first)))
        m.open()
        m.isLocked = true
        m.close()
        #expect(!m.isLocked)
    }
}
