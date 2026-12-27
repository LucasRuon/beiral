import AppKit
import CoreImage
import CryptoKit
import Network
import Testing
import WebKit
@testable import Beiral

private let calendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
    return c
}()
private let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12))!

private func item(_ text: String, app: String? = nil, date: Date = now, _ change: (inout ClipItem) -> Void = { _ in }) -> ClipItem {
    var item = ClipPasteboard.item(.text(text), app: nil, appName: app, date: date)
    change(&item)
    return item
}

private func matches(_ query: String, _ item: ClipItem, category: String? = nil) -> Bool {
    ClipSearch(query, now: now, calendar: calendar, locale: Locale(identifier: "pt_BR")).matches(item, pinboards: [category].compactMap { $0 })
}

private let renderer = CIContext()

/// Grainy PNG, like a photo: PNG compresses poorly and HEIC is much smaller. With text, uses a white background.
private func png(width: Int, height: Int, text: String? = nil) -> Data {
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    var image = CIFilter(name: "CIRandomGenerator")!.outputImage!.settingAlphaOne(in: rect)
        .applyingGaussianBlur(sigma: 1.2).cropped(to: rect)
    if let text {
        let label = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
        let filter = CIFilter(name: "CIAttributedTextImageGenerator", parameters: ["inputText": label])!
        image = filter.outputImage!.transformed(by: .init(translationX: 20, y: CGFloat(height) / 2 - 20))
            .composited(over: CIImage(color: .white).cropped(to: rect))
    }
    let cg = renderer.createCGImage(image, from: rect)!
    return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!
}

@Suite struct ClipSearchTests {
    @Test func wordsIgnoreAccentsAndPhrasesMatch() {
        let note = item("Reunião de orçamento na quinta", app: "Notas")
        #expect(matches("orcamento reuniao", note))
        #expect(matches("\"de orçamento\"", note))
        #expect(!matches("\"orçamento de\"", note))
        #expect(!matches("orçamento sexta", note))
        #expect(matches("  ", note))
    }

    @Test func appFilterMatches() {
        let note = item("oi", app: "Google Chrome")
        #expect(matches("app:chrome", note))
        #expect(matches("app:\"google chrome\"", note))
        #expect(!matches("app:safari", note))
        #expect(matches("app:safari app:chrome", note))
        // No value yet: does not filter.
        #expect(matches("app:", note))
    }

    @Test func typeFilterMatches() {
        #expect(matches("tipo:link", item("https://exemplo.com")))
        #expect(matches("type:links", item("https://exemplo.com")))
        #expect(!matches("tipo:imagem", item("https://exemplo.com")))
        #expect(matches("tipo:cor", item("#ff8800")))
        #expect(matches("tipo:sensível", item("x") { $0.sensitive = SensitiveKind.password.rawValue }))
        #expect(!matches("tipo:sensivel", item("x")))
        // An unknown type becomes a word.
        #expect(matches("tipo:foguete", item("tipo:foguete")))
    }

    @Test func dateFilterMatches() {
        let today = item("a"), yesterday = item("a", date: now.addingTimeInterval(-86_400))
        let old = item("a", date: now.addingTimeInterval(-20 * 86_400))
        #expect(matches("data:hoje", today) && !matches("data:hoje", yesterday))
        #expect(matches("data:ontem", yesterday) && !matches("data:ontem", today))
        #expect(matches("data:semana", yesterday) && !matches("data:semana", old))
        #expect(matches("data:mês", old))
        #expect(matches("data:23/12", yesterday) && matches("data:2026-12-24", today) && matches("data:24/12/26", today))
        #expect(!matches("data:31/02", today))
    }

    @Test func addressesAndTimesCountAsWords() {
        let link = item("https://exemplo.com/a")
        #expect(matches("https://exemplo.com", link))
        #expect(matches("10:30", item("começa 10:30")))
    }

    @Test func imageTextAndLinkTitleAreSearchable() {
        let shot = item("x") { $0.kind = .image; $0.text = ""; $0.ocr = "Nota fiscal 123" }
        #expect(matches("nota fiscal tipo:imagem", shot))
        let link = item("https://exemplo.com") { $0.linkTitle = "Receita de pão" }
        #expect(matches("receita pao", link))
        // The index tracks the changed item.
        var changed = link
        changed.linkTitle = "Outra coisa"
        #expect(!matches("receita", changed))
    }

