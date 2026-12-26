import AppKit

/// O que entra na Bandeja por fora do arrasto: menu Serviços e app Atalhos. Portado do Ledge.
@MainActor
enum TrayIntake {
    /// Arquivos, um link ou um texto de uma área de transferência. `false` quando não há o que guardar (o que é
    /// marcado como oculto, como senhas, fica de fora).
    @discardableResult
    static func add(from pasteboard: NSPasteboard, to store: TrayStore? = nil,
                    completion: ((Bool) -> Void)? = nil) -> Bool {
        let tray = store ?? .shared
        guard !ClipPasteboard.isHidden(pasteboard) else { return false }
        let files = TrayDrop.files(on: pasteboard)
        if !files.isEmpty {
            tray.add(files, stack: files.count > 1) { completion?($0 > 0) }
            return true
        }
        // Um link sozinho vem como endereço; texto com um endereço no meio continua sendo texto.
        let string = pasteboard.string(forType: .string) ?? (NSURL(from: pasteboard) as URL?)?.absoluteString
        guard let string, accepts(string) else { return false }
        Task { @MainActor in
            let done = await add(text: string, to: tray)
            completion?(done)
        }
        return true
    }

    static func accepts(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= ClipPasteboard.maxTextBytes
    }

    /// Texto que é só um endereço da web vira link. A gravação espera a fila de cópias da Bandeja (um vídeo
    /// grande pode estar nela), por isso fora da thread principal.
    @discardableResult
    static func add(text: String, to store: TrayStore? = nil) async -> Bool {
        let tray = store ?? .shared
        guard accepts(text) else { return false }
        let directory = tray.directory
        guard await Task.detached(operation: { TrayDrop.write(text: text, into: directory) }).value != nil else { return false }
        tray.reload()
        return true
    }
}

/// Menu Serviços do macOS (app → Serviços). Os nomes e as mensagens estão em `NSServices` no Info.plist.
final class ServicesProvider: NSObject {
    static let shared = ServicesProvider()

    /// Guarda o texto selecionado no histórico sem passar pela área de transferência.
    @objc func saveToHistory(_ pasteboard: NSPasteboard, userData: String?,
                             error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        MainActor.assumeIsolated {
            guard !ClipPasteboard.isHidden(pasteboard), let text = pasteboard.string(forType: .string),
                  ClipboardHistory.shared.addText(text) != nil else {
                error.pointee = (ClipboardHistory.shared.enabled ? String(localized: "There’s no text to save.")
                                 : String(localized: "The Beiral clipboard history is off.")) as NSString
                return
            }
        }
    }

    @objc func addToTray(_ pasteboard: NSPasteboard, userData: String?,
                         error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        MainActor.assumeIsolated {
            guard AppModule.tray.isOn() else {
                error.pointee = String(localized: "The Beiral Shelf is off.") as NSString
                return
            }
            let shown: (Bool) -> Void = { if $0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) } }
            if !TrayIntake.add(from: pasteboard, completion: shown) {
                error.pointee = String(localized: "There’s nothing to keep in the Shelf.") as NSString
            }
        }
    }
}
