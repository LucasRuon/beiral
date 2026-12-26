import AppKit

/// Avisa quando há versão nova no repositório (privado). Usa o `gh` já instalado e autenticado:
/// o app não guarda token e a consulta só lê o Info.plist da `main`. Nada sobre o uso é enviado.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum State: Equatable {
        case idle, checking, upToDate
        case available(String)
        case failed(String)
    }

    nonisolated static let repository = "LucasRuon/beiral"
    static let updateCommand = "cd ~/Developer/Beiral && git switch main && git pull --ff-only && ./scripts/build.sh --install"
    nonisolated static let interval: TimeInterval = 24 * 3600

    @Published private(set) var state: State = .idle
    private var timer: Timer?

    var available: String? { if case .available(let v) = state { v } else { nil } }

    var lastCheck: Date? {
        let t = UserDefaults.standard.double(forKey: Pref.updateLastCheck)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    private var enabled: Bool { UserDefaults.standard.bool(forKey: Pref.updateCheck) }

    func start() {
        // O que a última consulta achou continua valendo depois de reabrir.
        if enabled, let v = UserDefaults.standard.string(forKey: Pref.updateAvailable), AppVersion.isNewer(v, than: AppVersion.current) {
            state = .available(v)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkIfDue() } }
        t.tolerance = 600
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Desligar o aviso tira na hora o que já estava à vista; religar volta a mostrar.
    func preferenceChanged() {
        guard state != .checking else { return }
        if !enabled {
            state = .idle
            LiveActivityService.shared.remove("update")
        } else if let v = UserDefaults.standard.string(forKey: Pref.updateAvailable), AppVersion.isNewer(v, than: AppVersion.current) {
            state = .available(v)
        } else {
            checkIfDue()
        }
    }

    nonisolated static func isDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        // Relógio que voltou não pode travar a consulta para sempre.
        return abs(now.timeIntervalSince(last)) >= interval
    }

    private func checkIfDue() {
        guard enabled else { return }
        // O aviso que não pôde ser visto (tela cheia, bloqueio) sai na próxima hora.
        if let available { announce(available) }
        if Self.isDue(last: lastCheck, now: Date()) { check(manual: false) }
    }

    static var gh: URL? {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let fake = env["BEIRAL_GH"] { return URL(fileURLWithPath: fake) }
        for p in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "\(NSHomeDirectory())/.local/bin/gh"]
        where FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        return nil
    }

    func check(manual: Bool = true) {
        guard state != .checking else { return }
        guard let tool = Self.gh else {
            state = .failed(String(localized: "The GitHub CLI (gh) isn’t installed on this Mac."))
            return
        }
        let previous = state
        state = .checking
        DispatchQueue.global(qos: .utility).async {
            let remote = Self.remoteVersion(tool: tool)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(remote, previous: previous, manual: manual) } }
        }
    }

    private func finish(_ remote: String?, previous: State, manual: Bool) {
        // Aviso desligado enquanto a consulta automática rodava: o resultado não aparece.
        if !manual && !enabled { state = .idle; return }
        guard let remote else {
            // Sem rede não apaga um aviso que já existia.
            if case .available = previous { state = previous }
            else { state = .failed(String(localized: "Couldn’t query the repository. Check the network and `gh auth status`.")) }
            return
        }
        // Só a consulta que deu certo conta o dia: sem rede, tenta de novo na próxima hora.
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Pref.updateLastCheck)
        guard AppVersion.isNewer(remote, than: AppVersion.current) else {
            UserDefaults.standard.removeObject(forKey: Pref.updateAvailable)
            state = .upToDate
            return
        }
        UserDefaults.standard.set(remote, forKey: Pref.updateAvailable)
        state = .available(remote)
        announce(remote)
    }

    /// Quanto o "Lembrar" espera para mostrar o cartão de novo.
    nonisolated static let remindAfter: TimeInterval = 4 * 3600

    /// Uma vez por versão, fora as que você pulou; o "Lembrar" adia.
    nonisolated static func shouldAnnounce(_ version: String, notified: String?, skipped: String?, remindAt: Double, now: Date) -> Bool {
        version != notified && version != skipped && now.timeIntervalSince1970 >= remindAt
    }

    /// Cartão sob o notch; o menu e os Ajustes continuam mostrando a versão.
    func announce(_ version: String, force: Bool = false) {
        let d = UserDefaults.standard
        // Só marca como mostrado o que dá para ver agora.
        guard force || Self.shouldAnnounce(version, notified: d.string(forKey: Pref.updateNotified), skipped: d.string(forKey: Pref.updateSkipped),
                                           remindAt: d.double(forKey: Pref.updateRemindAt), now: Date()),
              LiveActivity.Kind.update.isAllowed(master: Preferences.liveActivitiesEnabled),
              !LockScreenService.shared.isLocked, NotchManager.current?.canShow(.updates) ?? false else { return }
        if !force { d.set(version, forKey: Pref.updateNotified) }
        LiveActivityService.shared.post(
            LiveActivity(id: "update", kind: .update, symbol: "arrow.down.circle.fill", tint: .blue,
                         title: String(localized: "New version"), detail: version, progress: nil, priority: 30,
                         inlineDetail: version, card: .update(version)),
            duration: 15)
    }

    /// "Atualizar": o app não se instala sozinho; copia o comando e abre a página que o explica.
    func updateNow() {
        NSPasteboard.general.clearForOwnWrite()
        NSPasteboard.general.setString(Self.updateCommand, forType: .string)
        LiveActivityService.shared.remove("update")
        SettingsWindowController.shared.show(page: .about)
    }

    func remindLater(now: Date = Date()) {
        UserDefaults.standard.set(now.timeIntervalSince1970 + Self.remindAfter, forKey: Pref.updateRemindAt)
        UserDefaults.standard.removeObject(forKey: Pref.updateNotified)
        LiveActivityService.shared.remove("update")
    }

    /// Esta versão não aparece mais no notch; a próxima aparece.
    func skip(_ version: String) {
        UserDefaults.standard.set(version, forKey: Pref.updateSkipped)
        LiveActivityService.shared.remove("update")
    }

    /// Versão escrita no Info.plist da `main`.
    nonisolated static func version(inPlist data: Data) -> String? {
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        return (plist as? [String: Any])?["CFBundleShortVersionString"] as? String
    }

    private nonisolated static func remoteVersion(tool: URL) -> String? {
        let p = Process()
        p.executableURL = tool
        p.arguments = ["api", "-H", "Accept: application/vnd.github.raw+json",
                       "repos/\(repository)/contents/Resources/Info.plist?ref=main"]
        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let timeout = DispatchWorkItem { p.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: timeout)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timeout.cancel()
        guard p.terminationStatus == 0 else { return nil }
        return version(inPlist: data)
    }
}