    @Test func hiddenContentCannotBeFoundByContent() {
        let secret = item("minhasenha123!") { $0.sensitive = SensitiveKind.password.rawValue; $0.ocr = "segredo" }
        #expect(!matches("minhasenha", secret))
        #expect(!matches("segredo", secret))
        #expect(matches("password", secret))
    }

    @Test func categoryCombinesWithClipboardPanelFilters() {
        var library = ClipLibrary()
        let category = library.addPinboard("Trabalho")!
        library.insert(item("relatório"))
        library.insert(item("relatório antigo") { $0.pinboards = [category.id] })
        #expect(ClipFilter(query: "categoria:trabalho relatorio").apply(library.items, pinboards: library.pinboards).map(\.text) == ["relatório antigo"])
        #expect(ClipFilter(query: "relatorio", kind: .link).apply(library.items).isEmpty)
    }

    @Test func suggestionsAreProvided() {
        #expect(ClipSearch.suggestions(for: "ty", apps: [])?.options == ["type:"])
        let apps = ["Google Chrome", "Safari"]
        let s = ClipSearch.suggestions(for: "nota app:chr", apps: apps)
        #expect(s?.options == ["app:\"Google Chrome\" "])
        #expect(s?.apply(s!.options[0], to: "nota app:chr") == "nota app:\"Google Chrome\" ")
        #expect(ClipSearch.suggestions(for: "date:", apps: [])?.options.first == "date:today ")
        #expect(ClipSearch.suggestions(for: "type:ima", apps: [])?.options == ["type:image "])
        #expect(ClipSearch.suggestions(for: "type:image", apps: []) == nil)
        #expect(ClipSearch.suggestions(for: "palavra ", apps: apps) == nil)
    }
}

@Suite struct ClipLimitsTests {
    private func image(_ name: String, bytes: Int, age: TimeInterval = 0) -> ClipItem {
        item(name, date: now.addingTimeInterval(-age)) { $0.kind = .image; $0.bytes = bytes }
    }

    @Test func imageExpirationCanBeShorterThanOtherContent() {
        var library = ClipLibrary(items: [image("nova", bytes: 1), image("velha", bytes: 1, age: 10 * 86_400),
                                          item("texto velho", date: now.addingTimeInterval(-10 * 86_400))])
        library.prune(limit: 0, maxImages: 10, maxAge: nil, imageMaxAge: ClipImageRetention.week.maxAge, now: now)
        #expect(library.items.map(\.text) == ["nova", "texto velho"])
    }

    @Test func spaceLimitRemovesOldestImagesFirst() {
        let attachment = item("com formatação") { $0.bytes = 40; $0.date = now.addingTimeInterval(-100) }
        var library = ClipLibrary(items: [image("3", bytes: 50), image("2", bytes: 50), image("1", bytes: 50), attachment])
        library.prune(limit: 0, maxImages: 10, maxAge: nil, maxBytes: 140, now: now)
        #expect(library.items.map(\.text) == ["3", "2", "com formatação"])
        // With no sufficiently large image, text loses its attachment but stays; the pinned item stays and counts.
        library.items[0].favorite = true
        library.prune(limit: 0, maxImages: 10, maxAge: nil, maxBytes: 40, now: now)
        #expect(library.items.map(\.text) == ["3", "com formatação"])
        #expect(library.items[1].bytes == nil && library.items[1].richFile == nil)
    }

    @Test func newestItemIsNotRemovedForSpace() {
        var library = ClipLibrary(items: [image("novo", bytes: 50), image("fixado", bytes: 500)])
        library.items[1].favorite = true
        library.prune(limit: 0, maxImages: 10, maxAge: nil, maxBytes: 100, now: now)
        #expect(library.items.map(\.text) == ["novo", "fixado"])
    }

    @Test func unlimitedStorageKeepsEverythingAndTheStackQueue() {
        var library = ClipLibrary(items: [image("2", bytes: 50), image("1", bytes: 50)])
        library.prune(limit: 0, maxImages: 10, maxAge: nil, maxBytes: 0, now: now)
        #expect(library.items.count == 2)
        library.prune(limit: 0, maxImages: 10, maxAge: nil, maxBytes: 10, held: [library.items[1].id], now: now)
        #expect(library.items.map(\.text) == ["2", "1"])
    }
}

@Suite struct ClipImageTests {
    @Test func heicIsSmallerAndConvertsBackToPNG() throws {
        let source = png(width: 600, height: 400)
        let stored = ClipImage.store(png: source, width: 600, height: 400, quality: .high)
        #expect(stored.heic && stored.data.count < source.count && stored.width == 600)
        let back = try #require(ClipImage.png(stored.data))
        #expect(back.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(NSBitmapImageRep(data: back)?.pixelsWide == 600)
        #expect(ClipImage.store(png: source, width: 600, height: 400, quality: .original).data == source)
    }

