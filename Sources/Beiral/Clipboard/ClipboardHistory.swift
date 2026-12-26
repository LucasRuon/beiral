import AppKit
import SwiftUI

/// Vigia a área de transferência e mantém o histórico. De fábrica ele fica só na memória; salvar em disco é uma
/// escolha em Ajustes. Itens marcados como sensíveis e copiados com um app ignorado na frente nunca entram.
@MainActor
final class ClipboardHistory: ObservableObject {
    static let shared = ClipboardHistory(pasteboard: defaultPasteboard, archive: .standard)

    @Published private(set) var library = ClipLibrary()
    @Published private(set) var saveFailed = false
    /// O histórico salvo não abriu: nada em disco é tocado até resolver.
    @Published private(set) var locked: ClipArchive.Problem?
    var entries: [ClipItem] { library.items }

    /// `BEIRAL_PASTEBOARD` (só com BEIRAL_DEBUG=1) troca a área de transferência, para testar sem tocar na real.
    static var defaultPasteboard: NSPasteboard {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let name = env["BEIRAL_PASTEBOARD"] { return NSPasteboard(name: .init(name)) }
        return .general
    }

    private let pasteboard: NSPasteboard
    private let archive: ClipArchive
    private let defaults: UserDefaults
    /// Como o que não abre vai para a Lixeira (os testes trocam).
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    private var lastChange: Int
    private var timer: Timer?
    /// Faz o prazo valer também com a captura pausada.
    private var expiry: Timer?
    /// Retoma a captura no fim da pausa.
    private var resume: Timer?
    /// Cada cópia nova guardada (a Pilha usa).
    var onCapture: ((ClipItem) -> Void)?
    /// Itens que o teto de quantidade não tira agora (a fila da Pilha).
    var held: () -> Set<UUID> = { [] }
    /// Muda a cada limpeza: uma imagem ainda em conversão não volta depois dela.
    private(set) var generation = 0
    /// Uma importação em andamento: a varredura de anexos espera.
    var importing = false
    private var observers: [NSObjectProtocol] = []
    private var persisting = false
    /// A escolha "salvar em disco" já aplicada.
    private var wantedDisk = false
    /// Para saber a hora em que o histórico foi desligado.
    private var wasEnabled = false
    /// Apaga na hora certa o dado sensível que tem prazo.
    private var sensitiveExpiry: Timer?
    /// Imagens enquanto o histórico é só da memória.
    private var memory: [String: Data] = [:]
    /// Apps que passaram pela frente desde a última olhada: a cópia pode ter sido em qualquer um deles.
    private var recentApps: Set<String> = []
    private var lastPrune = Date.distantPast
    private let thumbnails = NSCache<NSString, NSImage>()
    /// Lê o texto de uma imagem, fora da thread principal (os testes trocam).
    var recognize: @Sendable (Data) -> String? = { ClipOCR.recognize($0) }
    /// Busca título e imagem de um link (os testes trocam: nenhum deles vai à rede).
    var fetchPreview: @MainActor (URL) async -> LinkMetadata.Result = { await LinkMetadata.fetch($0) }
    private var ocrQueue: [UUID] = []
    /// A leitura em andamento.
    private(set) var reading: Task<Void, Never>?
    private var wantedOCR = false
    /// Links sendo buscados.
    private(set) var fetching: [UUID: Task<Void, Never>] = [:]
    /// Na memória cabem poucas imagens (cada uma ficaria inteira nela).
    private static let memoryImages = 8, diskImages = 1000

    init(pasteboard: NSPasteboard, archive: ClipArchive, defaults: UserDefaults = .standard) {
        self.pasteboard = pasteboard
        self.archive = archive
        self.defaults = defaults
        lastChange = pasteboard.changeCount
    }

