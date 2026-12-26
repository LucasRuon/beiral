import AppKit
import SwiftUI

/// A troca de nome (fase 65): o MeuNotch virou Beiral. Na primeira abertura, o que era dele é copiado para os
/// lugares novos; nada é movido nem apagado, então o app antigo continua abrindo com os dados de antes.
/// Aqui, e só aqui, o nome antigo aparece de propósito.
struct Rename {
    static let oldName = "MeuNotch"
    static let oldBundleID = "com.lucasruon.MeuNotch"
    static let oldKeychainService = "com.lucasruon.MeuNotch.historico"
    static let done = "migratedFromMeuNotch"
    static let noticePending = "renameNoticePending"

    /// Uma pasta antiga e para onde ela vai.
    struct Folder: Equatable {
        var old: URL
        var new: URL
    }

    var support: Folder
    var caches: Folder
    var pictures: Folder
    var oldDomain: String
    var defaults: UserDefaults = .standard
    /// Os testes usam outra marca: rodar o app com dados de mentira não desliga a migração de verdade.
    var doneKey = Rename.done
    /// O que a tentativa em curso criou.
    static let journal = "renameCopied"

    /// Os lugares de verdade. Com `BEIRAL_DEBUG` e uma pasta de dados de teste, só há migração se a pasta antiga
    /// e o domínio antigo também forem de teste: um teste nunca lê os dados reais.
    static func current(environment env: [String: String] = ProcessInfo.processInfo.environment) -> Rename? {
        let fm = FileManager.default
        func folder(_ directory: FileManager.SearchPathDirectory) -> Folder {
            let base = fm.urls(for: directory, in: .userDomainMask)[0]
            return Folder(old: base.appendingPathComponent(oldName, isDirectory: true),
                          new: base.appendingPathComponent("Beiral", isDirectory: true))
        }
        guard env["BEIRAL_DEBUG"] != nil, let data = env["BEIRAL_DATA_DIR"] else {
            return Rename(support: folder(.applicationSupportDirectory), caches: folder(.cachesDirectory),
                          pictures: folder(.picturesDirectory), oldDomain: oldBundleID)
        }
        guard let legacy = env["BEIRAL_LEGACY_DIR"], let domain = env["BEIRAL_LEGACY_DOMAIN"] else { return nil }
        let old = URL(fileURLWithPath: legacy, isDirectory: true), new = URL(fileURLWithPath: data, isDirectory: true)
        return Rename(support: Folder(old: old.appendingPathComponent("support"), new: new),
                      caches: Folder(old: old.appendingPathComponent("caches"), new: new.appendingPathComponent("captura-temporaria")),
                      pictures: Folder(old: old.appendingPathComponent("pictures"), new: new.appendingPathComponent("Capturas")),
                      oldDomain: domain, doneKey: done + ".teste")
    }

    private var oldPreferences: [String: Any] { defaults.persistentDomain(forName: oldDomain) ?? [:] }

    /// Há o que trazer e ainda não foi trazido.
    var isPending: Bool {
        !defaults.bool(forKey: doneKey)
            && (FileManager.default.fileExists(atPath: support.old.path) || !oldPreferences.isEmpty)
    }

    /// Copia tudo ou nada: se falhar (ou o app for encerrado no meio), o que a tentativa criou é apagado, para a
    /// próxima não ficar com dados velhos (o MeuNotch pode ter sido usado nesse meio-tempo).
    func migrate() throws {
        discardAttempt()
        do { try copyEverything() } catch {
            discardAttempt()
            throw error
        }
        defaults.removeObject(forKey: Self.journal)
    }

    /// Só apaga o que está anotado como criado aqui; o que já existia no destino nunca entra na lista.
    private func discardAttempt() {
        for path in defaults.stringArray(forKey: Self.journal) ?? [] { Self.remove(URL(fileURLWithPath: path)) }
        defaults.removeObject(forKey: Self.journal)
    }

    private static func remove(_ url: URL) {
        let fm = FileManager.default
        // Um arquivo "Bloqueado" no Finder não sai sem ser destravado.
        setLocked(false, url)
        for case let child as URL in fm.enumerator(at: url, includingPropertiesForKeys: nil) ?? .init() { setLocked(false, child) }
        try? fm.removeItem(at: url)
    }

