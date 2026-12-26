import AppKit
import UniformTypeIdentifiers

/// Arquivos prometidos (Fotos, anexos do Mail, alguns navegadores): só passam a existir depois de pedidos à
/// origem. Portado do Ledge. Nada aqui espera na thread principal.
enum FilePromises {
    /// Tipos que um destino do SwiftUI precisa aceitar para um arrasto só de promessas não ser recusado.
    /// Os dois últimos são das promessas antigas, que o `readableDraggedTypes` não lista.
    nonisolated static let dropTypes: [UTType] = (NSFilePromiseReceiver.readableDraggedTypes
        + ["com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-name"])
        .map { UTType($0) ?? UTType(importedAs: $0) }

    /// Onde as promessas são escritas antes de entrar na lista: oculta, para um arquivo pela metade não aparecer.
    nonisolated static let staging = ".promised"

    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Pede os arquivos e os move para `directory`. `each` roda para cada arquivo que chega; `all`, uma vez,
    /// quando todas as promessas responderam (com erro ou não).
    @MainActor
    static func receive(_ promises: [NSFilePromiseReceiver], into directory: URL,
                        each: @escaping @MainActor @Sendable (URL) -> Void, all: (@MainActor @Sendable ([URL]) -> Void)? = nil) {
        let folder = directory.appendingPathComponent(staging, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let batch = PromiseBatch(count: promises.count) { urls in
            all?(urls)
            // Só some se ficou vazia: um arquivo que não deu para mover continua lá.
            rmdir(folder.path)
            rmdir(folder.deletingLastPathComponent().path)
        }
        for (index, promise) in promises.enumerated() {
            defer { batch.expect(promise.fileNames.count, from: index) }   // só conhecido depois do pedido
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                if let error { NSLog("Beiral Tray: promessa de arquivo falhou: \(error.localizedDescription)") }
                let file = error == nil ? take(url, into: directory) : nil
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if let file { each(file) }
                    batch.received(file, from: index)
                } }
            }
        }
    }

    /// Move o arquivo recebido para a pasta, com um nome livre. Um atalho da web continua sendo um link.
    nonisolated static func take(_ url: URL, into directory: URL) -> URL? {
        if ["webloc", "inetloc"].contains(url.pathExtension.lowercased()) { TrayOrigin.link.mark(url) }
        return TrayStore.place(url.lastPathComponent, in: directory) {
            (try? FileManager.default.moveItem(at: url, to: $0)) != nil
        }
    }
}

/// Junta os arquivos de várias promessas num aviso só. Uma promessa moderna entrega um arquivo; uma antiga
/// pode entregar vários, contados em `expect`. O lote fecha quando todas entregaram o que anunciaram; se o
/// anúncio passar do que chega, só o empilhamento se perde (cada arquivo já entrou no Tray ao chegar).
@MainActor
final class PromiseBatch {
    private var waiting: [Int: Int]
    private var files: [URL] = []
    private let done: ([URL]) -> Void

    init(count: Int, done: @escaping ([URL]) -> Void) {
        waiting = Dictionary(uniqueKeysWithValues: (0..<count).map { ($0, 1) })
        self.done = done
    }

    /// Chamar antes da primeira resposta.
    func expect(_ files: Int, from index: Int) {
        if waiting[index] != nil { waiting[index] = max(1, files) }
    }

    func received(_ file: URL?, from index: Int) {
        guard !waiting.isEmpty else { return }
        if let left = waiting[index] { waiting[index] = left > 1 ? left - 1 : nil }
        if let file { files.append(file) }
        if waiting.isEmpty { done(files.sorted { $0.lastPathComponent < $1.lastPathComponent }) }
    }
}
