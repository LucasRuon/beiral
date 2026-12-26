import AppKit
import Testing
@testable import Beiral

@Suite struct PastePlanTests {
    @Test func soColaNoAppQueEstavaNaFrente() {
        #expect(PastePlan.make(trusted: true, target: 10, frontmost: 10, ownPID: 1) == .paste(10))
        // Sem saber qual era, ou com outro na frente agora, não cola.
        #expect(PastePlan.make(trusted: true, target: nil, frontmost: 10, ownPID: 1) == .noTarget)
        #expect(PastePlan.make(trusted: true, target: nil, frontmost: nil, ownPID: 1) == .noTarget)
        #expect(PastePlan.make(trusted: true, target: 10, frontmost: 11, ownPID: 1) == .noTarget)
        #expect(PastePlan.make(trusted: true, target: 10, frontmost: nil, ownPID: 1) == .noTarget)
        // Nunca no próprio Beiral.
        #expect(PastePlan.make(trusted: true, target: 1, frontmost: 1, ownPID: 1) == .noTarget)
        #expect(PastePlan.make(trusted: false, target: 10, frontmost: 10, ownPID: 1) == .needsPermission)
    }

    @Test func esperaOFocoVoltar() {
        func decide(_ focused: pid_t?, front: pid_t? = 10, target: pid_t? = 10, same: Bool = true, ms: Int = 0) -> FocusHandoff.Decision {
            FocusHandoff.decide(focusedPID: focused, ownPID: 1, targetPID: target, frontmostPID: front,
                                clipboardUnchanged: same, elapsed: .milliseconds(ms))
        }
        #expect(decide(10) == .send)
        #expect(decide(1) == .wait)
        #expect(decide(1, ms: 200) == .cancel)
        #expect(decide(nil) == .wait)
        #expect(decide(nil, ms: 200) == .send)
        #expect(decide(nil, front: 11, ms: 200) == .cancel)
        #expect(decide(12) == .cancel)
        #expect(decide(10, front: 12) == .cancel)
        #expect(decide(10, target: nil) == .cancel)
        #expect(decide(10, same: false) == .cancel)
    }

    @Test func aTeclaDoVSegueOLayout() {
        #expect(PasteKey.keyCode(translate: { $0 == 9 ? "v" : "x" }) == 9)
        // Dvorak: a posição do V digita K.
        #expect(PasteKey.keyCode(translate: { $0 == 9 ? "k" : $0 == 47 ? "v" : "x" }) == 47)
        #expect(PasteKey.keyCode(translate: { _ in nil }) == nil)
    }
}

@Suite struct ClipSelectionTests {
    private let ids = (0..<5).map { _ in UUID() }

    @Test func ordemDaSelecao() {
        var s = ClipSelection()
        s.toggle(ids[3], current: ids[0])
        #expect(s.ids == [ids[0], ids[3]])
        s.toggle(ids[1], current: ids[0])
        #expect(s.number(of: ids[1]) == 3)
        s.toggle(ids[0], current: nil)
        #expect(s.ids == [ids[3], ids[1]])
        s.toggle(ids[3], current: nil)
        #expect(!s.isActive)   // um só não é seleção múltipla
    }

    @Test func tirarOPenultimoDevolveOQueSobrou() {
        var s = ClipSelection()
        #expect(s.toggle(ids[1], current: ids[0]) == nil)
        #expect(s.toggle(ids[1], current: ids[0]) == ids[0])
        #expect(!s.isActive)
    }

    @Test func filaDaPilhaNaoSaiPeloTeto() {
        var lib = ClipLibrary()
        for t in ["a", "b", "c"] { lib.insert(ClipPasteboard.item(.text(t), app: nil, appName: nil)) }
        lib.prune(limit: 1, maxImages: 8, maxAge: nil, held: [lib.items[2].id])
        #expect(lib.items.map(\.text) == ["c", "a"])
    }

    @Test func intervalo() {
        var s = ClipSelection()
        s.extend(to: ids[3], in: ids, current: ids[1])
        #expect(s.ids == Array(ids[1...3]))
        // O ponto de partida fica; para trás, a ordem segue o gesto.
        s.extend(to: ids[0], in: ids, current: ids[3])
        #expect(s.ids == [ids[1], ids[0]])
        s.all(ids)
        #expect(s.ids == ids)
        s.keep([ids[2], ids[4]])
        #expect(s.ids == [ids[2], ids[4]])
        s.keep([ids[4]])
        #expect(!s.isActive)
    }
}