    private static func isLocked(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isUserImmutableKey]))?.isUserImmutable == true
    }

    private static func setLocked(_ locked: Bool, _ url: URL) {
        guard isLocked(url) != locked else { return }
        var url = url, values = URLResourceValues()
        values.isUserImmutable = locked
        try? url.setResourceValues(values)
    }

    private func copyEverything() throws {
        let old = oldPreferences
        var folders = [support, caches]
        // Pasta de capturas escolhida por você continua onde está; só a de fábrica muda de nome.
        let chosen = old[Pref.captureFolder] as? String ?? ""
        if chosen.isEmpty || chosen == pictures.old.path { folders.append(pictures) }
        var created: [String] = []
        for folder in folders {
            try Self.copy(folder.old, into: folder.new) {
                created.append($0.path)
                defaults.set(created, forKey: Self.journal)
            }
        }
        // Só o que o app escreveu com caminhos dentro; arquivos seus (Bandeja, notas) não são tocados.
        for file in ["Pockets/pockets.json", "quick-actions.json", "video-history.json"] {
            try Self.rewritePaths(in: support.new.appendingPathComponent(file), folders)
        }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(Self.rewrite(value, folders), forKey: key)
        }
        defaults.set(true, forKey: Self.noticePending)
        defaults.set(true, forKey: doneKey)
    }

    /// Junta `old` em `new` sem sobrescrever. Cada item é copiado com outro nome e só então recebe o definitivo:
    /// uma cópia interrompida nunca fica com cara de pronta. No mesmo disco a cópia é um clone do APFS.
    static func copy(_ old: URL, into new: URL, created: (URL) -> Void = { _ in }) throws {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: old.path) else {
            if fm.fileExists(atPath: old.path) { throw CocoaError(.fileReadNoPermission) }
            return
        }
        let mode = (try? fm.attributesOfItem(atPath: old.path))?[.posixPermissions]
        try fm.createDirectory(at: new, withIntermediateDirectories: true,
                               attributes: mode.map { [.posixPermissions: $0] })
        for name in names {
            let from = old.appendingPathComponent(name), to = new.appendingPathComponent(name)
            let type = try fm.attributesOfItem(atPath: from.path)[.type] as? FileAttributeType
            // O socket dos agentes (e o que mais não for arquivo) é recriado pelo app.
            guard type == .typeRegular || type == .typeDirectory || type == .typeSymbolicLink else { continue }
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: to.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue, type == .typeDirectory { try copy(from, into: to, created: created) }
                continue
            }
            // Nome curto: somado ao do arquivo, um nome comprido passaria do limite.
            let partial = new.appendingPathComponent(".migrando-" + UUID().uuidString)
            created(partial)
            try fm.copyItem(at: from, to: partial)
            // Um arquivo "Bloqueado" não pode ser renomeado: destrava, renomeia e trava de novo.
            let locked = type != .typeSymbolicLink && isLocked(partial)
            if locked { setLocked(false, partial) }
            created(to)
            try fm.moveItem(at: partial, to: to)
            if locked { setLocked(true, to) }
        }
    }

    /// Troca o começo de um caminho que apontava para uma pasta antiga.
    static func rewrite(_ value: Any, _ folders: [Folder]) -> Any {
        switch value {
        case let text as String:
            for folder in folders {
                let old = folder.old.path
                if text == old || text.hasPrefix(old + "/") { return folder.new.path + text.dropFirst(old.count) }
            }
            return text
        case let list as [Any]: return list.map { rewrite($0, folders) }
        case let map as [String: Any]: return map.mapValues { rewrite($0, folders) }
        default: return value
        }
    }

    private static func rewritePaths(in file: URL, _ folders: [Folder]) throws {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) else { return }
        let new = rewrite(json, folders)
        guard !(json as AnyObject).isEqual(new) else { return }
        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions]
        try JSONSerialization.data(withJSONObject: new, options: .withoutEscapingSlashes).write(to: file, options: .atomic)
        if let mode { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
    }

    // MARK: Hooks dos agentes

    /// Os hooks e a barra de status instalados chamam os scripts na pasta antiga. Em vez de mexer na configuração
    /// dos agentes, os scripts antigos passam a chamar os novos; "Atualizar" em Ajustes > Agentes troca o caminho.
    func forwardScripts() {
        let fm = FileManager.default
        for name in ["agent-hook.sh", "statusline.sh"] {
            let old = support.old.appendingPathComponent(name), new = support.new.appendingPathComponent(name)
            guard fm.fileExists(atPath: old.path), fm.fileExists(atPath: new.path) else { continue }
            if name == "agent-hook.sh" { HookInstaller.refreshScript(at: new.path) }
            else { HookInstaller.refreshStatusline(at: new.path) }
            // Sem o novo, o hook ainda responde o JSON que alguns agentes exigem e sai com sucesso.
            let answer = name == "agent-hook.sh"
                ? #"case "$1:$3" in cursor:*|antigravity:*|codex:Stop|codex:SubagentStop) echo '{}' ;; esac"# : ""
            let script = """
            #!/bin/sh
            # MeuNotch became Beiral: pass it on to the new script.
            new="\(new.path)"
            [ -x "$new" ] && exec "$new" "$@"
            cat >/dev/null
            \(answer)
            exit 0

            """
            try? script.write(to: old, atomically: true, encoding: .utf8)
            chmod(old.path, 0o755)
        }
    }

    // MARK: Menu PDF

    /// O atalho "MeuNotch" do menu PDF vira "Beiral". Só o que aponta para o app antigo é tocado.
    static func renamePDFService(_ service: PDFService = PDFService()) {
        let fm = FileManager.default
        let old = service.folder.appendingPathComponent(oldName)
        guard let target = try? fm.destinationOfSymbolicLink(atPath: old.path),
              URL(fileURLWithPath: target).lastPathComponent == oldName + ".app" else { return }
        guard (try? service.install()) != nil else { return }
        try? fm.removeItem(at: old)
    }

    // MARK: Na abertura

    /// Antes de tudo (nada leu nem gravou ainda). Pode encerrar o app, a pedido.
    @MainActor static func runAtLaunch() {
        guard let rename = current() else { return }
        let real = rename.oldDomain == oldBundleID
        if rename.isPending {
            if real, !closeOldApp(copying: true) { exit(0) }
            while true {
                do {
                    try rename.migrate()
                    if real { renamePDFService() }
                    break
                } catch {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Couldn’t copy the \(Rename.oldName) data")
                    alert.informativeText = String(localized: "\(error.localizedDescription)\n\nNothing was deleted. Without copying, Beiral doesn’t open, so it doesn’t start with half the data.")
                    alert.addButton(withTitle: String(localized: "Try Again"))
                    alert.addButton(withTitle: String(localized: "Quit"))
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() != .alertFirstButtonReturn { exit(0) }
                }
            }
        } else if real, rename.defaults.bool(forKey: done), !closeOldApp(copying: false) {
            exit(0)
        }
        if rename.defaults.bool(forKey: rename.doneKey) { rename.forwardScripts() }
    }

    static var oldApps: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: oldBundleID)
    }

    /// Os dois juntos são dois notches, e os dados mudariam no meio da cópia. `false` = desistir de abrir.
    @MainActor private static func closeOldApp(copying: Bool) -> Bool {
        guard !oldApps.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "\(Rename.oldName) is open")
        alert.informativeText = String(localized: "\(Rename.oldName) is now called Beiral. Close the old one to continue: ")
            + (copying ? String(localized: "what belongs to it is copied, nothing is deleted.") : String(localized: "the two together make two notches."))
        alert.addButton(withTitle: String(localized: "Close \(Rename.oldName)"))
        alert.addButton(withTitle: String(localized: "Quit Beiral"))
        NSApp.activate(ignoringOtherApps: true)
        while alert.runModal() == .alertFirstButtonReturn {
            oldApps.forEach { $0.terminate() }
            // Gravando, ele salva antes de sair.
            for _ in 0..<150 where !oldApps.allSatisfy(\.isTerminated) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            if oldApps.allSatisfy(\.isTerminated) { return true }
            // Ele pode estar perguntando se salva uma edição: espera a resposta em vez de sumir.
            alert.messageText = String(localized: "\(Rename.oldName) is still open")
            alert.informativeText = String(localized: "Answer what it asks (saving an edit, for example) and try again.")
        }
        return false
    }

    // MARK: Caminhos guardados

    /// Um arquivo que estava nas pastas antigas, na cópia nova (se ela existe).
    static func relocated(_ path: String, _ folders: [Folder]) -> String {
        let new = rewrite(path, folders) as? String ?? path
        return new != path && FileManager.default.fileExists(atPath: new) ? new : path
    }

    /// Para o histórico cifrado, que só pode ser ajustado depois de aberto.
    static func relocated(_ path: String) -> String {
        guard let rename = current(), rename.defaults.bool(forKey: rename.doneKey) else { return path }
        return relocated(path, [rename.support, rename.pictures])
    }
}

