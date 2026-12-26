import AppKit
import Carbon.HIToolbox

/// ⇧⌘3, ⇧⌘4 e ⇧⌘5 para o Beiral, só por um clique seu e com volta. Portado do Printou, com duas diferenças:
/// o que havia antes é guardado e devolvido como estava, e os atalhos de copiar (⌃⇧⌘3 e ⌃⇧⌘4) continuam do macOS.
@MainActor
enum SystemShortcuts {
    /// Onde o macOS guarda os atalhos dele. Com a pasta de teste, um domínio de mentira: o teste não muda o Mac.
    nonisolated static var domain: String { isTesting ? "com.lucasruon.Beiral.teste.symbolichotkeys" : "com.apple.symbolichotkeys" }
    private static let key = "AppleSymbolicHotKeys"
    nonisolated private static var isTesting: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["BEIRAL_DEBUG"] != nil && env["BEIRAL_DATA_DIR"] != nil
    }

    /// Cada combinação: o número do atalho no macOS, os parâmetros de fábrica dele e a ação daqui que a recebe.
    nonisolated static let taken: [(id: String, parameters: [Int], action: ShortcutAction, code: Int)] = [
        ("28", [51, 20, 1_179_648], .shotFullscreen, kVK_ANSI_3),
        ("30", [52, 21, 1_179_648], .shotArea, kVK_ANSI_4),
        ("184", [53, 23, 1_179_648], .shotAllInOne, kVK_ANSI_5),
    ]

    /// O que havia antes: a entrada de cada atalho do macOS (ausente quando ele nunca tinha sido mexido) e o
    /// atalho gravado em cada ação daqui.
    struct Backup: Equatable {
        var system: [String: [String: Any]]
        var actions: [String: String]
        var captureShortcuts: Bool

        static func == (a: Backup, b: Backup) -> Bool { NSDictionary(dictionary: a.plist).isEqual(to: b.plist) }

        var plist: [String: Any] { ["system": system, "actions": actions, "captureShortcuts": captureShortcuts] }

        init(system: [String: [String: Any]], actions: [String: String], captureShortcuts: Bool) {
            self.system = system
            self.actions = actions
            self.captureShortcuts = captureShortcuts
        }

        init?(plist: [String: Any]?) {
            guard let plist, let system = plist["system"] as? [String: [String: Any]],
                  let actions = plist["actions"] as? [String: String] else { return nil }
            self.init(system: system, actions: actions, captureShortcuts: plist["captureShortcuts"] as? Bool ?? true)
        }
    }

    /// Os atalhos do macOS desligados, mantendo a combinação de cada um.
    nonisolated static func disabled(_ all: [String: Any]) -> [String: Any] {
        var all = all
        for item in taken {
            var entry = all[item.id] as? [String: Any] ?? ["value": ["parameters": item.parameters, "type": "standard"]]
            entry["enabled"] = false
            all[item.id] = entry
        }
        return all
    }

    /// Como estavam. O que nunca tinha sido mexido volta a ficar ligado, com a combinação de fábrica.
    nonisolated static func restored(_ all: [String: Any], from system: [String: [String: Any]]) -> [String: Any] {
        var all = all
        for item in taken {
            all[item.id] = system[item.id] ?? ["enabled": true, "value": ["parameters": item.parameters, "type": "standard"]]
        }
        return all
    }

    nonisolated static func combination(_ code: Int) -> KeyShortcut { KeyShortcut(code: code, modifiers: shiftKey | cmdKey) }

    static func isAdopted(_ d: UserDefaults = .standard) -> Bool { d.dictionary(forKey: Pref.systemShortcutsBackup) != nil }

    /// As combinações que hoje são do Beiral no lugar do macOS.
    static func adopted(_ d: UserDefaults = .standard) -> Set<KeyShortcut> {
        isAdopted(d) ? Set(taken.map { combination($0.code) }) : []
    }

    /// Passa as três combinações para o Beiral. `false` quando não deu para mudar o macOS (nada muda aqui).
    @discardableResult
    static func adopt(_ d: UserDefaults = .standard, system: SystemHotKeyStore = .macOS) -> Bool {
        // Com o módulo desligado os atalhos daqui não existem: as teclas ficariam sem função.
        guard AppModule.capture.isOn(d), !isAdopted(d), let before = system.read() else { return false }
        let backup = Backup(
            system: before.filter { key, _ in taken.contains { $0.id == key } }.compactMapValues { $0 as? [String: Any] },
            // Igual ao de fábrica é "não escolhido": na volta, é só apagar.
            actions: Dictionary(uniqueKeysWithValues: taken.compactMap { item in
                d.string(forKey: item.action.prefKey).flatMap { $0 == item.action.standard.stored ? nil : (item.action.rawValue, $0) }
            }),
            captureShortcuts: d.bool(forKey: Pref.captureShortcuts))
        // A volta é gravada antes da ida: uma queda no meio não perde como era.
        d.set(backup.plist, forKey: Pref.systemShortcutsBackup)
        guard system.write(disabled(before)) else {
            d.removeObject(forKey: Pref.systemShortcutsBackup)
            return false
        }
        // Outra ação que já usava uma delas fica sem atalho: a combinação não dispara duas coisas.
        let combinations = Set(taken.map { combination($0.code) })
        for action in ShortcutAction.allCases where !taken.contains(where: { $0.action == action }) {
            if let keys = action.current(d), combinations.contains(keys) { d.set("", forKey: action.prefKey) }
        }
        for item in taken { d.set(combination(item.code).stored, forKey: item.action.prefKey) }
        d.set(true, forKey: Pref.captureShortcuts)
        return true
    }

    /// Devolve ao macOS o que era dele, e às ações daqui o atalho de antes. O que você trocou depois fica.
    @discardableResult
    static func giveBack(_ d: UserDefaults = .standard, system: SystemHotKeyStore = .macOS) -> Bool {
        guard let backup = Backup(plist: d.dictionary(forKey: Pref.systemShortcutsBackup)), let now = system.read(),
              system.write(restored(now, from: backup.system)) else { return false }
        for item in taken where d.string(forKey: item.action.prefKey) == combination(item.code).stored {
            if let old = backup.actions[item.action.rawValue] {
                d.set(old, forKey: item.action.prefKey)
            } else {
                d.removeObject(forKey: item.action.prefKey)
            }
        }
        d.set(backup.captureShortcuts, forKey: Pref.captureShortcuts)
        d.removeObject(forKey: Pref.systemShortcutsBackup)
        return true
    }

    /// O clique em Ajustes: explica o que muda e pergunta.
    static func confirmAdopt() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 in Beiral?")
        var text = String(localized: "⇧⌘3 will capture the screen, ⇧⌘4 an area and ⇧⌘5 opens All-in-One. The three macOS capture shortcuts are turned off until you give them back, right here. They stay off with Beiral closed. The copy ones (⌃⇧⌘3 and ⌃⇧⌘4) remain with macOS.")
        if Rival.printou.isRunning {
            text += String(localized: "\n\nPrintou is open: if it uses the same keys, close it or change its shortcuts.")
        }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier?.lowercased().contains("cleanshot") == true }) {
            text += String(localized: "\n\nCleanShot is open and uses the same keys: close it or change its shortcuts.")
        }
        alert.informativeText = text
        // Um ↩ de quem estava digitando não pode mudar os atalhos do Mac: confirmar é só no clique.
        alert.addButton(withTitle: String(localized: "Use in Beiral")).keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func failed() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Couldn’t change the macOS shortcuts")
        alert.informativeText = String(localized: "Nothing was changed. You can do it by hand in System Settings > Keyboard > Keyboard Shortcuts > Screenshots.")
        alert.runModal()
    }
}

