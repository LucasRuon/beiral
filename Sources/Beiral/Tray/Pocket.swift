import AppKit
import Combine
import SwiftUI

/// Quanto é preciso balançar o mouse para o Pocket aparecer.
enum ShakeSensitivity: String, CaseIterable, Identifiable {
    case low, normal, high
    var id: String { rawValue }
    var title: String {
        switch self {
        case .low: String(localized: "Low")
        case .normal: String(localized: "Normal")
        case .high: String(localized: "High")
        }
    }
    /// Inversões de sentido e o tamanho mínimo de cada uma.
    nonisolated var reversals: Int { self == .low ? 4 : (self == .normal ? 3 : 2) }
    nonisolated var distance: CGFloat { self == .low ? 50 : (self == .normal ? 35 : 25) }

    static var saved: ShakeSensitivity {
        ShakeSensitivity(rawValue: UserDefaults.standard.string(forKey: Pref.pocketSensitivity) ?? "") ?? .normal
    }
}

/// Arquivos esperando um formato no cartão de conversão.
struct PocketConversion: Equatable {
    var paths: [String]
    var working = false
    var error: String?
}

/// O que a janela de um Pocket mostra.
enum PocketMode: Equatable {
    /// Quadrado: vazio, ou a miniatura com a contagem.
    case compact
    /// Grade ou lista, com seleção.
    case expanded
    case convert(PocketConversion)

    nonisolated var size: CGSize {
        switch self {
        case .compact: PocketController.compactSize
        case .expanded: CGSize(width: 324, height: 216)
        case .convert: CGSize(width: 556, height: 224)
        }
    }
}

/// Abre os Pockets (sacudida, atalho, menu) e mantém uma janela para cada um que está à vista.
@MainActor
final class PocketController: ObservableObject {
    static let shared = PocketController()

    private let store = PocketStore.shared
    private var panels: [UUID: NSPanel] = [:]
    private var watch: AnyCancellable?
    private var points: [(x: CGFloat, t: TimeInterval)] = []
    /// O arrasto em que o Pocket instantâneo já apareceu.
    private var instantChange = -1
    private var emptyWork: DispatchWorkItem?
    /// Pockets com um arquivo solto que o provedor ainda não entregou, e até quando esperar por ele.
    private var receiving: [UUID: Date] = [:]
    private var moveWatch: [UUID: NSObjectProtocol] = [:]
    private var idleWork: [UUID: DispatchWorkItem] = [:]
    private var hovered: Set<UUID> = []
    @Published private(set) var modes: [UUID: PocketMode] = [:]
    /// Pockets vazios abertos no meio de um arrasto: mostram os três alvos.
    @Published private(set) var offering: Set<UUID> = []

    nonisolated static let compactSize = CGSize(width: 196, height: 220)

    func mode(of id: UUID) -> PocketMode { modes[id] ?? .compact }

    func start() {
        if !UserDefaults.standard.bool(forKey: Pref.pocketRestore) { store.closeAll() }
        store.sweep()
        store.prune()
        watch = store.$pockets.sink { [weak self] pockets in
            // O valor novo só vale depois deste ciclo.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.sync() } }
        }
    }

    /// Um provedor lento (Fotos, imagem grande do navegador) pode levar mais que o prazo do Pocket vazio.
    func expect(_ id: UUID) { receiving[id] = Date().addingTimeInterval(120) }
    func received(_ id: UUID) { receiving[id] = nil }

    /// O Pocket vazio que está esperando um arquivo.
    private var waiting: UUID? {
        store.pockets.first { $0.paths.isEmpty && panels[$0.id] != nil && !converting($0.id) }?.id
    }
    /// Um Pocket que só tem o cartão de conversão aberto.
    private var converter: UUID? { store.pockets.first { $0.paths.isEmpty && panels[$0.id] != nil && converting($0.id) }?.id }
    private func converting(_ id: UUID) -> Bool { if case .convert = mode(of: id) { true } else { false } }

    // MARK: Arrasto

