import AppKit
import CoreGraphics

/// Descobre em quais telas há um app em tela cheia, para o notch se esconder.
/// Não precisa de permissão: usa só as bordas das janelas (`CGWindowList`), não os títulos.
/// Tela cheia = janelas comuns cobrem a tela toda e o Space dela não tem mesa (ícones do Finder, base do Dock).
/// A barra de menus não serve de sinal sozinha: nas telas com notch a janela dela continua lá em tela cheia.
@MainActor
final class FullscreenMonitor {
    static let shared = FullscreenMonitor()

    /// Telas (CGDirectDisplayID) com um app em tela cheia agora.
    private(set) var fullscreenDisplays: Set<CGDirectDisplayID> = []
    /// Chamado quando o conjunto muda.
    var onChange: (() -> Void)?
    /// Só para teste (`beiral.debug.fullscreen`): finge tela cheia em todas as telas.
    var forced = false { didSet { refresh() } }

    private var timer: Timer?
    private var observers: [Any] = []

    private init() {}

    func start() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTimer() }
        })
        updateTimer()
    }

    /// O espaço e o app ativo mudam com eventos; a varredura de 1,5 s só pega a tela cheia que
    /// termina sem trocar de app (ex.: vídeo que sai da tela cheia).
    private func updateTimer() {
        if Preferences.fullscreenMode != .all {
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        // Tela apagada ou bloqueada: nada muda e ninguém vê.
                        guard !LockScreenService.shared.isLocked, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
                        self?.refresh()
                    }
                }
                timer?.tolerance = 0.5
                refresh()
            }
        } else if timer != nil {
            timer?.invalidate(); timer = nil
            if !fullscreenDisplays.isEmpty { fullscreenDisplays = []; onChange?() }
        }
    }

    func isFullscreen(_ screen: NSScreen) -> Bool {
        guard Preferences.fullscreenMode.hides(screenHasNotch: screen.safeAreaInsets.top > 0), let id = screen.displayID else { return false }
        return fullscreenDisplays.contains(id)
    }

    func refresh() {
        guard Preferences.fullscreenMode != .all else { return }
        let new = forced ? Set(NSScreen.screens.compactMap(\.displayID)) : Self.scan()
        if new != fullscreenDisplays {
            fullscreenDisplays = new
            onChange?()
        }
    }

    /// Varre as janelas na tela e devolve as telas cobertas por um app em tela cheia.
    static func scan() -> Set<CGDirectDisplayID> {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        let windows: [Window] = info.compactMap { w in
            guard let dict = w[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: dict),
                  w[kCGWindowOwnerPID as String] as? Int32 != me, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 else { return nil }
            return Window(rect: rect, layer: w[kCGWindowLayer as String] as? Int ?? 0)
        }
        let displays = NSScreen.screens.compactMap { s in s.displayID.map { Display(id: $0, bounds: CGDisplayBounds($0), notch: s.safeAreaInsets.top) } }
        return covered(displays, windows: windows, menuBarAutoHides: UserDefaults.standard.bool(forKey: "_HIHideMenuBar"))
    }

    struct Display { let id: CGDirectDisplayID; let bounds: CGRect; let notch: CGFloat }
    struct Window { let rect: CGRect; let layer: Int }

    /// Ícones do Finder e a base do Dock: existem em todo Space comum e somem num Space de tela cheia.
    nonisolated private static let desktopLayers = Int(CGWindowLevelForKey(.desktopIconWindow))...Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
    nonisolated private static let menuBarLayer = Int(CGWindowLevelForKey(.mainMenuWindow))

    nonisolated static func covered(_ displays: [Display], windows: [Window], menuBarAutoHides: Bool) -> Set<CGDirectDisplayID> {
        var result: Set<CGDirectDisplayID> = []
        for d in displays {
            let b = d.bounds
            let here = windows.filter { b.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
            let hasDesktop = here.contains { desktopLayers.contains($0.layer) }
            let hasMenuBar = here.contains { $0.layer == menuBarLayer && abs($0.rect.minY - b.minY) < 2 && abs($0.rect.width - b.width) < 2 }
            // Sem mesa: Space de tela cheia. Com mesa mas sem barra de menus: app que cobre a tela por conta própria,
            // a não ser que a barra se esconda sozinha (aí é só uma janela maximizada).
            guard !hasDesktop || (!hasMenuBar && !menuBarAutoHides) else { continue }
            // A janela vai de cima a baixo (o recorte da câmera pode tirar a faixa do topo) e, sozinha ou dividindo
            // a tela com outra (Split View), chega aos dois lados.
            let slack = max(d.notch, 0) + 4
            let tall = here.filter { $0.layer == 0 && $0.rect.minY < b.minY + slack && $0.rect.maxY > b.maxY - 2 }
            guard let left = tall.map(\.rect.minX).min(), let right = tall.map(\.rect.maxX).max() else { continue }
            if abs(left - b.minX) < 2, abs(right - b.maxX) < 2 { result.insert(d.id) }
        }
        return result
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Identificador estável da tela entre reinícios (UUID do CoreGraphics).
    var stableID: String? {
        guard let id = displayID, let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}
