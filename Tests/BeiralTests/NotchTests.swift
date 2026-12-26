import AppKit
import Testing
@testable import Beiral

@Suite struct NotchTests {
    @Test func aberturaAutomaticaDevolveAArea() {
        var h = WorkspaceHome()
        #expect(h.leave(.nook, to: .tray) == .tray)
        #expect(h.back(from: .tray) == .nook)
        #expect(h.back(from: .tray) == .tray)          // só uma vez
        _ = h.leave(.nook, to: .tray)
        #expect(h.back(from: .widgets) == .widgets)    // o usuário escolheu outra
        _ = h.leave(.nook, to: .tray)
        _ = h.leave(.tray, to: .tray)                  // segundo arquivo solto
        #expect(h.back(from: .tray) == .nook)
        _ = h.leave(.tray, to: .tray)
        #expect(h.back(from: .tray) == .tray)
    }

    @Test @MainActor func trayAbertoPeloAppVoltaAoNook() throws {
        let m = NotchModel(geometry: NotchGeometry(screen: try #require(NSScreen.screens.first)))
        m.open()
        m.open(showing: .tray)      // arquivo solto com o notch já aberto
        #expect(m.workspace == .tray)
        m.close(); m.open()
        #expect(m.workspace == .nook)
        m.close(); m.open(showing: .tray); m.workspace = .widgets
        m.close(); m.open()
        #expect(m.workspace == .widgets)
    }

    @Test func atividadesPorPrioridadeEChegada() {
        func a(_ id: String, _ p: Int, _ k: LiveActivity.Kind = .battery) -> LiveActivity {
            LiveActivity(id: id, kind: k, symbol: "", title: "", detail: "", priority: p)
        }
        let r = LiveActivityService.arrange([a("x", 10), a("y", 50), a("z", 10), a("fora", 99, .download)],
                                            order: ["x": 2, "y": 3, "z": 1, "fora": 4]) { $0.kind != .download }
        #expect(r.map(\.id) == ["y", "z", "x"])
    }

    @Test func fimDoTimerApareceComTudoDesligado() throws {
        let dir = TempDir()   // preferências num arquivo temporário, não em ~/Library/Preferences
        let d = try #require(UserDefaults(suiteName: dir.path("prefs")))
        #expect(LiveActivity.Kind.timerDone.isAllowed(master: false, d))
        #expect(!LiveActivity.Kind.timer.isAllowed(master: true, d))
        d.set(true, forKey: Pref.laTimer); d.set(true, forKey: Pref.agentApprovals)
        #expect(LiveActivity.Kind.timer.isAllowed(master: true, d))
        #expect(!LiveActivity.Kind.timer.isAllowed(master: false, d))
        #expect(LiveActivity.Kind.agentApproval.isAllowed(master: false, d))
    }

    @Test func migracaoDasPermissoes() throws {
        func run(hasData: Bool = false, _ setup: (UserDefaults) -> Void) throws -> (Bool, Bool) {
            let dir = TempDir()
            let name = dir.path("prefs")
            let d = try #require(UserDefaults(suiteName: name))
            setup(d)
            Preferences.migrate(d, domain: name, hasData: hasData)
            Preferences.migrate(d, domain: name, hasData: true)
            return (d.bool(forKey: Pref.laDownloads), d.bool(forKey: Pref.laBluetooth))
        }
        #expect(try run { _ in } == (false, false))
        #expect(try run(hasData: true) { _ in } == (true, true))
        #expect(try run { $0.set("glass", forKey: Pref.style) } == (true, true))
        #expect(try run { $0.set(false, forKey: Pref.laDownloads) } == (false, true))
    }

    @Test @MainActor func relogioDoTimer() {
        #expect(TimerService.clock(59.2) == "1:00")
        #expect(TimerService.clock(3661) == "1:01:01")
        #expect(TimerService.clock(-1) == "0:00")
    }

    /// Bordas e níveis copiados da lista de janelas real (macOS 27, MacBook com notch + monitor externo).
    @Test func telaCheia() {
        typealias W = FullscreenMonitor.Window
        let a = FullscreenMonitor.Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1800, height: 1169), notch: 38)
        let b = FullscreenMonitor.Display(id: 2, bounds: CGRect(x: 1800, y: -271, width: 3440, height: 1440), notch: 0)
        func f(_ w: [W], autoHide: Bool = false) -> Set<CGDirectDisplayID> { FullscreenMonitor.covered([a, b], windows: w, menuBarAutoHides: autoHide) }
        func desktop(_ d: FullscreenMonitor.Display) -> [W] { [W(rect: d.bounds, layer: -2147483603)] }
        let barA = W(rect: CGRect(x: 0, y: 0, width: 1800, height: 39), layer: 24)
        let barB = W(rect: CGRect(x: 1800, y: -271, width: 3440, height: 30), layer: 24)
        let app = W(rect: CGRect(x: 0, y: 39, width: 1800, height: 1130), layer: 0)
        let base = [barA, barB] + desktop(b)

        #expect(f(base + [app]) == [1])                                    // a barra de menus segue listada na tela com notch
        #expect(f(base + desktop(a) + [app]) == [])                        // só maximizada
        #expect(f(base + desktop(a)) == [])
        #expect(f(base + [W(rect: CGRect(x: 0, y: 39, width: 899, height: 1130), layer: 0),
                          W(rect: CGRect(x: 901, y: 39, width: 899, height: 1130), layer: 0)]) == [1])   // Split View
        #expect(f(base + [W(rect: CGRect(x: 0, y: 39, width: 900, height: 1130), layer: 0)]) == [])
        // App que cobre a tela sem criar um Space: some a barra, fica a mesa.
        let full = W(rect: b.bounds, layer: 0)
        #expect(f([barA] + desktop(a) + desktop(b) + [full]) == [2])
        #expect(f([barA] + desktop(a) + desktop(b) + [full], autoHide: true) == [])
        #expect(f([]) == [])
    }
}

