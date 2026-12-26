import AppKit
import Speech
import SwiftUI

/// Um roteiro do Prompter. Sem nome, vale a primeira linha do texto.
struct PrompterScript: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var text = ""

    var title: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { return n }
        let first = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard let first else { return "Sem título" }
        return first.count > 40 ? first.prefix(40).trimmingCharacters(in: .whitespaces) + "…" : first
    }
}

/// A lista de roteiros e o que está carregado. Há sempre pelo menos um.
struct PrompterLibrary: Equatable {
    private(set) var scripts: [PrompterScript]
    private(set) var selected: UUID

    /// `legacy` é o roteiro único de antes: sem lista gravada, ele vira o primeiro dela.
    init(scripts: [PrompterScript]?, selected: UUID?, legacy: String = "") {
        var list = scripts ?? []
        if list.isEmpty { list = [PrompterScript(text: legacy)] }
        self.scripts = list
        self.selected = list.first { $0.id == selected }?.id ?? list[0].id
    }

    private var index: Int { scripts.firstIndex { $0.id == selected } ?? 0 }
    var current: PrompterScript { scripts[index] }
    var text: String {
        get { current.text }
        set { scripts[index].text = newValue }
    }

    mutating func select(_ id: UUID) {
        if scripts.contains(where: { $0.id == id }) { selected = id }
    }

    /// Cria (e carrega) um roteiro; se o carregado ainda está em branco, usa ele.
    @discardableResult
    mutating func add() -> UUID {
        if current.name.isEmpty && current.text.isEmpty { return current.id }
        let new = PrompterScript()
        scripts.append(new)
        selected = new.id
        return new.id
    }

    mutating func update(_ id: UUID, name: String? = nil, text: String? = nil) {
        guard let i = scripts.firstIndex(where: { $0.id == id }) else { return }
        if let name { scripts[i].name = name }
        if let text { scripts[i].text = text }
    }

    mutating func delete(_ id: UUID) {
        guard let i = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts.remove(at: i)
        if scripts.isEmpty { scripts = [PrompterScript()] }
        if selected == id { selected = scripts[min(i, scripts.count - 1)].id }
    }

    mutating func move(from source: IndexSet, to destination: Int) {
        scripts.move(fromOffsets: source, toOffset: destination)
    }
}

/// Os atalhos de teclado do Prompter, válidos com o notch ou a janela dele com o teclado.
enum PrompterKey: Equatable {
    case toggle, restart, slower, faster, up, down
    case size(Int)

    static func from(keyCode: UInt16, characters: String?, flags: NSEvent.ModifierFlags) -> PrompterKey? {
        let m = flags.intersection([.command, .control, .option, .shift])
        if m == .command {
            switch characters?.lowercased() {
            case "p": return .toggle
            case "r": return .restart
            case "1": return .size(1)
            case "2": return .size(2)
            case "3": return .size(3)
            default: return nil
            }
        }
        if m == .shift {
            switch keyCode {
            case 123: return .slower
            case 124: return .faster
            case 126: return .up
            case 125: return .down
            default: return nil
            }
        }
        return nil
    }

    static let help: [(keys: String, what: String)] = [
        ("⌘P", "Iniciar ou pausar"), ("⌘R", "Voltar ao início"),
        ("⇧← ⇧→", "Mais lento e mais rápido"), ("⇧↑ ⇧↓", "Voltar e avançar o texto"),
        ("⌘1 ⌘2 ⌘3", "Tamanho do texto"), ("⌘L", "Bloquear o notch aberto"),
    ]
}

/// Idiomas do modo Voz: só os que o Mac reconhece sem enviar o áudio para fora.
enum PrompterLanguages {
    struct Language: Identifiable, Hashable { let id: String; let name: String }

    /// Sem espaço entre as palavras, o roteiro não dá para acompanhar palavra a palavra.
    private static let unspaced: Set<String> = ["ja", "zh", "yue", "th"]

    static func canFollow(_ identifier: String) -> Bool {
        !unspaced.contains(String(identifier.prefix { $0 != "-" && $0 != "_" }))
    }

    static func name(_ identifier: String) -> String {
        Locale(identifier: "pt_BR").localizedString(forIdentifier: identifier) ?? identifier
    }

    /// Perguntar idioma por idioma demora: fora da thread principal.
    static func onDevice() async -> [Language] {
        await Task.detached(priority: .userInitiated) {
            SFSpeechRecognizer.supportedLocales()
                .map { $0.identifier(.bcp47) }
                .filter { canFollow($0) && SFSpeechRecognizer(locale: Locale(identifier: $0))?.supportsOnDeviceRecognition == true }
                .map { Language(id: $0, name: name($0)) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value
    }
}

/// Janela "Roteiros": escrever, organizar e escolher o que o Prompter lê.
struct PrompterScriptsView: View {
    @ObservedObject private var p = PrompterService.shared
    @State private var editing: UUID?
    @State private var query = ""
    @State private var deleting: UUID?

    private var shown: [PrompterScript] {
        p.library.scripts.filter { query.isEmpty || TextSearch.matches($0.name + "\n" + $0.text, query) }
    }
    private var current: PrompterScript {
        p.library.scripts.first { $0.id == editing } ?? p.library.current
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            editor
        }
        .onAppear { editing = p.library.selected }
        .alert("Excluir este roteiro?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Excluir", role: .destructive) {
                if let deleting { p.deleteScript(deleting); editing = p.library.selected }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Ele não vai para o lixo: some de vez.")
        }
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                SearchField(prompt: "Buscar roteiros", text: $query)
                Button { query = ""; editing = p.newScript() } label: { Image(systemName: "square.and.pencil") }
                    .help("Novo roteiro (⌘N)")
                    .keyboardShortcut("n")
            }
            .padding([.horizontal, .top], 10)
            List(selection: Binding(get: { current.id }, set: { if let id = $0 { editing = id } })) {
                ForEach(shown) { script in
                    HStack(spacing: 6) {
                        Text(script.title).lineLimit(1)
                        Spacer(minLength: 0)
                        if script.id == p.library.selected {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).help("Carregado no Prompter")
                        }
                    }
                    .tag(script.id)
                    .contextMenu {
                        Button("Usar no Prompter") { p.selectScript(script.id) }
                        Button("Excluir…", role: .destructive) { deleting = script.id }
                    }
                }
                // Com a busca, a posição na lista não é a posição de verdade.
                .onMove(perform: query.isEmpty ? { p.moveScripts(from: $0, to: $1) } : nil)
            }
        }
    }

    private var editor: some View {
        let id = current.id
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Nome (opcional)", text: Binding(get: { current.name }, set: { p.updateScript(id, name: $0) }))
                .textFieldStyle(.roundedBorder)
            TextEditor(text: Binding(get: { current.text }, set: { p.updateScript(id, text: $0) }))
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                // Sem isto o desfazer de um roteiro passaria para o outro.
                .id(id)
            HStack {
                Text("\(PrompterService.tokenize(current.text).count) palavras")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Excluir…", role: .destructive) { deleting = id }
                Button(id == p.library.selected ? "Carregado no Prompter" : "Usar no Prompter") { p.selectScript(id) }
                    .buttonStyle(.borderedProminent)
                    .disabled(id == p.library.selected)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