    @Test func retinaDensitySurvivesHEICConversion() throws {
        let rep = try #require(NSBitmapImageRep(data: png(width: 600, height: 400)))
        rep.size = NSSize(width: 300, height: 200)   // 144 dpi
        let retina = try #require(rep.representation(using: .png, properties: [:]))
        let stored = ClipImage.store(png: retina, width: 600, height: 400, quality: .high)
        #expect(stored.heic)
        let decoded = try #require(ClipImage.png(stored.data))
        let back = try #require(NSBitmapImageRep(data: decoded))
        #expect(back.pixelsWide == 600 && abs(back.size.width - 300) < 1)
    }

    @Test func compactModeReducesSize() {
        let stored = ClipImage.store(png: png(width: 2400, height: 1200), width: 2400, height: 1200, quality: .economy)
        #expect(stored.width == 2000 && stored.height == 1000)
    }
}

@Suite struct LinkSafetyTests {
    @Test func localNetworksAndSingleUseLinksAreExcluded() {
        func ok(_ s: String) -> Bool { LinkSafety.shouldFetchPreview(URL(string: s)!) }
        #expect(ok("https://exemplo.com/como-fazer-bolo-de-cenoura-2026"))
        for bad in ["http://localhost:3000", "http://192.168.0.1", "http://nas", "http://impressora.local", "https://[::1]/",
                    "https://u:p\u{40}exemplo.com", "https://exemplo.com/reset-password", "https://exemplo.com/?token=abc",
                    "https://exemplo.com/#access_token=x", "https://exemplo.com/s/a1b2c3d4e5f6a1b2c3d4e5f6a1b2", "ftp://exemplo.com"] {
            #expect(!ok(bad), "\(bad)")
        }
    }

    @Test func interactivePreviewIsFiltered() {
        #expect(PreviewNetwork.destination("CONNECT exemplo.com:443 HTTP/1.1") == "exemplo.com")
        #expect(PreviewNetwork.destination("CONNECT exemplo.com:80 HTTP/1.1") == nil)
        #expect(PreviewNetwork.destination("CONNECT localhost:443 HTTP/1.1") == nil)
        #expect(PreviewNetwork.destination("GET http://exemplo.com/ HTTP/1.1") == nil)
        #expect(!PreviewNetwork.isPublic("10.0.0.1") && !PreviewNetwork.isPublic("127.0.0.1") && !PreviewNetwork.isPublic("fe80::1"))
        #expect(PreviewNetwork.isPublic("93.184.216.34") && PreviewNetwork.isPublic("2606:2800:220:1::1"))
    }

    @Test func previewAddressHasNoTracking() {
        #expect(LinkMetadata.url(for: item("https://exemplo.com/a?utm_source=x&p=1"))?.absoluteString == "https://exemplo.com/a?p=1")
        #expect(LinkMetadata.url(for: item("https://exemplo.com") { $0.sensitive = "apiKey" }) == nil)
        #expect(LinkMetadata.url(for: item("texto")) == nil)
    }
}

@MainActor
@Suite final class ClipFindHistoryTests {
    private let dir = TempDir()
    private let pasteboard = NSPasteboard(name: .init("beiral-tests-\(UUID().uuidString)"))
    private let defaults: UserDefaults
    private let keys = MemoryKeys()
    private let visited = Visited()

    final class Visited { var urls: [String] = [] }

    init() {
        defaults = UserDefaults(suiteName: testSuiteName())!
        defaults.set(true, forKey: Pref.clipboardHistory)
        defaults.set(true, forKey: Pref.clipboardCapture)
        defaults.set(100, forKey: Pref.clipboardLimit)
    }

    deinit { pasteboard.releaseGlobally() }

    private func history(persist: Bool = false, ocr: String? = nil, preview: Data? = nil) -> ClipboardHistory {
        if persist { defaults.set(true, forKey: Pref.clipboardPersist) }
        let history = ClipboardHistory(pasteboard: pasteboard, archive: ClipArchive(dir: dir.url, keys: keys), defaults: defaults)
        history.recognize = { _ in ocr }
        let visited = self.visited
        history.fetchPreview = { url in
            visited.urls.append(url.absoluteString)
            return .init(title: "Título de teste", image: preview)
        }
        history.start()
        return history
    }