    var enabled: Bool { defaults.bool(forKey: Pref.clipboardHistory) }
    var recording: Bool { enabled && defaults.bool(forKey: Pref.clipboardCapture) && pausedUntil == nil }
    /// Fim da pausa por tempo (a pausa sem prazo é a captura desligada). Vale depois de reabrir o app.
    var pausedUntil: Date? {
        let end = defaults.double(forKey: Pref.clipboardPausedUntil)
        return end > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: end) : nil
    }

    /// `nil` pausa até você retomar.
    func pause(for duration: TimeInterval?) {
        if let duration {
            defaults.set(Date().timeIntervalSince1970 + duration, forKey: Pref.clipboardPausedUntil)
        } else {
            defaults.removeObject(forKey: Pref.clipboardPausedUntil)
            defaults.set(false, forKey: Pref.clipboardCapture)
        }
        objectWillChange.send()
        sync()
    }

    /// O que foi copiado durante a pausa fica de fora.
    func unpause() {
        defaults.removeObject(forKey: Pref.clipboardPausedUntil)
        defaults.set(true, forKey: Pref.clipboardCapture)
        objectWillChange.send()
        sync()
    }

    private func syncResume() {
        // Desligado não há o que retomar; a pausa gravada vale quando o módulo voltar.
        let end = enabled ? pausedUntil : nil
        guard resume?.fireDate != end || resume?.isValid != true else { return }
        resume?.invalidate()
        resume = nil
        guard let end else { return }
        let t = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.defaults.removeObject(forKey: Pref.clipboardPausedUntil)
                self.objectWillChange.send()
                self.sync()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        resume = t
    }
    private var wantsDisk: Bool { defaults.bool(forKey: Pref.clipboardPersist) }
    private var limit: Int { defaults.integer(forKey: Pref.clipboardLimit) }
    private var retention: ClipRetention { ClipRetention(rawValue: defaults.string(forKey: Pref.clipboardKeep) ?? "") ?? .forever }
    private var cleansLinks: Bool { defaults.bool(forKey: Pref.clipboardCleanLinks) }
    private var sensitiveAction: SensitiveAction {
        SensitiveAction(rawValue: defaults.string(forKey: Pref.clipboardSensitiveAction) ?? "") ?? .expire
    }
    private var sensitiveCategories: SensitiveCategories { .current(defaults) }
    private var sensitiveEnabled: Bool { defaults.object(forKey: Pref.clipboardSensitive) as? Bool ?? true }
    private var ocrEnabled: Bool { defaults.bool(forKey: Pref.clipboardOCR) }
    var linkPreviewsEnabled: Bool { defaults.bool(forKey: Pref.clipboardLinkPreviews) }
    private var imageQuality: ClipImageQuality {
        ClipImageQuality(rawValue: defaults.string(forKey: Pref.clipboardImageQuality) ?? "") ?? .original
    }
    private var imageRetention: ClipImageRetention {
        ClipImageRetention(rawValue: defaults.string(forKey: Pref.clipboardKeepImages) ?? "") ?? .history
    }
    private var maxBytes: Int { defaults.integer(forKey: Pref.clipboardSpaceMB) * 1024 * 1024 }
    /// O que as imagens e anexos guardados ocupam.
    var storedBytes: Int { library.items.reduce(0) { $0 + ($1.bytes ?? 0) } }
    private var ignored: Set<String> { Set(defaults.stringArray(forKey: Pref.clipboardIgnored) ?? []) }

    func start() {
        guard observers.isEmpty else { return }
        ClipShare.purge()
        ClipBackup.purge()
        wantedDisk = wantsDisk
        if wantedDisk { attach() } else { archive.destroy() }
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        })
        sync()
        prune()
    }

    func sync() {
        defer { syncOCR() }
        if wantsDisk != wantedDisk {
            wantedDisk = wantsDisk
            if wantedDisk { attach() } else { detach() }
        }
        // A retenção vale uma última vez, na hora de desligar; depois o salvo fica como está até religar.
        if !enabled { flushExpiring(retaining: wasEnabled) }
        wasEnabled = enabled
        syncExpiry()
        syncResume()
        guard recording else {
            timer?.invalidate(); timer = nil
            unwatchApps()
            // Desligar o histórico apaga o que só estava na memória; o salvo em disco fica até ser limpo.
            if !enabled, !persisting, library != ClipLibrary() { library = ClipLibrary(); memory = [:]; scheduleSensitive() }
            return
        }
        guard timer == nil else { return }
        // O que foi copiado com a captura desligada não entra.
        lastChange = pasteboard.changeCount
        recentApps = []
        watchApps()
        // De volta de um módulo desligado, o que venceu nesse tempo sai e o que ficou por ler é lido.
        prune()
        enqueuePendingOCR()
        let t = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Os apps que passam pela frente só interessam enquanto a captura está ligada.
    private var activation: NSObjectProtocol?
    var watchesApps: Bool { activation != nil }
    /// Há algum relógio vivo (os testes conferem o módulo desligado).
    var hasLiveTimers: Bool { [timer, expiry, resume, sensitiveExpiry].contains { $0?.isValid == true } }

    private func watchApps() {
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { if let id { self?.recentApps.insert(id) } }
        }
    }

    private func unwatchApps() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
    }

    /// Módulo desligado não deixa relógio: o dado sensível com prazo sai agora, sem esperar a hora dele.
    private func flushExpiring(retaining: Bool) {
        if retaining { change(animated: false, retaining: true) { _ in } }
        ocrQueue = []
        for task in fetching.values { task.cancel() }
        fetching = [:]
        guard library.items.contains(where: { $0.expiresAt != nil }) else { return }
        change(animated: false) { $0.items.removeAll { $0.expiresAt != nil } }
    }

    private func syncExpiry() {
        // Desligado, a retenção é aplicada quando o módulo voltar ou o app reabrir.
        guard enabled else { expiry?.invalidate(); expiry = nil; return }
        guard retention.maxAge != nil || imageRetention.maxAge != nil else { expiry?.invalidate(); expiry = nil; return }
        guard expiry == nil else { return }
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
        t.tolerance = 120
        RunLoop.main.add(t, forMode: .common)
        expiry = t
    }

    /// Abre o histórico salvo e junta a ele o que já está na memória.
    private func attach() {
        do {
            var merged = try archive.open()
            // Arquivos copiados das pastas do nome antigo passam a apontar para a cópia nova.
            for i in merged.items.indices { merged.items[i].paths = merged.items[i].paths.map { Rename.relocated($0) } }
            locked = nil
            persisting = true
            for b in library.pinboards where !merged.pinboards.contains(where: { $0.id == b.id }) { merged.pinboards.append(b) }
            for item in library.items.reversed() { merged.unite(item) }
            library = merged
            for (name, data) in memory { archive.saveImage(data, as: name) }
            memory = [:]
            measure()
            prune()
            save()
            enqueuePendingOCR()
        } catch {
            persisting = false
            locked = error
        }
    }

    private func detach() {
        if persisting {
            for name in library.items.flatMap(\.dataFiles) { memory[name] = archive.image(name) }
        }
        persisting = false
        saveFailed = false
        // Trancado, ninguém sabe o que há ali: vai para a Lixeira em vez de ser apagado.
        if locked != nil { saveFailed = !archive.setAside(trash: trash) } else { archive.destroy() }
        locked = nil
        prune()
    }

    /// Outra tentativa, depois de liberar ou restaurar a chave.
    func retryUnlock() {
        guard wantedDisk, !persisting else { return }
        attach()
    }

    /// Desiste do histórico que não abre: ele vai para a Lixeira e começa outro.
    /// Só quando é a chave que não serve: nos outros casos o salvo está bom e basta tentar de novo.
    func startOver() {
        guard wantedDisk, !persisting, locked?.canStartOver == true else { return }
        if archive.discardSealed(trash: trash) { attach() } else { saveFailed = true }
    }

    private func scheduleSensitive() {
        let next = library.items.compactMap(\.expiresAt).min()
        guard sensitiveExpiry?.fireDate != next || sensitiveExpiry?.isValid != true else { return }
        sensitiveExpiry?.invalidate()
        sensitiveExpiry = nil
        guard let next else { return }
        let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
        RunLoop.main.add(t, forMode: .common)
        sensitiveExpiry = t
    }

    func poll(frontmost: (id: String?, name: String?)? = nil) {
        if Date().timeIntervalSince(lastPrune) > 60 { prune() }
        let front = frontmost ?? NSWorkspace.shared.frontmostApplication.map { ($0.bundleIdentifier, $0.localizedName) } ?? (nil, nil)
        defer { recentApps = Set([front.id].compactMap { $0 }) }
        guard pasteboard.changeCount != lastChange else { return }
        lastChange = pasteboard.changeCount
        guard recording else { return }
        let remote = ClipPasteboard.isRemote(pasteboard)
        let declared = ClipPasteboard.declaredSource(pasteboard)
        // O que veio do iPhone não saiu do app que está na frente aqui.
        let involved = remote ? [] : recentApps.union([front.id, declared].compactMap { $0 })
        guard involved.isDisjoint(with: ignored), let content = ClipPasteboard.read(pasteboard) else { return }
        var (app, name) = front
        if remote {
            (app, name) = (ClipPasteboard.remoteSource, "iPhone ou iPad")
        } else if let declared, declared != app {
            app = declared
            name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: declared)?.deletingPathExtension().lastPathComponent
        }
        let quality = imageQuality, copied = Date()
        switch content {
        case .raw: convert(content, quality: quality, app: app, appName: name)
        case .image where quality != .original: convert(content, quality: quality, app: app, appName: name)
        default:
            var kept = content
            var rich: ClipRich?
            if case .text = content { rich = ClipPasteboard.rich(pasteboard) }
            // Link com rastreio: fica o limpo, no histórico e na área de transferência.
            if cleansLinks, case .text(let text) = content, ClipKind.of(text) == .link, let clean = LinkCleaner.clean(text) {
                // A formatação ainda teria o endereço com rastreio.
                (kept, rich) = (.text(clean), nil)
                putText(clean)
            }
            // Com uma imagem ainda em conversão, o que veio depois espera a vez: a ordem é a das cópias.
            if pending > 0 { inOrder { $0.add(kept, rich: rich, app: app, appName: name, date: copied) } }
            else { add(kept, rich: rich, app: app, appName: name, date: copied) }
        }
    }

    private var pending = 0

    /// Depois do que está na fila, e só se o histórico não foi limpo nesse meio-tempo.
    private func inOrder(_ work: @escaping @MainActor (ClipboardHistory) async -> Void) {
        let asked = generation, previous = conversion
        pending += 1
        conversion = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { self.pending -= 1 }
            if self.generation == asked, self.enabled { await work(self) }
        }
    }

    /// A conversão de imagem em andamento.
    private(set) var conversion: Task<Void, Never>?

    /// Converter uma foto grande (ou comprimir uma captura) leva tempo: fora da thread principal, na ordem.
    private func convert(_ content: ClipPasteboard.Content, quality: ClipImageQuality, app: String?, appName: String?) {
        let copied = Date()
        inOrder { history in
            let done = await ClipOCR.offMain { () -> (ClipPasteboard.Content, ClipImage.Stored)? in
                var content = content
                if case .raw(let raw) = content {
                    guard let png = ClipPasteboard.png(fromRaw: raw) else { return nil }
                    content = png
                }
                guard case .image(let png, let w, let h) = content else { return nil }
                return (content, ClipImage.store(png: png, width: w, height: h, quality: quality))
            }
            guard let done, history.enabled else { return }
            history.add(done.0, stored: done.1, app: app, appName: appName, date: copied)
        }
    }

    private func add(_ content: ClipPasteboard.Content, stored: ClipImage.Stored? = nil, rich: ClipRich? = nil,
                     app: String?, appName: String?, date: Date) {
        var item = ClipPasteboard.item(content, app: app, appName: appName, date: date)
        if sensitiveEnabled, item.kind == .text || item.kind == .link,
           let kind = SensitiveDetector.detect(item.text, categories: sensitiveCategories) {
            if sensitiveAction == .skip { return }
            item.sensitive = kind.rawValue
            // Senha é só escondida: o reconhecimento dela pega nomes e caminhos, e apagar perderia o item.
            if sensitiveAction == .expire, kind != .password {
                let chosen = defaults.integer(forKey: Pref.clipboardSensitiveSeconds)
                item.expiresAt = date.addingTimeInterval(TimeInterval(chosen > 0 ? chosen : SensitiveAction.defaultSeconds))
            }
        }
        let known = library.items.contains { $0.digest == item.digest && $0.imageFile != nil }
        if case .image(let png, let w, let h) = content, !known {
            let stored = stored ?? ClipImage.Stored(data: png, heic: false, width: w, height: h)
            let file = "\(item.digest).\(stored.fileExtension)"
            (item.imageFile, item.width, item.height, item.bytes) = (file, stored.width, stored.height, stored.data.count)
            if persisting { if !archive.saveImage(stored.data, as: file) { saveFailed = true; return } }
            else { memory[file] = stored.data }
        }
        // Sem conseguir gravar a formatação, fica o texto.
        if let data = rich?.encoded {
            let file = ClipRich.fileName(data)
            if persisting { if archive.saveImage(data, as: file) { item.richFile = file } else { saveFailed = true } }
            else { memory[file] = data; item.richFile = file }
            if item.richFile != nil { item.bytes = data.count }
        }
        change { $0.insert(item) }
        // A identidade é a do item que ficou (cópia repetida mantém a antiga).
        guard let kept = library.items.first, kept.digest == item.digest else { return }
        onCapture?(kept)
        if defaults.bool(forKey: Pref.clipboardSound) { NSSound(named: "Pop")?.play() }
        enqueueOCR(kept)
        fetchLink(kept)
    }

    /// Itens salvos antes do limite de espaço não têm o tamanho: sai dos arquivos. Se o que já existia passa
    /// do teto, o teto é desligado: atualizar o app não apaga nada.
    private func measure() {
        var legacy = false
        for i in library.items.indices where library.items[i].bytes == nil && !library.items[i].dataFiles.isEmpty {
            library.items[i].bytes = library.items[i].dataFiles.reduce(0) { total, name in
                total + ((persisting ? archive.imageSize(name) : memory[name]?.count) ?? 0)
            }
            legacy = true
        }
        if legacy, maxBytes > 0, storedBytes > maxBytes { defaults.set(0, forKey: Pref.clipboardSpaceMB) }
    }

    private func data(_ name: String) -> Data? { persisting ? archive.image(name) : memory[name] }

    // MARK: - OCR

    private func syncOCR() {
        guard ocrEnabled != wantedOCR else { return }
        wantedOCR = ocrEnabled
        if wantedOCR { return enqueuePendingOCR() }
        // Desligado: nada de texto de imagem fica guardado.
        ocrQueue = []
        change(animated: false) { library in
            for i in library.items.indices { (library.items[i].ocr, library.items[i].ocrDone) = (nil, nil) }
        }
    }

    /// As imagens que ainda não foram lidas, das mais novas para as mais antigas.
    private func enqueuePendingOCR() {
        for item in library.items { enqueueOCR(item) }
    }

    private func enqueueOCR(_ item: ClipItem) {
        // Só imagens: ler um arquivo copiado no Finder pediria acesso à pasta sem você ter pedido.
        guard enabled, ocrEnabled, item.ocrDone != true, item.kind == .image,
              !ocrQueue.contains(item.id) else { return }
        ocrQueue.append(item.id)
        guard reading == nil else { return }
        reading = Task { [weak self] in
            // Uma de cada vez, em prioridade baixa.
            while let self, !self.ocrQueue.isEmpty {
                let id = self.ocrQueue.removeFirst()
                guard let item = self.library.items.first(where: { $0.id == id }), item.ocrDone != true,
                      let source = self.imageData(item) else { continue }
                let recognize = self.recognize
                let text = await ClipOCR.offMain(on: ClipOCR.reading) { recognize(source) }
                guard self.ocrEnabled else { continue }
                let safe = text.flatMap {
                    self.sensitiveEnabled && ClipOCR.containsSensitive($0, categories: self.sensitiveCategories) ? nil : $0
                }
                self.change(animated: false) { $0.edit(id) { ($0.ocr, $0.ocrDone) = (safe, true) } }
            }
            self?.reading = nil
        }
    }

    // MARK: - Prévia de links

    /// Só com a opção ligada: visita a página para pegar título e imagem.
    func fetchLink(_ item: ClipItem) {
        guard enabled, linkPreviewsEnabled, item.linkDone != true, fetching[item.id] == nil, item.expiresAt == nil,
              let url = LinkMetadata.url(for: item) else { return }
        let id = item.id, asked = generation
        fetching[id] = Task { [weak self] in
            let result = await self?.fetchPreview(url)
            // Cancelada porque o item foi editado: o que veio é do endereço antigo.
            guard let self, !Task.isCancelled else { return }
            self.fetching[id] = nil
            // Sem resposta (sem internet, por exemplo), tenta de novo na próxima cópia.
            guard let result, result.title != nil || result.image != nil, self.generation == asked, self.linkPreviewsEnabled,
                  self.library.items.contains(where: { $0.id == id }) else { return }
            var file: String?
            if let image = result.image {
                let name = ClipRich.fileName(image).replacingOccurrences(of: ".formato", with: ".previa")
                if !self.persisting { self.memory[name] = image; file = name }
                else if self.archive.saveImage(image, as: name) { file = name }
            }
            self.change(animated: false) {
                $0.edit(id) {
                    ($0.linkTitle, $0.linkDone) = (result.title, true)
                    if let file { ($0.linkImage, $0.bytes) = (file, ($0.bytes ?? 0) + (result.image?.count ?? 0)) }
                }
            }
        }
    }

    // MARK: - Ações

    /// Volta o item para a área de transferência. `false` quando o arquivo ou a imagem sumiu.
    /// `moveToTop` falso deixa a ordem do histórico como está (a Pilha).
    @discardableResult
    func copy(_ item: ClipItem, plain: Bool = false, moveToTop: Bool = true) -> Bool {
        // "Sempre sem formatação" vale em todos os caminhos: prateleira, notch e Pilha.
        let plain = plain || defaults.bool(forKey: Pref.clipboardPlainText)
        guard ClipPasteboard.write(item, image: pngData(item), rich: plain ? nil : rich(item), to: pasteboard) else { return false }
        wrote()
        if moveToTop { change { $0.touch(item.id) } }
        return true
    }

    /// Vários de uma vez, na ordem dada.
    @discardableResult
    func copy(_ items: [ClipItem]) -> Bool {
        guard items.count != 1 else { return copy(items[0]) }
        guard ClipPasteboard.write(items, image: pngData, to: pasteboard) else { return false }
        wrote()
        return true
    }

    /// Escrita do próprio app: não volta a entrar no histórico nem conta como link recém-copiado.
    private func wrote() {
        lastChange = pasteboard.changeCount
        if pasteboard.name == .general { VideoDownloader.shared.ignoreCurrentPasteboard() }
    }

    /// Muda a cada escrita de qualquer app na área de transferência.
    var boardCount: Int { pasteboard.changeCount }

    /// Põe o link sem rastreio na área de transferência (o item do histórico fica como foi copiado).
    @discardableResult
    func copyCleanLink(_ item: ClipItem) -> Bool {
        guard item.kind == .link, let clean = LinkCleaner.clean(item.text) else { return false }
        putText(clean)
        wrote()
        return true
    }

    /// O texto lido de uma imagem, para a área de transferência.
    func copyText(_ text: String) {
        putText(text)
        wrote()
    }

    private func putText(_ text: String) {
        pasteboard.clearForOwnWrite()
        pasteboard.setString(text, forType: .string)
        lastChange = pasteboard.changeCount
    }

    func remove(_ item: ClipItem) { ClipShare.purge(); change { $0.items.removeAll { $0.id == item.id } } }
    /// Exclusão em lote: favoritos e itens de pinboard ficam. Devolve quantos ficaram.
    @discardableResult
    func removeLoose(_ items: [ClipItem]) -> Int {
        ClipShare.purge()
        let ids = Set(items.filter { !$0.pinned }.map(\.id))
        change { $0.items.removeAll { ids.contains($0.id) } }
        return items.count - ids.count
    }
    func toggleFavorite(_ item: ClipItem) { change { $0.update(item.id) { $0.favorite.toggle() } } }
    func pin(_ items: [ClipItem], to board: UUID, _ on: Bool) {
        change { for item in items { $0.pin(item.id, to: board, on) } }
    }
    func rename(_ item: ClipItem, to name: String) { change { $0.rename(item.id, to: name) } }

    @discardableResult
    func addPinboard(_ name: String) -> ClipPinboard? {
        var made: ClipPinboard?
        change { made = $0.addPinboard(name) }
        return made
    }
    func renamePinboard(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        change { if let i = $0.pinboards.firstIndex(where: { $0.id == id }) { $0.pinboards[i].name = name } }
    }
    func colorPinboard(_ id: UUID, _ color: String) {
        change { if let i = $0.pinboards.firstIndex(where: { $0.id == id }) { $0.pinboards[i].color = color } }
    }
    func removePinboard(_ id: UUID) { change { $0.removePinboard(id) } }

    // MARK: - Criar e editar

    /// O que é dado sensível num texto, para o que entra sem passar pela área de transferência.
    private func sensitiveKind(of text: String) -> SensitiveKind? {
        let kind = ClipKind.of(text)
        guard sensitiveEnabled, kind == .text || kind == .link else { return nil }
        return SensitiveDetector.detect(text, categories: sensitiveCategories)
    }

    /// Item novo escrito por você (prateleira, Atalhos ou menu Serviços): não mexe na área de transferência.
    /// Dado sensível fica escondido e sem prazo (foi pedido). `nil` com o histórico desligado ou texto vazio.
    @discardableResult
    func addText(_ text: String) -> ClipItem? {
        guard enabled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= ClipPasteboard.maxTextBytes else { return nil }
        var item = ClipPasteboard.item(.text(text), app: Bundle.main.bundleIdentifier, appName: "Beiral")
        item.sensitive = sensitiveKind(of: text)?.rawValue
        change { $0.insert(item) }
        guard let kept = library.items.first, kept.digest == item.digest else { return nil }
        fetchLink(kept)
        return kept
    }

    /// `false` quando o texto não serve ou o item saiu do histórico.
    @discardableResult
    func edit(_ id: UUID, text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= ClipPasteboard.maxTextBytes,
              let old = library.items.first(where: { $0.id == id }), old.isEditable else { return false }
        guard old.text != text else { return true }
        let kind = sensitiveKind(of: text)
        fetching.removeValue(forKey: id)?.cancel()
        change { library in
            library.setText(id, text)
            library.edit(id) { $0.sensitive = kind?.rawValue }
        }
        if let item = library.items.first(where: { $0.id == id }) { fetchLink(item) }
        return true
    }

    /// Mantém favoritos e itens com categoria.
    func clearHistory() { ClipShare.purge(); generation += 1; archive.removeBackups(); change { $0.clearHistory() } }
    func clearAll() { ClipShare.purge(); generation += 1; archive.removeBackups(); change { $0 = ClipLibrary() } }

    /// Antes de o app sair.
    func quit() {
        ClipShare.purge()
        ClipBackup.purge(includingOwn: true)
        if defaults.bool(forKey: Pref.clipboardClearOnQuit) { clearHistory() }
    }

    func prune() {
        lastPrune = Date()
        change(animated: false) { _ in }
    }

    /// Desligado, nada sai por prazo ou tamanho (só o que for pedido), salvo com `retaining`.
    private func change(animated: Bool = true, retaining: Bool = false, _ edit: (inout ClipLibrary) -> Void) {
        var next = library
        edit(&next)
        if enabled || retaining {
            next.prune(limit: limit, maxImages: persisting ? Self.diskImages : Self.memoryImages, maxAge: retention.maxAge,
                       imageMaxAge: imageRetention.maxAge, maxBytes: maxBytes, held: held())
        }
        defer { scheduleSensitive() }
        // Inclui o que nem chegou a entrar (recusado por um teto): não fica na memória.
        if !memory.isEmpty {
            let used = Set(next.items.flatMap(\.dataFiles))
            memory = memory.filter { used.contains($0.key) }
        }
        guard next != library else { return }
        let dropped = Set(library.items.flatMap(\.dataFiles)).subtracting(next.items.flatMap(\.dataFiles))
        if animated { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { library = next } } else { library = next }
        for name in dropped { thumbnails.removeObject(forKey: name as NSString) }
        ClipSearchIndex.shared.keep(Set(library.items.map(\.id)))
        save()
    }

    private func save() {
        guard persisting else { return }
        // Um por pasta: no app há só uma; nos testes, cada histórico grava o seu.
        DelayedSaver.shared.schedule("clipboard-\(archive.dir.path)") { [weak self] in
            guard let self, self.persisting else { return }
            let ok = self.archive.save(self.library)
            // No meio de uma importação há anexos gravados que ainda não têm item.
            if !self.importing { self.archive.sweep(keeping: Set(self.library.items.flatMap(\.dataFiles))) }
            if self.saveFailed == ok { self.saveFailed = !ok }
        }
    }

    // MARK: - Importação (ClipBackup)

    var isPersisting: Bool { persisting }
    var readsImages: Bool { ocrEnabled }

    var importRules: ClipImportRules {
        ClipImportRules(limit: limit, maxImages: Self.diskImages, maxAge: retention.maxAge,
                        imageMaxAge: imageRetention.maxAge, maxBytes: maxBytes)
    }

    /// O que procurar (`nil` com o reconhecimento desligado), se não salva e em quanto tempo apaga.
    var importSensitiveRules: (categories: SensitiveCategories?, skips: Bool, expiry: Int?) {
        guard sensitiveEnabled else { return (nil, false, nil) }
        let chosen = defaults.integer(forKey: Pref.clipboardSensitiveSeconds)
        let expiry = sensitiveAction == .expire ? (chosen > 0 ? chosen : SensitiveAction.defaultSeconds) : nil
        return (sensitiveCategories, sensitiveAction == .skip, expiry)
    }

    func storeAttachment(_ data: Data, as name: String) -> Bool { persisting && archive.saveImage(data, as: name) }

    func mergeImported(_ items: [ClipItem], pinboards: [ClipPinboard])
        -> (added: Set<UUID>, alreadyPresent: Int, outside: Set<UUID>, unlimitSpace: Bool) {
        var next = library
        let result = next.merge(items, pinboards: pinboards, rules: importRules)
        // Antes de aplicar os tetos: senão o que já existia seria apagado para caber o importado.
        if result.unlimitSpace { defaults.set(0, forKey: Pref.clipboardSpaceMB) }
        change { $0 = next }
        enqueuePendingOCR()
        return result
    }

    func saveSoon() { save() }

    /// Os anexos como estão guardados, para ler fora da thread principal.
    var attachmentReader: @Sendable (String) -> Data? {
        if persisting { return archive.reader() }
        let memory = memory
        return { memory[$0] }
    }

    // MARK: - Imagens e formatação

    func rich(_ item: ClipItem) -> ClipRich? {
        guard let name = item.richFile, let data = persisting ? archive.image(name) : memory[name] else { return nil }
        return ClipRich(encoded: data)
    }

    /// Como está guardada (PNG ou HEIC).
    func imageData(_ item: ClipItem) -> Data? { item.imageFile.flatMap { data($0) } }

    /// Para colar e arrastar: sempre PNG.
    func pngData(_ item: ClipItem) -> Data? { imageData(item).flatMap { ClipImage.png($0) } }

    /// Miniatura para os cartões (a imagem inteira só é lida para copiar e para a prévia grande).
    func thumbnail(_ item: ClipItem) -> NSImage? { thumbnail(named: item.imageFile) }

    func linkImage(_ item: ClipItem) -> NSImage? { thumbnail(named: item.linkImage) }

    private func thumbnail(named name: String?) -> NSImage? {
        guard let name else { return nil }
        if let cached = thumbnails.object(forKey: name as NSString) { return cached }
        guard let data = data(name), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 520,
              ] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnails.setObject(image, forKey: name as NSString)
        return image
    }
}
