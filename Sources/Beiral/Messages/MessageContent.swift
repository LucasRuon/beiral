import Foundation
import UniformTypeIdentifiers

/// Arquivo que veio junto de uma mensagem.
struct MessageAttachment: Identifiable, Equatable {
    enum Kind: Equatable {
        case image, video, audio, pdf, file

        var label: String {
            switch self {
            case .image: String(localized: "Photo")
            case .video: String(localized: "Video")
            case .audio: String(localized: "Audio")
            case .pdf, .file: String(localized: "Attachment")
            }
        }
        var symbol: String {
            switch self {
            case .image: "photo"
            case .video: "video"
            case .audio: "waveform"
            case .pdf: "doc.richtext"
            case .file: "doc"
            }
        }
    }

    let id: Int64
    /// `nil` quando o caminho gravado no banco está vazio ou aponta para fora da pasta do Mensagens.
    let url: URL?
    let name: String
    let kind: Kind

    static func kind(mime: String, uti: String, name: String) -> Kind {
        let type = UTType(uti).flatMap { $0.isDeclared ? $0 : nil }
            ?? UTType(mimeType: mime) ?? UTType(filenameExtension: (name as NSString).pathExtension)
        // Nota de voz em AMR: nem todo sistema declara o tipo como áudio.
        if mime.hasPrefix("audio/") || uti == "org.3gpp.adaptive-multi-rate-audio" { return .audio }
        guard let type else { return .file }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .pdf) { return .pdf }
        return .file
    }

    /// Caminho no disco, só dentro da pasta do banco: o que vem de `attachment.filename` começa em
    /// "~/Library/Messages/" (ou é absoluto). `base` é a pasta do `chat.db`, que nos testes é outra.
    static func resolve(_ filename: String, base: URL) -> URL? {
        guard !filename.isEmpty else { return nil }
        let prefix = "~/Library/Messages/"
        let path = filename.hasPrefix(prefix) ? base.path + "/" + filename.dropFirst(prefix.count)
            : (filename as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: path).standardizedFileURL
        return url.path.hasPrefix(base.standardizedFileURL.path + "/") ? url : nil
    }
}

/// Reações (tapbacks) juntas por emoji.
struct Reaction: Equatable, Identifiable {
    let emoji: String
    var count: Int
    var mine: Bool
    var id: String { emoji }
}

/// Uma linha de reação do banco: quem, em qual mensagem, pondo (2000…) ou tirando (3000…).
struct ReactionEvent {
    let target: String
    let type: Int
    let emoji: String?
    /// Vazio = eu.
    let sender: String

    static func symbol(type: Int, emoji: String?) -> String? {
        switch type % 1000 {
        case 0: "❤️"
        case 1: "👍"
        case 2: "👎"
        case 3: "😂"
        case 4: "‼️"
        case 5: "❓"
        case 6: emoji?.isEmpty == false ? emoji : nil
        default: nil          // figurinha colada como reação: não há o que desenhar
        }
    }

    /// `associated_message_guid` vem como "p:0/GUID" (parte 0 da mensagem) ou "bp:GUID".
    static func target(from raw: String) -> String {
        if let slash = raw.lastIndex(of: "/") { return String(raw[raw.index(after: slash)...]) }
        if let colon = raw.lastIndex(of: ":") { return String(raw[raw.index(after: colon)...]) }
        return raw
    }

    /// Estado final por mensagem: cada pessoa tem uma reação, a mais recente; tirar só vale para a que está posta.
    /// `events` em ordem cronológica.
    static func summarize(_ events: [ReactionEvent]) -> [String: [Reaction]] {
        var current: [String: [(sender: String, type: Int, emoji: String)]] = [:]
        for e in events {
            var list = current[e.target] ?? []
            if e.type >= 3000 {
                list.removeAll { $0.sender == e.sender && $0.type % 1000 == e.type % 1000 }
            } else if let symbol = symbol(type: e.type, emoji: e.emoji) {
                list.removeAll { $0.sender == e.sender }
                list.append((e.sender, e.type, symbol))
            }
            current[e.target] = list
        }
        return current.compactMapValues { list in
            guard !list.isEmpty else { return nil }
            var out: [Reaction] = []
            for item in list {
                if let i = out.firstIndex(where: { $0.emoji == item.emoji }) {
                    out[i].count += 1; out[i].mine = out[i].mine || item.sender.isEmpty
                } else {
                    out.append(Reaction(emoji: item.emoji, count: 1, mine: item.sender.isEmpty))
                }
            }
            return out
        }
    }
}

/// Trecho da mensagem que foi respondida em linha.
struct ReplyQuote: Equatable {
    let text: String
    let fromMe: Bool
    let sender: String?
}