    private func copy(_ data: Data, type: NSPasteboard.PasteboardType = .png, remote: Bool = false, in history: ClipboardHistory) async {
        pasteboard.clearContents()
        pasteboard.setData(data, forType: type)
        if remote { pasteboard.setData(Data(), forType: ClipPasteboard.remoteType) }
        history.poll(frontmost: ("com.exemplo.app", "Exemplo"))
        await history.conversion?.value
        await history.reading?.value
    }

    private func copy(_ text: String, in history: ClipboardHistory) async {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        history.poll(frontmost: ("com.exemplo.app", "Exemplo"))
        for task in history.fetching.values { await task.value }
    }

    @Test func imageTextIsStoredAndDisablingDeletesIt() async {
        defaults.set(true, forKey: Pref.clipboardOCR)
        let history = history(ocr: "Recibo do mercado")
        await copy(png(width: 200, height: 100), in: history)
        #expect(history.entries.first?.ocr == "Recibo do mercado")
        #expect(ClipFilter(query: "recibo").apply(history.entries).count == 1)
        defaults.set(false, forKey: Pref.clipboardOCR)
        history.sync()
        #expect(history.entries.first?.ocr == nil && history.entries.count == 1)
    }

    @Test func sensitiveImageTextIsNotStored() async {
        defaults.set(true, forKey: Pref.clipboardOCR)
        let history = history(ocr: "Cliente\n123.456.789-09")
        await copy(png(width: 200, height: 100), in: history)
        #expect(history.entries.first?.ocr == nil && history.entries.first?.ocrDone == true)
    }

    @Test func sensitiveContentIsDetectedMidLine() {
        for text in ["CPF: 529.982.247-25", "Senha: Abc@12345", "Cartão 4111 1111 1111 1111 válido", "password = hunter22"] {
            #expect(ClipOCR.containsSensitive(text, categories: .all), "\(text)")
        }
        for text in ["Total R$ 42,50", "Esqueceu a senha? Clique aqui", "Pedido 2026-12-24 nº 123456"] {
            #expect(!ClipOCR.containsSensitive(text, categories: .all), "\(text)")
        }
    }

    @Test func copiedFileIsNotOpened() async {
        defaults.set(true, forKey: Pref.clipboardOCR)
        let history = history(ocr: "nunca")
        let file = dir.write("foto.png", "x")
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        history.poll(frontmost: ("com.apple.finder", "Finder"))
        #expect(history.entries.first?.kind == .file && history.reading == nil)
    }

    @Test func textCopiedDuringConversionStaysInFront() async {
        defaults.set(ClipImageQuality.high.rawValue, forKey: Pref.clipboardImageQuality)
        let history = history()
        pasteboard.clearContents()
        pasteboard.setData(png(width: 600, height: 400), forType: .png)
        history.poll(frontmost: ("com.exemplo.app", "Exemplo"))
        pasteboard.clearContents()
        pasteboard.setString("depois", forType: .string)
        history.poll(frontmost: ("com.exemplo.app", "Exemplo"))
        await history.conversion?.value
        #expect(history.entries.map(\.kind) == [.text, .image])
    }

    @Test func unansweredLinkIsRetried() async {
        defaults.set(true, forKey: Pref.clipboardLinkPreviews)
        let history = history()
        let visited = self.visited
        history.fetchPreview = { url in visited.urls.append(url.absoluteString); return .init() }
        await copy("https://exemplo.com/offline", in: history)
        await copy("outra coisa", in: history)
        await copy("https://exemplo.com/offline", in: history)
        #expect(visited.urls.count == 2 && history.entries.first?.linkDone != true)
    }

    @Test func updatingPreservesItemsAlreadyAboveTheLimit() throws {
        let archive = ClipArchive(dir: dir.url, keys: keys)
        var library = try archive.open()
        // Two old attachments without recorded sizes, together exceeding 1 MB.
        for name in ["a", "b"] {
            var entry = item(name) { $0.kind = .image; $0.imageFile = "\(name).png" }
            entry.date = Date()
            library.insert(entry)
            #expect(archive.saveImage(Data(count: 700_000), as: "\(name).png"))
        }
        #expect(archive.save(library))
        #expect(archive.imageSize("a.png") == 700_000)
        defaults.set(1, forKey: Pref.clipboardSpaceMB)
        let history = history(persist: true)
        #expect(history.entries.count == 2 && defaults.integer(forKey: Pref.clipboardSpaceMB) == 0)
    }

