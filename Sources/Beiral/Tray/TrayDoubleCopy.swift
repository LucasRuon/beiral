import AppKit

/// ⌘C duas vezes seguidas guarda uma cópia na Bandeja. Só olha o contador da área de transferência (não lê o
/// teclado) e só lê o conteúdo depois da segunda cópia. Portado do Ledge. Desligado de fábrica.
@MainActor
final class TrayDoubleCopy {
    static let shared = TrayDoubleCopy()

    var onDoubleCopy: () -> Void = {
        TrayIntake.add(from: .general, completion: {
            if $0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) }
        })
    }
    /// A última escrita do próprio Beiral na área de transferência: não é um ⌘C seu.
    nonisolated(unsafe) static var ownWrite = -1
    /// O maior intervalo entre as duas cópias.
    static let window: TimeInterval = 0.6

    private var timer: Timer?
    private var count = 0
    private var last: TimeInterval = 0
    private var observer: NSObjectProtocol?
    var isRunning: Bool { timer != nil }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        sync()
    }

    func sync(_ d: UserDefaults = .standard) {
        guard AppModule.tray.isOn(d), d.bool(forKey: Pref.trayDoubleCopy) else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        count = NSPasteboard.general.changeCount
        last = 0
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(count: NSPasteboard.general.changeCount) }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func tick(count current: Int, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard current != count else { return }
        count = current
        // Escrita do app (colar, Pilha, link limpo): não conta e não emenda com a cópia anterior.
        if current == Self.ownWrite {
            last = 0
            return
        }
        if now - last <= Self.window {
            last = 0
            onDoubleCopy()
        } else {
            last = now
        }
    }
}

extension NSPasteboard {
    /// `clearContents` para o que o Beiral escreve, para o "⌘C duas vezes" não contar.
    @discardableResult
    func clearForOwnWrite() -> Int {
        let change = clearContents()
        if name == .general { TrayDoubleCopy.ownWrite = change }
        return change
    }
}
