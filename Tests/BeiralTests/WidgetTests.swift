import AppKit
import SwiftUI
import Testing
@testable import Beiral

@Suite struct PrompterTests {
    typealias P = PrompterService

    @Test func wordsAndParagraphsAreCounted() {
        let w = P.tokenize("Olá, você!\nTudo  bem?\n\nSegundo\tparágrafo.")
        #expect(w.map(\.text) == ["Olá,", "você!", "Tudo", "bem?", "Segundo", "parágrafo."])
        #expect(w.map(\.key) == ["ola", "voce", "tudo", "bem", "segundo", "paragrafo"])
        #expect(w.map(\.paragraph) == [0, 0, 0, 0, 1, 1])
        #expect(P.tokenize(" \n\n ").isEmpty)
    }

    @Test func segmentsCoverTheEntireScript() {
        let script = (0..<40).map { "a\($0) b c d e f g h i fim." }.joined(separator: " ") + "\n\n" + String(repeating: "x ", count: 130)
        let words = P.tokenize(script)
        let blocks = P.blocks(words)
        #expect(blocks.flatMap(\.texts) == words.map(\.text))
        #expect(blocks.allSatisfy { $0.texts.count <= 60 })
        #expect(zip(blocks, blocks.dropFirst()).allSatisfy { $0.end == $1.start })
        #expect(blocks.filter(\.startsParagraph).count == 2)
        // Within a paragraph, the break falls at the end of a sentence.
        #expect(blocks.first?.texts.count == 30 && blocks.first?.texts.last == "fim.")
        for p in [0, 29, 30, 399, 400, words.count - 1] {
            let b = blocks[P.blockIndex(blocks, at: p)]
            #expect(b.start <= p && p < b.end)
        }
        #expect(P.blockIndex(blocks, at: words.count) == blocks.count - 1)
        #expect(P.blockIndex([], at: 0) == 0)
    }

    @Test func voiceAdvancesOnlyForward() {
        let w = P.tokenize("um dois três quatro cinco seis sete oito nove dez onze doze")
        #expect(P.advance(from: 0, hearing: ["um", "dois"], in: w) == 2)
        #expect(P.advance(from: 0, hearing: ["um", "ruido", "quatro"], in: w) == 4)
        #expect(P.advance(from: 4, hearing: ["um"], in: w) == 4)
        #expect(P.advance(from: 0, hearing: ["doze"], in: w) == 0)     // too far away (8 words)
        #expect(P.advance(from: 11, hearing: ["doze", "doze"], in: w) == 12)
    }
}

@Suite struct StoreTests {
    @Test func corruptedFileGetsABackup() throws {
        let dir = TempDir()
        JSONStore.save([TodoItem(text: "a")], as: "todos", in: dir.url)
        let ok: [TodoItem]? = JSONStore.load("todos", in: dir.url)
        #expect(ok?.map(\.text) == ["a"])
        dir.write("todos.json", "{quebrado")
        let bad: [TodoItem]? = JSONStore.load("todos", in: dir.url)
        #expect(bad == nil)
        #expect(try String(contentsOfFile: dir.path("todos.corrompido.json"), encoding: .utf8) == "{quebrado")
    }

    @Test @MainActor func eachBurstSavesOnce() async throws {
        let saver = DelayedSaver(delay: 0.05)
        var log: [String] = []
        for i in 1...5 { saver.schedule("a") { log.append("a\(i)") } }
        saver.schedule("b") { log.append("b") }
        #expect(log.isEmpty)
        try await Task.sleep(for: .seconds(0.4))
        #expect(log.sorted() == ["a5", "b"])
        saver.schedule("a") { log.append("fim") }
        saver.flush(); saver.flush()
        try await Task.sleep(for: .seconds(0.2))
        #expect(log.filter { $0 == "fim" }.count == 1)
    }
}

@Suite struct DelayedSaverLimitTests {
    @Test @MainActor func continuousTypingStillSaves() async throws {
        let saver = DelayedSaver(delay: 0.3, limit: 0.5)
        var saves = 0
        for _ in 0..<12 { saver.schedule("a") { saves += 1 }; try await Task.sleep(for: .seconds(0.1)) }
        #expect(saves >= 1)
    }
}

@Suite struct CalendarTests {
    @Test func busyDaysAreMarked() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        func d(_ m: Int, _ day: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: day, hour: h))! }
        func days(_ s: Date, _ e: Date) -> Set<Int> { CalendarService.days(of: [(s, e)], from: d(12, 1), to: cal.date(byAdding: .month, value: 1, to: d(12, 1))!, cal) }
        #expect(days(d(12, 5, 10), d(12, 5, 11)) == [5])
        #expect(days(d(12, 5, 10), d(12, 5, 10)) == [5])
        #expect(days(d(12, 5, 22), d(12, 7, 1)) == [5, 6, 7])
        #expect(days(d(11, 29), d(12, 3)) == [1, 2])
        #expect(days(d(11, 29), d(12, 1)) == [])
        #expect(days(d(12, 31, 23), d(12, 31, 23).addingTimeInterval(7200)) == [31])
    }
}

/// Long script reading rendered offscreen, measuring CPU and image output. Requires a test data directory:
/// BEIRAL_BENCH=1 BEIRAL_DEBUG=1 BEIRAL_DATA_DIR=<folder> swift test --filter PrompterReading
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BEIRAL_BENCH"] != nil && ProcessInfo.processInfo.environment["BEIRAL_DATA_DIR"] != nil), .serialized)
struct PrompterReadingTests {
    @Test @MainActor func longReadingIsHandled() async throws {
        let p = PrompterService.shared
        p.script = (1...700).map { "Esta é a frase número \($0) do roteiro de teste, com algumas palavras a mais." }.joined(separator: " ")
        p.wpm = 300
        let host = NSHostingView(rootView: PrompterWidget().foregroundStyle(.white).frame(width: 520, height: 180).background(.black))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 520, height: 180), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        p.play()
        p.jump(to: 5000)
        try await Task.sleep(for: .seconds(2))
        let c0 = clock(), from = p.position
        try await Task.sleep(for: .seconds(6))
        let cpu = Double(clock() - c0) / Double(CLOCKS_PER_SEC)
        print("leitura: \(p.words.count) palavras, \(p.blocks.count) trechos, \(p.position - from) lidas em 6 s, CPU \(cpu) s")
        #expect(p.position > from)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: JSONStore.directory.appendingPathComponent("prompter.png"))
        p.pause()
        window.close()
    }

    @Test(arguments: [2, 700]) @MainActor func readButtonStartsReading(_ frases: Int) async throws {
        let p = PrompterService.shared
        p.pause(); p.isEditing = true
        p.script = (1...frases).map { "Esta é a frase número \($0) do roteiro de teste, com algumas palavras a mais." }.joined(separator: " ")
        let host = NSHostingView(rootView: PrompterWidget().foregroundStyle(.white).frame(width: 520, height: 180))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 520, height: 180), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(0.5))
        let at = NSPoint(x: 490, y: 12)
        print("alvo do clique:", host.hitTest(at).map { "\(type(of: $0)) \($0.frame)" } ?? "nada")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = try #require(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(e)
        }
        try await Task.sleep(for: .seconds(0.3))
        #expect(!p.isEditing)
        p.pause(); window.close()
    }
}
