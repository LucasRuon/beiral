import Foundation

/// Como a mensagem nova aparece no notch fechado.
enum MessageStyle: String, CaseIterable, Identifiable {
    case card, compact
    var id: String { rawValue }
    var title: String { self == .card ? String(localized: "Card") : String(localized: "Compact") }

    static let durations = [5, 10, 15]

    /// Segundos no notch: só os três valores dos Ajustes.
    static func duration(_ stored: Int) -> TimeInterval { TimeInterval(durations.contains(stored) ? stored : 10) }
}

/// O que o aviso de mensagem precisa além do título e do texto.
struct MessageNotice: Equatable {
    let chat: Int64
    /// Quem enviou (telefone ou e-mail), para a foto dos Contatos.
    let handle: String
    var group = false
    var date = Date()
    /// Outras mensagens que chegaram junto.
    var more = 0
}

/// "Ocultar Alertas" do app Mensagens: a conversa silenciada lá não avisa aqui.
enum MutedChats {
    static let domain = "com.apple.MobileSMS.CKDNDList"
    static let key = "CKDNDListKey"

    struct Info: Equatable {
        var identifier = ""
        var guid = ""
        var groupID = ""
        /// `ignoreAlertsFlag` nas propriedades da conversa (versões antigas do macOS gravam ali).
        var flag = false
    }

    /// A lista guarda o identificador (ou o id do grupo) e até quando vale o silêncio.
    static func isMuted(_ chat: Info, list: [String: Any], now: Date = Date()) -> Bool {
        if chat.flag { return true }
        let wanted = Set([chat.identifier, chat.guid, chat.groupID].filter { !$0.isEmpty }.map { $0.lowercased() })
        return list.contains { name, value in
            guard wanted.contains(name.lowercased()) else { return false }
            if let until = value as? Date { return until > now }
            return true
        }
    }

    static func flag(properties: Data?) -> Bool {
        guard let properties,
              let plist = try? PropertyListSerialization.propertyList(from: properties, format: nil) as? [String: Any] else { return false }
        return (plist["ignoreAlertsFlag"] as? Bool) ?? false
    }

    /// Relê a cada chamada (o app Mensagens grava quando você liga ou desliga). Com banco de teste,
    /// o arquivo é `silenciadas.plist` ao lado dele.
    static func current() -> [String: Any] {
        if MessagesDB.isTestDatabase {
            let file = URL(fileURLWithPath: MessagesDB.defaultPath).deletingLastPathComponent().appendingPathComponent("silenciadas.plist")
            return (NSDictionary(contentsOf: file) as? [String: Any]) ?? [:]
        }
        CFPreferencesAppSynchronize(domain as CFString)
        return (CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? [String: Any]) ?? [:]
    }
}

/// Anexo escolhido por você. O app Mensagens só lê de poucas pastas (um arquivo de Downloads falharia calado):
/// o envio sai de uma cópia em Imagens/Beiral, apagada depois de um dia como as notas de voz.
enum AttachmentStaging {
    static var folder: URL { VoiceRecorder.folder.appendingPathComponent("Anexos", isDirectory: true) }

    /// Um arquivo que existe e dá para mandar (pasta e pacote não).
    static func isSendable(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && !dir.boolValue
    }

    static func stage(_ url: URL, into folder: URL = folder) throws -> URL {
        // Uma pasta por envio: o nome do arquivo chega inteiro a quem recebe.
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: copy)
        return copy
    }

    static func sweep(_ folder: URL = folder, olderThan age: TimeInterval = 86400) {
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            guard UUID(uuidString: dir.lastPathComponent) != nil,
                  let date = (try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                  Date().timeIntervalSince(date) > age else { continue }
            try? fm.removeItem(at: dir)
        }
        if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
    }
}
