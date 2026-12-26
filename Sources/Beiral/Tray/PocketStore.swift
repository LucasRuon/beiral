import AppKit
import SwiftUI

/// Os Pockets: prateleiras flutuantes com arquivos à mão. Um arquivo que já existe fica onde está (o Pocket só
/// guarda o caminho); o que nasce no arrasto (link, texto, captura de tela) ganha uma pasta do próprio Pocket.
@MainActor
final class PocketStore: ObservableObject {
    static let shared = PocketStore(directory: TrayStore.supportDirectory.deletingLastPathComponent()
        .appendingPathComponent("Pockets", isDirectory: true))

    struct Pocket: Codable, Identifiable, Equatable {
        var id = UUID()
        var paths: [String] = []
        var minimized = false
        /// Canto superior esquerdo da janela, em coordenadas de tela.
        var x: Double = 0
        var y: Double = 0
        var urls: [URL] { paths.map { URL(fileURLWithPath: $0) } }
    }

    static let limit = 6

    @Published private(set) var pockets: [Pocket] = []
    let directory: URL
    private var index: URL { directory.appendingPathComponent("pockets.json") }

    init(directory: URL) {
        self.directory = directory
        pockets = (try? JSONDecoder().decode([Pocket].self, from: Data(contentsOf: index))) ?? []
    }

    var minimized: [Pocket] { pockets.filter { $0.minimized && !$0.paths.isEmpty } }
    var filled: [Pocket] { pockets.filter { !$0.paths.isEmpty } }
    subscript(id: UUID) -> Pocket? { pockets.first { $0.id == id } }
    func folder(of id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// Um Pocket vazio; só passa a existir no disco quando recebe algo.
    func create(at corner: CGPoint) -> UUID {
        let p = Pocket(x: corner.x, y: corner.y)
        pockets.append(p)
        return p.id
    }

    /// Arquivo num lugar temporário do sistema (miniatura de captura de tela, anexo de outro app): ele some
    /// sozinho, então o Pocket precisa de uma cópia.
    nonisolated static func isTemporary(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/TemporaryItems/") || path.hasPrefix("/private/var/folders/") && path.contains("/T/")
            || path.hasPrefix("/var/folders/") && path.contains("/T/")
    }

    func add(_ urls: [URL], to id: UUID, isTemporary: (URL) -> Bool = PocketStore.isTemporary) {
        guard let i = pockets.firstIndex(where: { $0.id == id }) else { return }
        for url in urls {
            guard let file = keep(url, in: id, isTemporary: isTemporary) else { continue }
            if !pockets[i].paths.contains(file.path) { pockets[i].paths.append(file.path) }
        }
        save()
    }

    /// O arquivo de onde o Pocket pode usá-lo: onde está, ou copiado para a pasta dele quando é temporário
    /// ou pertence a outro Pocket (fechar o outro levaria o arquivo junto).
    func keep(_ url: URL, in id: UUID, isTemporary: (URL) -> Bool = PocketStore.isTemporary) -> URL? {
        let own = folder(of: id).standardizedFileURL.path + "/"
        let elsewhere = directory.standardizedFileURL.path + "/"
        let file = url.standardizedFileURL
        guard !file.path.hasPrefix(own), file.path.hasPrefix(elsewhere) || isTemporary(file) else { return file }
        // Sem a fila de cópias do Tray: esperar um vídeo grande dela travaria o app. No mesmo disco a
        // cópia é um clone do APFS, imediata.
        try? FileManager.default.createDirectory(at: folder(of: id), withIntermediateDirectories: true)
        let copy = TrayStore.freeURL(for: file.lastPathComponent, in: folder(of: id))
        return TrayStore.copy(file, to: copy) ? copy : nil
    }

    /// Cópias feitas só para converter (na pasta do Pocket, fora da lista) vão para a Lixeira: uma captura de
    /// tela arrastada pode não existir em mais lugar nenhum.
    func discard(_ paths: [String], in id: UUID) {
        let own = folder(of: id).standardizedFileURL.path + "/"
        let listed = Set((self[id]?.urls ?? []).map(\.standardizedFileURL.path))
        for path in paths {
            let file = URL(fileURLWithPath: path).standardizedFileURL
            if file.path.hasPrefix(own), !listed.contains(file.path) {
                try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
            }
        }
    }

    /// Pastas de Pockets que nunca chegaram a ser salvos (o app fechou com o cartão de conversão aberto).
    func sweep() {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in folders {
            guard let id = UUID(uuidString: name), self[id] == nil else { continue }
            try? FileManager.default.trashItem(at: folder(of: id), resultingItemURL: nil)
        }
    }

    /// Tira itens do Pocket. Os arquivos de fora ficam intactos; os criados por ele vão para a Lixeira.
    func remove(_ paths: [String], from id: UUID) {
        guard let i = pockets.firstIndex(where: { $0.id == id }) else { return }
        let own = folder(of: id).standardizedFileURL.path + "/"
        for path in paths where path.hasPrefix(own) {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        }
        pockets[i].paths.removeAll { paths.contains($0) }
        if pockets[i].paths.isEmpty { close(id) } else { save() }
    }

    func close(_ id: UUID) {
        let folder = folder(of: id)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if left.isEmpty { try? FileManager.default.removeItem(at: folder) }
        else { try? FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
        pockets.removeAll { $0.id == id }
        save()
    }

    func closeAll() { for p in pockets { close(p.id) } }

    func setMinimized(_ on: Bool, _ id: UUID) {
        guard let i = pockets.firstIndex(where: { $0.id == id }), pockets[i].minimized != on else { return }
        pockets[i].minimized = on
        save()
    }

    func move(_ id: UUID, to corner: CGPoint) {
        guard let i = pockets.firstIndex(where: { $0.id == id }) else { return }
        pockets[i].x = corner.x
        pockets[i].y = corner.y
        save()
    }

    /// Arquivos movidos ou apagados saem da lista. Se a pasta deles também não existe (disco desconectado),
    /// ficam: voltam quando o disco voltar.
    func prune() {
        for p in pockets {
            let gone = p.paths.filter {
                !FileManager.default.fileExists(atPath: $0)
                    && FileManager.default.fileExists(atPath: ($0 as NSString).deletingLastPathComponent)
            }
            if !gone.isEmpty { remove(gone, from: p.id) }
        }
    }

    private func save() {
        let filled = self.filled
        if filled.isEmpty {
            try? FileManager.default.removeItem(at: index)
        } else if let data = try? JSONEncoder().encode(filled) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: index, options: .atomic)
        }
    }
}
