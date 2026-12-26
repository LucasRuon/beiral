import AppKit
import Foundation
import Testing
@testable import Beiral

struct PrompterLibraryTests {
    @Test func oldScriptBecomesFirst() {
        let lib = PrompterLibrary(scripts: nil, selected: nil, legacy: "texto antigo")
        #expect(lib.scripts.map(\.text) == ["texto antigo"])
        #expect(lib.text == "texto antigo")
    }

    @Test func savedListWinsAndSelectionIsRestored() {
        let a = PrompterScript(text: "a"), b = PrompterScript(text: "b")
        #expect(PrompterLibrary(scripts: [a, b], selected: b.id, legacy: "a").text == "b")
        #expect(PrompterLibrary(scripts: [a, b], selected: UUID()).text == "a")
    }

    @Test func fileFromPreviousVersionStillDecodes() throws {
        let old = Data(#"{"script":"olá","wpm":150,"fontSize":22}"#.utf8)
        let saved = try JSONDecoder().decode(PrompterService.Saved.self, from: old)
        #expect(saved.script == "olá")
        #expect(saved.scripts == nil)
    }

    @Test func addReusesBlankAndDeleteAlwaysLeavesOne() {
        var lib = PrompterLibrary(scripts: nil, selected: nil)
        let first = lib.selected
        #expect(lib.add() == first)
        lib.text = "um"
        let second = lib.add()
        #expect(second != first && lib.selected == second && lib.scripts.count == 2)
        lib.delete(second)
        #expect(lib.selected == first && lib.scripts.count == 1)
        lib.delete(first)
        #expect(lib.scripts.count == 1 && lib.text.isEmpty)
    }

    @Test func titleComesFromNameOrFirstLine() {
        #expect(PrompterScript(name: " Abertura ", text: "x").title == "Abertura")
        #expect(PrompterScript(text: "\n  Olá a todos  \nresto").title == "Olá a todos")
        #expect(PrompterScript().title == "Sem título")
        #expect(PrompterScript(text: String(repeating: "a", count: 60)).title.count == 41)
    }

    @Test func keys() {
        func key(_ code: UInt16, _ c: String?, _ f: NSEvent.ModifierFlags) -> PrompterKey? {
            PrompterKey.from(keyCode: code, characters: c, flags: f)
        }
        #expect(key(35, "p", .command) == .toggle)
        #expect(key(15, "r", .command) == .restart)
        #expect(key(19, "2", .command) == .size(2))
        #expect(key(123, nil, [.shift, .function, .numericPad]) == .slower)
        #expect(key(125, nil, .shift) == .down)
        #expect(key(35, "p", []) == nil)
        #expect(key(35, "p", [.command, .shift]) == nil)
    }

    @Test func languagesWithoutSpacesAreLeftOut() {
        #expect(PrompterLanguages.canFollow("pt-BR"))
        #expect(!PrompterLanguages.canFollow("ja-JP"))
        #expect(!PrompterLanguages.canFollow("zh_CN"))
    }
}

struct Phase35OptionTests {
    @Test func terminalFolder() {
        let dir = TempDir()
        dir.write("arquivo", "x")
        #expect(TerminalFolder.resolve("", home: dir.url.path) == dir.url.path)
        #expect(TerminalFolder.resolve("~", home: "/casa") == "/casa")
        #expect(TerminalFolder.resolve(dir.url.path, home: "/casa") == dir.url.path)
        #expect(TerminalFolder.resolve(dir.path("arquivo"), home: "/casa") == "/casa")
        #expect(TerminalFolder.resolve("/nao/existe", home: "/casa") == "/casa")
    }

    @Test func pulseMetricsKeepFixedOrder() {
        #expect(PulseMetric.chosen(nil) == PulseMetric.defaults)
        #expect(PulseMetric.chosen([]) == PulseMetric.defaults)
        #expect(PulseMetric.chosen(["battery", "gpu", "nada"]) == [.gpu, .battery])
    }

    @Test func mirrorCameraFallsBack() {
        #expect(MirrorSession.pick(chosen: "b", available: ["a", "b"], standard: "a") == "b")
        #expect(MirrorSession.pick(chosen: "sumiu", available: ["a"], standard: "a") == "a")
        #expect(MirrorSession.pick(chosen: "", available: ["x"], standard: nil) == "x")
        #expect(MirrorSession.pick(chosen: "", available: [], standard: nil) == nil)
    }

    @Test func actionsShiftWithinBounds() {
        let a = QuickAction(name: "a", kind: .open, command: "a"), b = QuickAction(name: "b", kind: .open, command: "b")
        #expect(QuickActionStore.shifted([a, b], b.id, by: -1) == [b, a])
        #expect(QuickActionStore.shifted([a, b], a.id, by: -1) == [a, b])
        #expect(QuickActionStore.shifted([a, b], b.id, by: 1) == [a, b])
    }

    @Test @MainActor func scriptEditorKeepsPlainPunctuation() {
        let view = NSTextView()
        ScriptEditor.configure(view)
        #expect(!view.isAutomaticQuoteSubstitutionEnabled && !view.isAutomaticDashSubstitutionEnabled)
        #expect(!view.isAutomaticTextReplacementEnabled)
    }

    @Test func blankCommandDoesNotRun() {
        #expect(QuickActionStore.isBlank("  \n"))
        #expect(!QuickActionStore.isBlank("ls"))
    }

    @Test func terminalShortcutDoesNotCollide() {
        let all = ShortcutAction.allCases.map(\.standard)
        #expect(Set(all).count == all.count)
    }

    @Test func terminalEntersMenuOnlyWithWidgetOn() {
        let name = testSuiteName()
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        d.set(true, forKey: Pref.terminalInMenu)
        d.set(false, forKey: WidgetKind.terminal.prefKey)
        #expect(!TerminalMenu.isOn(d))
        d.set(true, forKey: WidgetKind.terminal.prefKey)
        #expect(TerminalMenu.isOn(d))
    }
}
