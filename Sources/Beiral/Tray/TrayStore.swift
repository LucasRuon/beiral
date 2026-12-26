import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Os arquivos guardados no Tray. Cada arquivo é copiado para a pasta de apoio do app,
/// então o original nunca é movido nem apagado.
@MainActor
final class TrayStore: ObservableObject {
    static let shared = TrayStore()

    struct Item: Identifiable, Equatable {
        let url: URL
        var id: String { url.path }
        var name: String { url.lastPathComponent }
        var type: UTType? { UTType(filenameExtension: url.pathExtension) }
    }

    /// Um quadro do Tray: um arquivo ou uma pilha deles.
    struct Entry: Identifiable, Equatable {
        let items: [Item]
        let pinned: Bool
        var id: String { items[0].id }
        var isStack: Bool { items.count > 1 }
    }

    /// O que saiu por último, para "Restaurar": onde está na Lixeira e o que era no índice.
    private struct Removed {
        let batch: [(name: String, trashed: URL)]
        let index: TrayIndex
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var canRestore = false
    private var index = TrayIndex()
    private var lastRemoved: Removed? { didSet { canRestore = lastRemoved != nil } }
    /// Um arrasto que saiu daqui: soltá-lo de volta não pode criar cópias.
    static var isDraggingOut = false
    /// Seleção para as ações em lote (AirDrop, Converter). Vazia = todos.
    @Published var selection: Set<String> = []

    nonisolated static let supportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("Beiral/Tray", isDirectory: true)
        // Como nos widgets: com BEIRAL_DEBUG=1, `BEIRAL_DATA_DIR` troca a pasta para testar sem tocar na real.
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let p = env["BEIRAL_DATA_DIR"] { dir = URL(fileURLWithPath: p, isDirectory: true).appendingPathComponent("Tray", isDirectory: true) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    let directory: URL
    private let trash: (URL) -> URL?
    private var indexFile: URL { directory.appendingPathComponent(".tray.json") }

    init(directory: URL = TrayStore.supportDirectory, trash: @escaping (URL) -> URL? = TrayStore.moveToTrash) {
        self.directory = directory
        self.trash = trash
        index = (try? JSONDecoder().decode(TrayIndex.self, from: Data(contentsOf: indexFile))) ?? TrayIndex()
        // Promessas que não terminaram (o app fechou no meio) vão para a Lixeira, não somem.
        let staging = directory.appendingPathComponent(FilePromises.staging, isDirectory: true)
        if FileManager.default.fileExists(atPath: staging.path) { _ = trash(staging) }
        // Cópia interrompida (saída no meio): o original continua onde está. Apagada, e não na Lixeira, onde
        // ficaria escondida ocupando espaço.
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.copying, isDirectory: true))
        reload()
    }

    nonisolated static func moveToTrash(_ url: URL) -> URL? {
        var result: NSURL?
        do { try FileManager.default.trashItem(at: url, resultingItemURL: &result) }
        catch {
            NSLog("Beiral Tray: não consegui mover para a Lixeira: \(error.localizedDescription)")
            return nil
        }
        return result as URL?
    }

