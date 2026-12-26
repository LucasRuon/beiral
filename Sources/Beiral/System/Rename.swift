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
            # O MeuNotch virou Beiral: repassa ao script novo.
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
                    alert.messageText = "Não consegui copiar os dados do MeuNotch"
                    alert.informativeText = "\(error.localizedDescription)\n\nNada foi apagado. Sem copiar, o Beiral não abre, para não começar com dados pela metade."
                    alert.addButton(withTitle: "Tentar de novo")
                    alert.addButton(withTitle: "Sair")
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
        alert.messageText = "O MeuNotch está aberto"
        alert.informativeText = "O MeuNotch agora se chama Beiral. Feche o antigo para continuar: "
            + (copying ? "o que é dele é copiado, nada é apagado." : "os dois juntos são dois notches.")
        alert.addButton(withTitle: "Fechar o MeuNotch")
        alert.addButton(withTitle: "Sair do Beiral")
        NSApp.activate(ignoringOtherApps: true)
        while alert.runModal() == .alertFirstButtonReturn {
            oldApps.forEach { $0.terminate() }
            // Gravando, ele salva antes de sair.
            for _ in 0..<150 where !oldApps.allSatisfy(\.isTerminated) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            if oldApps.allSatisfy(\.isTerminated) { return true }
            // Ele pode estar perguntando se salva uma edição: espera a resposta em vez de sumir.
            alert.messageText = "O MeuNotch ainda está aberto"
            alert.informativeText = "Responda ao que ele perguntar (salvar uma edição, por exemplo) e tente de novo."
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
                    Text("O MeuNotch agora é Beiral").font(.title2.weight(.semibold))
                    Text("Ajustes, notas, Bandeja, histórico e capturas foram copiados. Os antigos continuam nas pastas do MeuNotch até você apagar.")
                        .foregroundStyle(.secondary)
                }
            }
            row("lock.shield", "O macOS vai pedir as permissões de novo",
                "Para ele é outro app: Gravação de Tela, Acessibilidade, Acesso total ao disco, Microfone, Câmera, Calendários, Contatos e as demais que você usava.")
            row("key", "Chave do histórico",
                "Se o macOS perguntar se o Beiral pode ler a chave do MeuNotch nas Chaves, escolha Permitir Sempre.")
            row("power", "Abrir no login e Compartilhar",
                "Ligue de novo em Ajustes > Geral e nos Ajustes do Sistema > Compartilhamento. Ações no app Atalhos precisam ser adicionadas outra vez.")
            row("sparkles", "Agentes de IA",
                "Os hooks instalados continuam funcionando. Use Atualizar em Ajustes > Agentes para apontarem para o Beiral.")
            if hasOldApp {
                row("trash", "Apague o app antigo", "Aberto junto, ele duplicaria o notch, e links meunotch:// podem abrir o antigo.")
            }
            HStack {
                if hasOldApp {
                    Button("Mover o MeuNotch.app para a Lixeira") {
                        NSWorkspace.shared.recycle([Self.oldAppURL]) { _, error in
                            DispatchQueue.main.async { if error == nil { hasOldApp = false } }
                        }
                    }
                }
                Spacer()
                Button("Ver as permissões") { SettingsWindowController.shared.show(page: .permissions) }
                Button("Entendi") { AppWindowController.rename.close() }.keyboardShortcut(.defaultAction)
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