/// O aviso da primeira abertura com o nome novo.
struct RenameNoticeView: View {
    static let oldAppURL = URL(fileURLWithPath: "/Applications/MeuNotch.app")
    @State private var hasOldApp = Bundle(url: oldAppURL)?.bundleIdentifier == Rename.oldBundleID

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Rename.oldName) Is Now Beiral").font(.title2.weight(.semibold))
                    Text("Settings, notes, Shelf, history and captures were copied. The old ones stay in the \(Rename.oldName) folders until you delete them.")
                        .foregroundStyle(.secondary)
                }
            }
            row("lock.shield", String(localized: "macOS will ask for the permissions again"),
                String(localized: "To macOS it is another app: Screen Recording, Accessibility, Full Disk Access, Microphone, Camera, Calendars, Contacts and the others you used."))
            row("key", String(localized: "History key"),
                String(localized: "If macOS asks whether Beiral can read the \(Rename.oldName) key in the Keychain, choose Always Allow."))
            row("power", String(localized: "Open at login and Share"),
                String(localized: "Turn them on again in Settings > General and in System Settings > Sharing. Actions in the Shortcuts app need to be added again."))
            row("sparkles", String(localized: "AI agents"),
                String(localized: "The installed hooks keep working. Use Update in Settings > Agents to point them to Beiral."))
            if hasOldApp {
                row("trash", String(localized: "Delete the old app"), String(localized: "Open alongside, it would duplicate the notch, and \(Rename.oldName.lowercased()):// links may open the old one."))
            }
            HStack {
                if hasOldApp {
                    Button("Move \(Rename.oldName).app to the Trash") {
                        NSWorkspace.shared.recycle([Self.oldAppURL]) { _, error in
                            DispatchQueue.main.async { if error == nil { hasOldApp = false } }
                        }
                    }
                }
                Spacer()
                Button("View Permissions") { SettingsWindowController.shared.show(page: .permissions) }
                Button("Got It") { AppWindowController.rename.close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        // Sem largura fixa a janela mede o texto em uma coluna estreita e fica altíssima.
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