    /// Chamado a cada evento de arrasto (coordenadas globais).
    func track(_ p: NSPoint) {
        follow(p)
        let d = UserDefaults.standard
        guard AppModule.tray.isOn(d), d.bool(forKey: Pref.trayPocket), Self.dragHasFiles, !Self.draggingFromPocket, waiting == nil,
              !DragRules.suppressesDrag(d) else {
            points.removeAll()
            return
        }
        if d.bool(forKey: Pref.pocketInstant) {
            let change = NSPasteboard(name: .drag).changeCount
            guard change != instantChange else { return }
            instantChange = change
            // Um Pocket já à vista não pula para o cursor a cada arrasto.
            if d.bool(forKey: Pref.pocketMultiple) || (converter == nil && !store.filled.contains(where: { !$0.minimized })) { summon(at: p, dragging: true) }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        points.append((p.x, now))
        points.removeAll { now - $0.t > 0.7 }
        if Self.isShake(points, sensitivity: .saved) {
            points.removeAll()
            summon(at: p, dragging: true)
        }
    }

    /// Sacudida ou atalho: um Pocket novo, ou o que já existe quando vários estão desligados.
    func summon(at p: NSPoint, dragging: Bool = false) {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        let multiple = UserDefaults.standard.bool(forKey: Pref.pocketMultiple)
        let existing = multiple && store.filled.count < PocketStore.limit ? nil : store.filled.last
        if let existing {
            store.move(existing.id, to: Self.corner(near: p))
            store.setMinimized(false, existing.id)
            sync()
            place(existing.id)
            return
        }
        if let id = waiting ?? (multiple ? nil : converter) {
            if !converting(id) { offer(id, dragging) }
            store.move(id, to: Self.corner(near: p))
            place(id)
            expireEmpty(after: 12)
            return
        }
        var corner = Self.corner(near: p)
        // Um Pocket novo não nasce em cima de outro: vai para o lado.
        let taken = store.filled.filter { !$0.minimized }.map { CGPoint(x: $0.x, y: $0.y) }
        let screen = NSScreen.screens.first { $0.frame.contains(p) }?.visibleFrame
        corner = Self.beside(corner, taken: taken, within: screen.map { $0.minX...$0.maxX })
        offer(store.create(at: corner), dragging)
        sync()
        expireEmpty(after: 12)
    }

    private func offer(_ id: UUID, _ on: Bool) {
        if on { offering.insert(id) } else { offering.remove(id) }
    }

    /// Levou o arquivo para outra tela: o Pocket vazio vai junto.
    private func follow(_ p: NSPoint) {
        guard let id = waiting, let panel = panels[id], Self.dragHasFiles else { return }
        let frames = NSScreen.screens.map(\.frame)
        let here = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        guard frames.count > 1, ScreenPick.index(of: p, in: frames) != ScreenPick.index(of: here, in: frames) else { return }
        store.move(id, to: Self.corner(near: p))
        place(id)
    }

    /// Soltou o botão: o Pocket que ninguém usou sai, e o que perdeu arquivos se atualiza.
    func mouseReleased(afterDrag: Bool) {
        // Um clique qualquer (focar o Finder, escolher os arquivos) não encurta o prazo do Pocket vazio.
        if afterDrag, waiting != nil { expireEmpty(after: 1.2) }
        guard !store.pockets.isEmpty else { return }
        // O destino ainda pode estar movendo o arquivo.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.store.prune() }
        }
    }