@Suite struct MediaTests {
    private func parse(_ s: String) -> MediaRemoteBridge.State? {
        if case .state(let st)? = MediaRemoteBridge.parse(Data(s.utf8)) { return st }
        return nil
    }

    @Test func linhaDaPonte() throws {
        let st = try #require(parse(#"{"bundle":"com.x","playing":true,"title":"T","artist":"A","album":null,"duration":200.5,"elapsed":3,"rate":1,"timestamp":null,"artwork":"QUJD"}"#))
        #expect(st.bundleID == "com.x" && st.playing && st.title == "T" && st.album == "" && st.duration == 200.5 && st.timestamp == nil)
        #expect(st.artwork == .base64("QUJD"))
        #expect(parse(#"{"title":"T"}"#)?.artwork == .unchanged)
        #expect(parse(#"{"title":"T","artwork":null}"#)?.artwork == MediaRemoteBridge.Artwork.none)
        // "Nada tocando" é um evento de verdade, não a ausência de um.
        for l in ["{}", #"{"none":true}"#] {
            if case .nothing? = MediaRemoteBridge.parse(Data(l.utf8)) {} else { Issue.record("\(l) não virou .nothing") }
        }
        #expect(MediaRemoteBridge.parse(Data("lixo".utf8)) == nil)
    }

    @Test func esperaDaPonteCresceEPara() {
        #expect((0...6).map(NowPlayingService.bridgeRetryDelay) == [60, 120, 240, 480, 960, 1800, 1800])
        #expect(NowPlayingService.bridgeRetryDelay(5000) == 1800)
    }

    @Test func misturaTodosOsCanais() {
        func mix(_ b: [(data: [Float], channels: Int)]) -> [Float] {
            let ptrs = b.map { x -> (samples: UnsafeBufferPointer<Float>, channels: Int) in
                let m = UnsafeMutableBufferPointer<Float>.allocate(capacity: x.data.count)
                _ = m.initialize(from: x.data)
                return (UnsafeBufferPointer(m), x.channels)
            }
            defer { ptrs.forEach { $0.samples.deallocate() } }
            return SpectrumAnalyzer.mixdown(ptrs)
        }
        #expect(mix([([0, 1, 0, 0.5], 2)]) == [0.5, 0.25])            // intercalado, som só à direita
        #expect(mix([([1, 1], 1), ([0, 0.5], 1)]) == [0.5, 0.75])     // canais separados
        #expect(mix([([1, 2, 3], 1), ([1, 2], 1)]) == [1, 2])
        #expect(mix([]) == [])
    }
}