    @Test func interactivePreviewHasNoWebRTC() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(InteractiveLinkPreview.noRealtime)
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 10, height: 10), configuration: configuration)
        view.loadHTMLString("<p>x</p>", baseURL: nil)
        for _ in 0..<100 where view.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let kind = try await view.evaluateJavaScript("typeof window.RTCPeerConnection + typeof window.WebTransport")
        #expect(kind as? String == "undefinedundefined")
    }

    @Test func disabledOCRReadsNothing() async {
        let history = history(ocr: "nunca")
        await copy(png(width: 200, height: 100), in: history)
        #expect(history.reading == nil && history.entries.first?.ocr == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "The CI virtual machine cannot read images with Vision"))
    func visionReadsATestImage() async {
        let image = png(width: 600, height: 160, text: "Beiral 2026")
        let text = await ClipOCR.offMain { ClipOCR.recognize(image) }
        #expect(text?.contains("Beiral") == true)
    }

    @Test func linkIsVisitedOnlyWhenEnabled() async {
        let off = history()
        await copy("https://exemplo.com/pagina", in: off)
        #expect(visited.urls.isEmpty)

        defaults.set(true, forKey: Pref.clipboardLinkPreviews)
        await copy("https://exemplo.com/outra?utm_source=x", in: off)
        #expect(visited.urls == ["https://exemplo.com/outra"])
        #expect(off.entries.first?.linkTitle == "Título de teste")
        // Copying again does not visit again.
        await copy("https://exemplo.com/outra?utm_source=x", in: off)
        #expect(visited.urls.count == 1 && off.entries.first?.linkTitle == "Título de teste")
        await copy("http://192.168.0.1/admin", in: off)
        await copy("https://exemplo.com/reset?token=abc", in: off)
        #expect(visited.urls.count == 1)
    }

    @Test func heicImageIsEncryptedAndPastesAsPNG() async throws {
        defaults.set(ClipImageQuality.high.rawValue, forKey: Pref.clipboardImageQuality)
        let history = history(persist: true)
        let source = png(width: 450, height: 300)
        await copy(source, in: history)
        let entry = try #require(history.entries.first)
        #expect(entry.imageFile?.hasSuffix(".heic") == true && entry.width == 450)
        #expect(entry.bytes == history.imageData(entry)?.count && history.storedBytes < source.count)
        #expect(history.thumbnail(entry) != nil)
        // The same content again creates neither a new item nor a new file.
        await copy(source, in: history)
        #expect(history.entries.count == 1 && history.entries.first?.copies == 2)
        #expect(history.copy(history.entries[0]))
        #expect(pasteboard.data(forType: .png)?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
    }

    @Test func iPhoneImageHasItsOwnSourceDespiteAnIgnoredForegroundApp() async throws {
        defaults.set(["com.exemplo.app"], forKey: Pref.clipboardIgnored)
        let history = history()
        let jpeg = try #require(NSBitmapImageRep(data: png(width: 300, height: 200))?.representation(using: .jpeg, properties: [:]))
        await copy(jpeg, type: .init("public.jpeg"), remote: true, in: history)
        #expect(history.entries.first?.kind == .image)
        #expect(history.entries.first?.appName == "iPhone ou iPad" && history.entries.first?.app == ClipPasteboard.remoteSource)
    }

    @Test func discoveredDataNeverRemainsPlaintextOnDisk() async throws {
        defaults.set(true, forKey: Pref.clipboardOCR)
        defaults.set(true, forKey: Pref.clipboardLinkPreviews)
        let history = history(persist: true, ocr: "marca-ocr-9137", preview: png(width: 80, height: 60))
        await copy(png(width: 200, height: 100), in: history)
        await copy("https://exemplo.com/marca-link-9137", in: history)
        DelayedSaver.shared.flush()
        let files = (FileManager.default.enumerator(at: dir.url, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { !$0.hasDirectoryPath }
        #expect(files.count >= 3)
        for file in files {
            let data = try Data(contentsOf: file)
            for mark in ["marca-ocr-9137", "marca-link-9137", "Título de teste"] { #expect(data.range(of: Data(mark.utf8)) == nil) }
        }
        let again = ClipArchive(dir: dir.url, keys: keys)
        let saved = try again.open()
        #expect(saved.items.contains { $0.ocr == "marca-ocr-9137" })
        #expect(saved.items.contains { $0.linkImage != nil && again.image($0.linkImage!) != nil })
    }
}