    private func expireEmpty(after seconds: TimeInterval) {
        emptyWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let id = self.waiting else { return }
                // Com o botão ainda apertado o arrasto segue: não some no meio dele.
                if NSEvent.pressedMouseButtons & 1 != 0 || self.hovered.contains(id) || (self.receiving[id].map { $0 > Date() } ?? false) {
                    self.expireEmpty(after: 2); return
                }
                self.store.close(id)
            }
        }
        emptyWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    // MARK: Atalho e menu

    /// ⌃⌘8: esconde os Pockets à vista; sem nenhum, traz os minimizados ou abre um novo.
    func toggle() {
        guard AppModule.tray.isOn() else { return }
        store.prune()
        if let id = waiting { store.close(id); return }
        if let id = converter, case .convert(let c) = mode(of: id) {
            if c.working { store.setMinimized(true, id) } else { store.close(id) }
            return
        }
        let visible = store.filled.filter { !$0.minimized }
        if !visible.isEmpty { visible.forEach { store.setMinimized(true, $0.id) } }
        else if !store.minimized.isEmpty { showAll() }
        else { summon(at: NSEvent.mouseLocation) }
    }

    func show(_ id: UUID) {
        store.prune()
        store.setMinimized(false, id)
        sync()
        place(id)
        panels[id]?.orderFrontRegardless()
    }

    func showAll() { for p in store.filled { show(p.id) } }

    // MARK: Modos e conversão

    func setMode(_ mode: PocketMode, _ id: UUID) {
        guard store[id] != nil else { return }
        modes[id] = mode == .compact ? nil : mode
        sync()
    }

    /// Abre o cartão de formatos. Sem formato em comum ele ainda oferece o ZIP.
    func offerConversion(_ urls: [URL], in id: UUID) {
        guard !urls.isEmpty else { return }
        var paths = urls.map(\.path)
        if case .convert(let c) = mode(of: id) {
            // Um atrasado do mesmo arrasto não reinicia a conversão em andamento: fica no Pocket.
            guard !c.working else { add(urls, to: id); return }
            paths = c.paths + paths.filter { !c.paths.contains($0) }
        }
        setMode(.convert(PocketConversion(paths: paths)), id)
    }

    /// Sai do cartão. `keep` guarda no Pocket o que esperava formato; sem isso, o Pocket que ficar vazio fecha.
    func leaveConversion(_ id: UUID, keep: Bool) {
        guard case .convert(let c) = mode(of: id) else { return }
        // Quem veio da grade volta para ela.
        let cameFromItems = store[id]?.paths.isEmpty == false
        if keep { add(c.paths.map { URL(fileURLWithPath: $0) }, to: id) }
        else { store.discard(c.paths, in: id) }
        setMode(cameFromItems ? .expanded : .compact, id)
        if store[id]?.paths.isEmpty == true { store.close(id) }
    }

    /// Põe no Pocket e, com "Copiar para o Tray" ligado, copia só o que ainda não estava nele.
    func add(_ urls: [URL], to id: UUID) {
        let before = Set(store[id]?.paths ?? [])
        // O mesmo arquivo pode estar guardado por outro caminho (/tmp e /private/tmp): não entra duas vezes.
        let known = Set((store[id]?.urls ?? []).map(\.standardizedFileURL.path))
        store.add(urls.filter { !known.contains($0.standardizedFileURL.path) }, to: id)
        let new = (store[id]?.urls ?? []).filter { !before.contains($0.path) }
        if UserDefaults.standard.bool(forKey: Pref.pocketSync), !new.isEmpty { TrayStore.shared.add(new) }
    }

    func convert(_ id: UUID, _ job: (@escaping ConversionCenter.Finished) -> Void) {
        guard case .convert(var c) = mode(of: id), !c.working else { return }
        c.working = true
        c.error = nil
        setMode(.convert(c), id)
        job { [weak self] made, failures in self?.converted(id, made, failures) }
    }

    /// Os resultados entram no Pocket; se ele foi fechado no meio, vão para o Tray.
    /// A pasta temporária só é apagada quando tudo o que saiu dela foi guardado.
    private func converted(_ id: UUID, _ made: [URL], _ failures: [String]) {
        let staging = Set(made.map { $0.deletingLastPathComponent() })
        func clean() { staging.forEach { try? FileManager.default.removeItem(at: $0) } }
        func toTray() {
            guard !made.isEmpty else { return clean() }
            TrayStore.shared.add(made) { if $0 == made.count { clean() } }
        }
        guard store[id] != nil else { return toTray() }
        let before = store[id]?.paths.count ?? 0
        store.add(made, to: id)
        let stored = (store[id]?.paths.count ?? 0) - before == made.count
        if stored { if UserDefaults.standard.bool(forKey: Pref.pocketSync) { toTray() } else { clean() } }
        guard case .convert(var c) = mode(of: id) else { return }
        if failures.isEmpty, !made.isEmpty, stored {
            store.discard(c.paths, in: id)
            setMode(.expanded, id)
        } else {
            c.working = false
            c.error = failures.first ?? String(localized: "Couldn’t save the result")
            setMode(.convert(c), id)
        }
        // Ocultado no meio da conversão, volta com o resultado ou com o erro.
        show(id)
    }

    // MARK: Janelas

    func sync() {
        // Com a Bandeja desligada as janelas saem; o que está guardado nos Pockets fica.
        let visible = AppModule.tray.isOn() ? store.pockets.filter { !$0.minimized } : []
        if visible.isEmpty { emptyWork?.cancel() }
        for id in modes.keys where store[id] == nil { modes[id] = nil }
        for id in offering where store[id] == nil { offering.remove(id) }
        for (id, panel) in panels where !visible.contains(where: { $0.id == id }) {
            panel.orderOut(nil)
            panel.contentView = nil
            panels[id] = nil
            hovered.remove(id)
            receiving[id] = nil
            if let token = moveWatch.removeValue(forKey: id) { NotificationCenter.default.removeObserver(token) }
            idleWork.removeValue(forKey: id)?.cancel()
        }
        for p in visible {
            if !p.paths.isEmpty { offering.remove(p.id) }
            if let panel = panels[p.id] {
                if panel.frame.size != mode(of: p.id).size {
                    place(p.id)
                    idle(p.id)
                }
            } else {
                panels[p.id] = makePanel(p)
                place(p.id)
                panels[p.id]?.orderFrontRegardless()
                idle(p.id)
            }
        }
    }

    private func makePanel(_ p: PocketStore.Pocket) -> NSPanel {
        let size = mode(of: p.id).size
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        let host = NotchHostingView(rootView: PocketView(id: p.id))
        host.sizingOptions = []
        panel.contentView = host
        // Arrastada pelo cabeçalho (só com o botão apertado: o app também move a janela sozinho).
        let id = p.id
        moveWatch[id] = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if NSEvent.pressedMouseButtons & 1 != 0 { self?.moved(id) }
            }
        }
        return panel
    }

    /// Põe a janela no lugar guardado, no tamanho do modo, sempre dentro de uma tela.
    private func place(_ id: UUID) {
        guard let panel = panels[id], let p = store[id] else { return }
        let size = mode(of: id).size
        let frames = NSScreen.screens.map(\.visibleFrame)
        guard !frames.isEmpty else { return }
        let wanted = Self.frame(anchor: CGPoint(x: p.x, y: p.y), size: size)
        let origin = Self.clamp(wanted.origin, size: size, screens: frames)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    private func moved(_ id: UUID) {
        guard let f = panels[id]?.frame else { return }
        store.move(id, to: CGPoint(x: f.midX - Self.compactSize.width / 2, y: f.maxY))
    }

    /// "Ocultar automaticamente": parado e sem o mouse em cima, o Pocket se minimiza.
    func hover(_ id: UUID, _ on: Bool) {
        if on { hovered.insert(id) } else { hovered.remove(id) }
        idle(id)
    }

    /// Ligado ou desligado nos Ajustes: vale já para os que estão na tela.
    func autoHideChanged() { panels.keys.forEach(idle) }

    private func idle(_ id: UUID) {
        idleWork.removeValue(forKey: id)?.cancel()
        guard UserDefaults.standard.bool(forKey: Pref.pocketAutoHide), !hovered.contains(id),
              store[id]?.paths.isEmpty == false else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if NSEvent.pressedMouseButtons & 1 != 0 { self.idle(id); return }
                self.store.setMinimized(true, id)
            }
        }
        idleWork[id] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }

    // MARK: Geometria

    /// Abaixo do cursor, na tela dele; sem espaço embaixo, acima, para não ficar debaixo do ponteiro.
    nonisolated static func origin(near p: CGPoint, size: CGSize, screens: [(frame: CGRect, visible: CGRect)]) -> CGPoint {
        var origin = CGPoint(x: p.x - size.width / 2, y: p.y - size.height - 40)
        guard let i = ScreenPick.index(of: p, in: screens.map(\.frame)) else { return origin }
        let f = screens[i].visible
        if origin.y < f.minY + 8 { origin.y = p.y + 40 }
        origin.x = min(max(origin.x, f.minX + 8), f.maxX - size.width - 8)
        origin.y = min(max(origin.y, f.minY + 8), f.maxY - size.height - 8)
        return origin
    }

    /// O lugar guardado é o canto superior esquerdo do quadrado; os outros tamanhos abrem centrados nele.
    nonisolated static func frame(anchor: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: anchor.x + (compactSize.width - size.width) / 2, y: anchor.y - size.height, width: size.width, height: size.height)
    }

    /// O canto superior esquerdo para uma janela que vai aparecer perto de `p`.
    private static func corner(near p: CGPoint) -> CGPoint {
        let size = compactSize
        let o = origin(near: p, size: size, screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
        return CGPoint(x: o.x, y: o.y + size.height)
    }

    /// Ao lado dos que já estão à vista: para a direita e, sem espaço na tela, para a esquerda.
    nonisolated static func beside(_ corner: CGPoint, taken: [CGPoint], within: ClosedRange<CGFloat>? = nil) -> CGPoint {
        // Primeiro todas as vagas à direita; só depois as da esquerda.
        let steps = (0...taken.count).map { $0 } + (0...taken.count).dropFirst().map { -$0 }
        let width = compactSize.width
        for step in steps {
            let c = CGPoint(x: corner.x + CGFloat(step) * (width + 10), y: corner.y)
            if let within, c.x < within.lowerBound || c.x + width > within.upperBound { continue }
            if !taken.contains(where: { abs($0.x - c.x) < width && abs($0.y - c.y) < compactSize.height }) { return c }
        }
        return corner
    }

    /// Um canto guardado num monitor que saiu volta para dentro da tela mais próxima.
    nonisolated static func clamp(_ origin: CGPoint, size: CGSize, screens: [CGRect]) -> CGPoint {
        let rect = CGRect(origin: origin, size: size)
        func overlap(_ s: CGRect) -> CGFloat { let i = s.intersection(rect); return i.isNull ? 0 : i.width * i.height }
        func distance(_ s: CGRect) -> CGFloat { hypot(s.midX - rect.midX, s.midY - rect.midY) }
        guard let f = screens.max(by: { overlap($0) != overlap($1) ? overlap($0) < overlap($1) : distance($0) > distance($1) })
        else { return origin }
        return CGPoint(x: min(max(origin.x, f.minX + 8), f.maxX - size.width - 8),
                       y: min(max(origin.y, f.minY + 8), f.maxY - size.height - 8))
    }

    /// Sacudir = inversões de sentido suficientes, cada uma com um tamanho mínimo, em 0,7 s.
    nonisolated static func isShake(_ pts: [(x: CGFloat, t: TimeInterval)], sensitivity: ShakeSensitivity = .normal) -> Bool {
        guard pts.count > sensitivity.reversals + 1 else { return false }
        let far = sensitivity.distance
        var reversals = 0
        var dir: CGFloat = 0
        var extreme = pts[0].x
        for q in pts.dropFirst() {
            let d = q.x - extreme
            if dir >= 0, d < -far { if dir != 0 { reversals += 1 }; dir = -1; extreme = q.x }
            else if dir <= 0, d > far { if dir != 0 { reversals += 1 }; dir = 1; extreme = q.x }
            else if (dir > 0 && q.x > extreme) || (dir < 0 && q.x < extreme) { extreme = q.x }
        }
        return reversals >= sensitivity.reversals
    }

    // MARK: A pasteboard de arrasto

    /// Arrastando um item tirado de um Pocket: balançar não abre outro.
    static var draggingFromPocket = false

    /// A pasteboard de arrasto guarda o conteúdo do ÚLTIMO arrasto mesmo depois que ele acaba. Só vale como
    /// arrasto em andamento se ela mudou desde o último soltar do mouse (senão selecionar texto ou mover
    /// janela, depois de um arrasto de arquivo qualquer, seria lido como arrasto de arquivo).
    private static var settledCount = NSPasteboard(name: .drag).changeCount
    static func dragEnded() {
        settledCount = NSPasteboard(name: .drag).changeCount
        draggingFromPocket = false
    }

    /// Arquivos ou links.
    private static var dragHasFiles: Bool {
        let pb = NSPasteboard(name: .drag)
        return pb.changeCount != settledCount && pb.canReadObject(forClasses: [NSURL.self, NSFilePromiseReceiver.self], options: nil)
    }

    /// Algo que o Tray sabe guardar: arquivo, link ou texto.
    static var dragHasContent: Bool {
        let pb = NSPasteboard(name: .drag)
        return pb.changeCount != settledCount && pb.canReadObject(forClasses: [NSURL.self, NSString.self, NSFilePromiseReceiver.self], options: nil)
    }
}