/// Leitura e escrita dos atalhos do macOS, separadas para o teste não tocar neles.
struct SystemHotKeyStore {
    var read: () -> [String: Any]?
    var write: ([String: Any]) -> Bool

    static var macOS: SystemHotKeyStore {
        let domain = SystemShortcuts.domain as CFString
        let real = SystemShortcuts.domain == "com.apple.symbolichotkeys"
        let key = "AppleSymbolicHotKeys" as CFString
        return SystemHotKeyStore(
            read: {
                CFPreferencesAppSynchronize(domain)
                let value = CFPreferencesCopyAppValue(key, domain)
                // Nunca mexido: não há chave. Outra coisa que não um dicionário: melhor não escrever por cima.
                return value == nil ? [:] : value as? [String: Any]
            },
            write: { all in
                CFPreferencesSetAppValue(key, all as CFDictionary, domain)
                guard CFPreferencesAppSynchronize(domain) else { return false }
                guard real else { return true }
                // Faz o macOS reler sem precisar sair da sessão.
                let apply = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
                guard FileManager.default.isExecutableFile(atPath: apply.path) else { return true }
                let p = Process()
                p.executableURL = apply
                p.arguments = ["-u"]
                if (try? p.run()) != nil { p.waitUntilExit() }
                return true
            })
    }
}