    func reload() {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey]
        let listing = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                    options: [.skipsHiddenFiles])
        items = Self.newestFirst(listing ?? []).map(Item.init)
        // Sem a listagem não dá para saber o que sumiu: o índice fica como está.
        if listing != nil {
            var pruned = index
            pruned.prune(keeping: Set(items.map(\.name)))
            if pruned != index { index = pruned; save() }
        }
        refreshEntries()
        selection = selection.filter { id in items.contains { $0.id == id } }
    }

    private func refreshEntries() {
        let byName = Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        entries = index.groups(items.map(\.name)).map { group in
            Entry(items: group.compactMap { byName[$0] }, pinned: group.contains(where: index.pinned.contains))
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(index) else { return }
        do { try data.write(to: indexFile, options: .atomic) }
        catch { NSLog("Beiral Tray: não consegui gravar o índice: \(error.localizedDescription)") }
    }

    /// Muda fixados ou pilhas e grava.
    private func edit(_ change: (inout TrayIndex) -> Void) {
        change(&index)
        save()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { refreshEntries() }
    }

    func togglePin(_ entry: Entry) {
        let names = entry.items.map(\.name)
        edit { if entry.pinned { $0.pinned.subtract(names) } else { $0.pinned.formUnion(names) } }
    }

    func split(_ entry: Entry) {
        edit { $0.unstack(Set(entry.items.map(\.name))) }
    }

    /// Empilha os selecionados, na ordem em que aparecem.
    func stackSelection() {
        let names = items.filter { selection.contains($0.id) }.map(\.name)
        edit { $0.stack(names) }
    }

    func stack(_ urls: [URL]) {
        let names = urls.map(\.lastPathComponent)
        edit { $0.stack(names) }
        reload()
    }

    /// Do último guardado para o primeiro. A data de criação vem do original (a cópia a preserva): só serve de reserva.
    nonisolated static func newestFirst(_ urls: [URL]) -> [URL] {
        func added(_ u: URL) -> Date {
            let v = try? u.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
            return v?.addedToDirectoryDate ?? v?.creationDate ?? .distantPast
        }
        return urls.map { ($0, added($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Copia sem deixar arquivo pela metade no Tray. Só chamar dentro de `copyQueue`.
    @discardableResult
    nonisolated static func copy(_ src: URL, to dst: URL) -> Bool {
        do { try FileManager.default.copyItem(at: src, to: dst); return true }
        catch {
            // Disco cheio no meio da cópia: apaga o resto. Se o erro é o nome já ocupado (uma conversão gravou
            // ali agora), o arquivo não é desta cópia e fica.
            if (error as? CocoaError)?.code != .fileWriteFileExists { try? FileManager.default.removeItem(at: dst) }
            NSLog("Beiral Tray: não consegui copiar \(src.path): \(error.localizedDescription)")
            return false
        }
    }

    nonisolated static let copying = ".copying"

    /// Copia numa pasta escondida e só no fim põe na Bandeja: sair no meio não deixa um arquivo cortado com cara
    /// de inteiro. Só chamar dentro de `copyQueue`.
    nonisolated static func copyWhole(_ src: URL, into directory: URL) -> URL? {
        let fm = FileManager.default
        let staging = directory.appendingPathComponent(copying, isDirectory: true)
        let work = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            try? fm.removeItem(at: work)
            if (try? fm.contentsOfDirectory(atPath: staging.path))?.isEmpty == true { try? fm.removeItem(at: staging) }
        }
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        let partial = work.appendingPathComponent(src.lastPathComponent)
        guard copy(src, to: partial) else { return nil }
        let dst = freeURL(for: src.lastPathComponent, in: directory)
        do { try fm.moveItem(at: partial, to: dst) } catch {
            NSLog("Beiral Tray: não consegui guardar \(src.path): \(error.localizedDescription)")
            return nil
        }
        return dst
    }

    /// Cópias numa fila serial de fundo: copiar um vídeo de vários GB não pode congelar o app nem o notch.
    nonisolated static let copyQueue = DispatchQueue(label: "beiral.tray.copy", qos: .userInitiated)

    /// Grava um arquivo novo com um nome livre em `directory`; `nil` se não deu.
    nonisolated static func place(_ name: String, in directory: URL, _ write: (URL) -> Bool) -> URL? {
        copyQueue.sync {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let dst = freeURL(for: name, in: directory)
            return write(dst) ? dst : nil
        }
    }

    /// Nome livre na pasta ("foto.png" → "foto 2.png"). Só chamar dentro de `copyQueue` ou numa pasta só sua.
    nonisolated static func freeURL(for name: String, in directory: URL) -> URL {
        var url = directory.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// Copia arquivos (ou pastas) para o Tray em segundo plano e recarrega a lista no fim. Com `stack`, os
    /// que entraram agora formam uma pilha.
    func add(_ urls: [URL], stack: Bool = false, completion: ((Int) -> Void)? = nil) {
        let directory = self.directory
        Self.copyQueue.async {
            var copied = 0
            var new: [URL] = []
            for original in urls {
                // Um atalho do Finder guarda o original, não o atalho.
                let src = Self.resolvingAlias(original)
                // Já está no Tray: conta como guardado.
                if src.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL { copied += 1; continue }
                let access = src.startAccessingSecurityScopedResource()
                defer { if access { src.stopAccessingSecurityScopedResource() } }
                if let dst = Self.copyWhole(src, into: directory) { copied += 1; new.append(dst) }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    if stack { self.stack(new) }
                    self.reload()
                }
                completion?(copied)
            } }
        }
    }

    nonisolated static func resolvingAlias(_ url: URL) -> URL {
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true,
              let target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]),
              FileManager.default.fileExists(atPath: target.path) else { return url }
        return target
    }

    /// Recebe o que foi solto: arquivos, arquivos prometidos (miniatura de captura de tela), links e textos.
    func add(providers: [NSItemProvider]) {
        guard !Self.isDraggingOut else { return }
        if Preferences.hapticOnOpen { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        // Vários arquivos soltos juntos viram uma pilha.
        let files = TrayDrop.files(on: NSPasteboard(name: .drag))
        if files.count > 1 { return add(files, stack: true) }
        TrayDrop.receive(providers, into: directory, promised: { [weak self] in self?.stack($0) }) { [weak self] url, made in
            guard let self else { return }
            if made {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { self.reload() }
                VideoDownloader.shared.offer(droppedLink: url)
            } else { self.add([url]) }
        }
    }

    /// Uma foto ou digitalização do iPhone ou iPad.
    /// Devolve logo `true` quando há o que guardar; a gravação segue fora da thread principal.
    func importCaptured(from pasteboard: NSPasteboard) -> Bool {
        guard let captured = TrayDrop.captured(on: pasteboard) else { return false }
        let directory = self.directory
        Task {
            if await Task.detached(operation: { TrayDrop.write(captured: captured, into: directory) }).value == nil {
                CaptureNotice.error("Não consegui guardar o que veio do iPhone.")
            }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { reload() }
            NotchManager.current?.endTyping()
        }
        return true
    }

    /// Item sendo renomeado na prateleira e o aviso quando o nome não serve.
    @Published var renaming: String?
    @Published private(set) var renameError: String?

    func startRenaming(_ item: Item) {
        renameError = nil
        renaming = item.id
    }

    func rename(_ item: Item, to name: String) {
        guard renaming == item.id else { return }
        do {
            let url = try Archive.rename(item.url, to: name)
            index.rename(item.name, to: url.lastPathComponent)
            save()
            if selection.remove(item.id) != nil { selection.insert(url.path) }
            renaming = nil
            renameError = nil
            reload()
        } catch {
            renameError = error.localizedDescription
        }
    }

    func cancelRenaming() {
        renaming = nil
        renameError = nil
    }

    func remove(_ item: Item) { remove([item]) }

    /// Tira tudo o que não está fixado.
    func clear() { remove(entries.filter { !$0.pinned }.flatMap(\.items)) }

    /// Manda para a Lixeira e guarda o caminho de volta.
    func remove(_ gone: [Item]) {
        let before = index
        let batch = gone.compactMap { item in trash(item.url).map { (name: item.name, trashed: $0) } }
        // Recarrega mesmo sem nada removido: o arquivo pode já ter sumido por fora.
        if !batch.isEmpty { lastRemoved = Removed(batch: batch, index: before) }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { reload() }
    }

    /// Traz de volta o que saiu por último, com fixados e pilhas. O que já saiu da Lixeira fica para trás.
    func restoreLastRemoved() {
        guard let removed = lastRemoved else { return }
        lastRemoved = nil
        var renamed: [String: String] = [:]
        // Do mais velho para o mais novo: quem volta por último aparece primeiro, como antes.
        for (name, trashed) in removed.batch.reversed() {
            // Sem a fila de cópias: esperar um vídeo grande dela travaria o app. `moveItem` não sobrescreve.
            let dst = Self.freeURL(for: name, in: directory)
            if (try? FileManager.default.moveItem(at: trashed, to: dst)) != nil { renamed[name] = dst.lastPathComponent }
        }
        for name in renamed.keys where removed.index.pinned.contains(name) { index.pinned.insert(renamed[name]!) }
        for stack in removed.index.stacks where stack.contains(where: { renamed[$0] != nil }) {
            // Quem continuou no Tray volta a se juntar com quem voltou.
            let present = Set(items.map(\.name))
            index.stack(stack.compactMap { renamed[$0] ?? (present.contains($0) ? $0 : nil) })
        }
        save()
        selection = []
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { reload() }
    }

    /// O que um arrasto leva: o quadro puxado ou, se ele está selecionado, tudo o que está selecionado.
    func dragItems(for entry: Entry) -> [Item] {
        entry.items.allSatisfy { selection.contains($0.id) } ? items.filter { selection.contains($0.id) } : entry.items
    }

    /// Alvo das ações em lote: os selecionados ou, sem seleção, todos.
    var targets: [Item] {
        selection.isEmpty ? items : items.filter { selection.contains($0.id) }
    }

    func toggle(_ item: Item) {
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
    }
}