/// Um histórico com pasta, chave, preferências e área de transferência só do teste.
@MainActor
private final class Bench {
    let tmp = TempDir()
    let keys = MemoryKeys()
    let suite = testSuiteName()
    let board = NSPasteboard(name: .init("beiral-test-\(UUID().uuidString)"))
    let defaults: UserDefaults
    let history: ClipboardHistory

    init(persist: Bool = false) {
        defaults = UserDefaults(suiteName: suite)!
        // Sem `register(defaults:)`: o domínio de registro vale para o processo inteiro.
        defaults.set(true, forKey: Pref.clipboardHistory)
        defaults.set(true, forKey: Pref.clipboardCapture)
        defaults.set(100, forKey: Pref.clipboardLimit)
        defaults.set(persist, forKey: Pref.clipboardPersist)
        history = ClipboardHistory(pasteboard: board, archive: ClipArchive(dir: tmp.url.appendingPathComponent("Clipboard"), keys: keys), defaults: defaults)
        history.start()
    }

    deinit {
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
    }

    /// Como um app copiando.
    func copy(_ text: String, rtf: Data? = nil, html: Data? = nil) {
        board.clearContents()
        board.setString(text, forType: .string)
        if let rtf { board.setData(rtf, forType: .rtf) }
        if let html { board.setData(html, forType: .html) }
        history.poll(frontmost: ("com.exemplo.editor", "Editor"))
    }

    var text: String? { board.string(forType: .string) }
}

private let rtf = Data(#"{\rtf1\ansi \b negrito}"#.utf8)
private let html = Data("<b>negrito-MARCA</b>".utf8)

@MainActor
@Suite struct ClipRichTests {
    @Test func guardaEDevolveAFormatacao() {
        let bench = Bench()
        bench.copy("negrito", rtf: rtf, html: html)
        let item = bench.history.entries[0]
        #expect(item.richFile != nil)
        bench.copy("outro")
        #expect(bench.history.copy(item))
        #expect(bench.board.data(forType: .rtf) == rtf)
        #expect(bench.board.data(forType: .html) == html)
        #expect(bench.history.copy(item, plain: true))
        #expect(bench.text == "negrito")
        #expect(bench.board.data(forType: .rtf) == nil && bench.board.data(forType: .html) == nil)
    }

    @Test func sempreSemFormatacaoValeEmQualquerCopia() {
        let bench = Bench()
        bench.copy("negrito", rtf: rtf)
        bench.defaults.set(true, forKey: Pref.clipboardPlainText)
        #expect(bench.history.copy(bench.history.entries[0]))
        #expect(bench.board.data(forType: .rtf) == nil && bench.text == "negrito")
    }

    @Test func exclusaoEmLotePoupaOsFixados() {
        let bench = Bench()
        bench.copy("um")
        bench.copy("dois")
        bench.history.toggleFavorite(bench.history.entries[1])
        #expect(bench.history.removeLoose(bench.history.entries) == 1)
        #expect(bench.history.entries.map(\.text) == ["um"])
    }

    @Test func copiarDeNovoFicaComAFormatacaoNova() {
        let bench = Bench()
        bench.copy("a", rtf: rtf)
        bench.copy("a", html: html)
        #expect(bench.history.entries.count == 1)
        #expect(bench.history.rich(bench.history.entries[0]) == ClipRich(rtf: nil, html: html))
        bench.copy("a")
        #expect(bench.history.entries[0].richFile == nil)
    }

    @Test func salvaCifradaEApagaComOItem() throws {
        let bench = Bench(persist: true)
        bench.copy("negrito", html: html)
        let item = bench.history.entries[0]
        let file = bench.tmp.url.appendingPathComponent("Clipboard/imagens-cifradas/\(item.richFile!)")
        let sealed = try Data(contentsOf: file)
        #expect(sealed.range(of: Data("MARCA".utf8)) == nil)
        #expect(bench.history.rich(item)?.html == html)
        // Desligar "salvar" leva a formatação para a memória.
        bench.defaults.set(false, forKey: Pref.clipboardPersist)
        bench.history.sync()
        #expect(bench.history.rich(item)?.html == html)
        bench.history.remove(item)
        #expect(bench.history.rich(item) == nil)
    }

    @Test func variosDeUmaVez() throws {
        let bench = Bench()
        let file = bench.tmp.write("a.txt", "x")
        bench.copy("um", rtf: rtf)
        bench.copy("https://exemplo.com")
        bench.board.clearContents()
        bench.board.writeObjects([file as NSURL])
        bench.history.poll(frontmost: ("com.apple.finder", "Finder"))
        let items = bench.history.entries   // arquivo, link, texto
        #expect(bench.history.copy([items[2], items[1], items[0]]))
        let urls = bench.board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.map(\.lastPathComponent) == ["a.txt"])
        #expect(bench.board.pasteboardItems?.compactMap { $0.string(forType: .string) }.first == "um\nhttps://exemplo.com")
        // A escrita do app não vira item novo.
        bench.history.poll(frontmost: ("com.exemplo.editor", "Editor"))
        #expect(bench.history.entries.count == 3)
    }

    @Test func pausaPorTempoDeixaDeForaOQueFoiCopiado() {
        let bench = Bench()
        bench.history.pause(for: 60)
        #expect(!bench.history.recording && bench.history.pausedUntil != nil)
        bench.copy("durante a pausa")
        bench.history.unpause()
        bench.history.poll(frontmost: ("com.exemplo.editor", "Editor"))
        #expect(bench.history.entries.isEmpty)
        bench.copy("depois")
        #expect(bench.history.entries.map(\.text) == ["depois"])
        bench.defaults.set(Date().timeIntervalSince1970 - 1, forKey: Pref.clipboardPausedUntil)
        #expect(bench.history.recording)   // prazo vencido
        bench.history.pause(for: nil)
        #expect(!bench.history.recording && bench.history.pausedUntil == nil)
    }
}

