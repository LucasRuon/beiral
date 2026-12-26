import Foundation
import Testing
@testable import Beiral

@Suite struct VersionTests {
    @Test func comparaNumeroANumero() {
        #expect(AppVersion.isNewer("0.10.0", than: "0.9.0"))
        #expect(AppVersion.isNewer("1.0", than: "0.19.0"))
        #expect(!AppVersion.isNewer("1.0", than: "1.0.0"))
        #expect(!AppVersion.isNewer("0.18.0", than: "0.19.0"))
    }

    @Test func leAVersaoDoInfoPlist() {
        let plist = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>0.20.0</string></dict></plist>
        """.utf8)
        #expect(UpdateChecker.version(inPlist: plist) == "0.20.0")
        #expect(UpdateChecker.version(inPlist: Data("{\"message\":\"Not Found\"}".utf8)) == nil)
    }

    @Test func consultaUmaVezPorDia() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(UpdateChecker.isDue(last: nil, now: now))
        #expect(!UpdateChecker.isDue(last: now.addingTimeInterval(-3600), now: now))
        #expect(UpdateChecker.isDue(last: now.addingTimeInterval(-25 * 3600), now: now))
        // Relógio acertado para trás: não espera a data gravada chegar.
        #expect(UpdateChecker.isDue(last: now.addingTimeInterval(30 * 24 * 3600), now: now))
    }
}

@Suite struct LaunchScreenTests {
    @Test func primeiraAberturaMostraOTour() {
        #expect(LaunchScreen.pick(isFirstRun: true, lastSeen: nil, current: "0.19.0") == .tour)
    }

    @Test func quemJaUsavaVeAsNovidadesUmaVez() {
        #expect(LaunchScreen.pick(isFirstRun: false, lastSeen: nil, current: "0.19.0") == .news)
        #expect(LaunchScreen.pick(isFirstRun: false, lastSeen: "0.18.0", current: "0.19.0") == .news)
        #expect(LaunchScreen.pick(isFirstRun: false, lastSeen: "0.19.0", current: "0.19.0") == .nothing)
        // Voltar para uma versão antiga não reabre a janela.
        #expect(LaunchScreen.pick(isFirstRun: false, lastSeen: "0.20.0", current: "0.19.0") == .nothing)
    }

    @Test func primeiraVezSoSemPreferenciasNemDados() {
        let domain = testSuiteName()
        let d = UserDefaults(suiteName: domain)!
        defer { d.removePersistentDomain(forName: domain) }
        #expect(Preferences.isFirstRun(d, domain: domain, hasData: false))
        #expect(!Preferences.isFirstRun(d, domain: domain, hasData: true))
        d.set(true, forKey: "x")
        #expect(!Preferences.isFirstRun(d, domain: domain, hasData: false))
    }

    @Test func notasComecamNaVersaoDoApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        #expect(ReleaseNote.all.first?.version == UpdateChecker.version(inPlist: data))
        #expect(ReleaseNote.all.map(\.version) == ["1.0.0"])
        for (newer, older) in zip(ReleaseNote.all, ReleaseNote.all.dropFirst()) {
            #expect(AppVersion.isNewer(newer.version, than: older.version))
        }
        #expect(ReleaseNote.unseen(since: nil).count == 1)
        #expect(ReleaseNote.unseen(since: ReleaseNote.all[0].version).isEmpty)
    }
}

@Suite struct PermissionTests {
    @Test func negadaSoAbreOsAjustes() {
        for p in AppPermission.allCases {
            #expect(p.action(for: .denied) == .openSettings)
            #expect(p.action(for: .granted) == .none)
            #expect(p.settingsURL.absoluteString.contains("Privacy_"))
        }
        #expect(AppPermission.calendar.action(for: .notAsked) == .request("Permitir"))
        #expect(AppPermission.fullDisk.action(for: .notAsked) == .openSettings)
        #expect(AppPermission.downloads.action(for: .off) == .request("Ligar"))
    }

    @Test func permissaoSemORecursoOfereceLigar() {
        #expect(AppPermission.feature(on: false) == .off)
        #expect(AppPermission.accessibility.action(for: AppPermission.feature(on: false)) == .request("Ligar"))
        #expect(AppPermission.screenAudio.action(for: .denied) == .openSettings)
        #expect(AppPermission.screenAudio.title(for: .denied) == "Não concedida")
    }

    @Test func previaDaMensagemUsaOTextoDoAviso() {
        #expect(MessagesStore.noticeDetail(text: "oi", count: 1, hidden: false) == "oi")
        #expect(MessagesStore.noticeDetail(text: "oi", count: 1, hidden: true) == "Nova mensagem")
        #expect(MessagesStore.noticeDetail(text: "oi", count: 3, hidden: true) == "3 mensagens")
    }

    @Test func bancoInexistenteOuLegivel() throws {
        #expect(AppPermission.diskState(path: "/nao/existe/chat.db") == .unknown)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("beiral-\(UUID().uuidString)")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(AppPermission.diskState(path: file.path) == .granted)
    }

    @Test func avisoDeVersaoRespeitaAChaveDele() {
        let domain = testSuiteName()
        let d = UserDefaults(suiteName: domain)!
        defer { d.removePersistentDomain(forName: domain) }
        #expect(!LiveActivity.Kind.update.isAllowed(master: true, d))
        d.set(true, forKey: Pref.updateCheck)
        #expect(LiveActivity.Kind.update.isAllowed(master: true, d))
        #expect(!LiveActivity.Kind.update.isAllowed(master: false, d))
    }
}