@MainActor
@Suite struct ClipStackTests {
    private func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    @Test func colaUmPorVezNaOrdem() async {
        let bench = Bench()
        let stack = ClipStackController(history: bench.history, showsPanel: false)
        stack.activate()
        bench.copy("um")
        bench.copy("dois")
        bench.copy("três")
        // A área de transferência fica sempre com o primeiro, e o histórico não muda de ordem.
        #expect(bench.text == "um")
        #expect(stack.items.map(\.text) == ["um", "dois", "três"])
        #expect(bench.history.entries.map(\.text) == ["três", "dois", "um"])
        stack.sawPaste(delay: 0)
        stack.sawPaste(delay: 0)   // repetido antes da troca: não pula
        await settle()
        #expect(bench.text == "dois")
        stack.sawPaste(delay: 0)
        await settle()
        stack.sawPaste(delay: 0)
        await settle()
        #expect(!stack.isActive && stack.items.isEmpty)
    }

    @Test func naoAvancaQuandoOColadoEOutraCoisa() async {
        let bench = Bench()
        let stack = ClipStackController(history: bench.history, showsPanel: false)
        stack.activate()
        bench.copy("um")
        bench.copy("dois")
        // Uma senha de gerenciador não entra no histórico nem faz a fila andar.
        bench.board.clearContents()
        bench.board.setString("segredo", forType: .string)
        bench.board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        bench.history.poll(frontmost: ("com.exemplo.senhas", "Senhas"))
        stack.sawPaste(delay: 0)
        await settle()
        #expect(stack.items.map(\.text) == ["um", "dois"])
        stack.reload()
        #expect(bench.text == "um")
    }

    @Test func sumirOPrimeiroNaoApagaOQueFoiCopiadoFora() async {
        let bench = Bench()
        let stack = ClipStackController(history: bench.history, showsPanel: false)
        stack.activate()
        bench.copy("um")
        bench.copy("dois")
        // Sem o timer do histórico: com a máquina carregada ele lia o "segredo" antes da conferência.
        bench.defaults.set(false, forKey: Pref.clipboardCapture)
        bench.history.sync()
        bench.board.clearContents()
        bench.board.setString("segredo", forType: .string)
        bench.history.remove(stack.items[0])
        await settle()
        #expect(bench.text == "segredo" && stack.items.map(\.text) == ["dois"])
        stack.deactivate()
    }

    @Test func removerEDesligar() async {
        let bench = Bench()
        bench.copy("um")
        bench.copy("dois")
        let stack = ClipStackController(history: bench.history, showsPanel: false)
        stack.add([bench.history.entries[1], bench.history.entries[0]])
        #expect(bench.text == "um")
        stack.remove(stack.items[0].id)
        #expect(bench.text == "dois")
        // Apagado do histórico sai da fila.
        bench.history.remove(bench.history.entries[0])
        await settle()
        #expect(stack.items.isEmpty)
        stack.deactivate()
        bench.copy("três")
        #expect(stack.items.isEmpty && bench.text == "três")
    }
}
