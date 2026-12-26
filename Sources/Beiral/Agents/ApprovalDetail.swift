import Foundation

/// Uma linha do que o agente quer fazer, já sem caracteres que escondam ou invertam o texto.
struct DetailLine: Equatable, Identifiable, Sendable {
    enum Kind: Sendable { case plain, header, add, remove, context }
    let id: Int
    let kind: Kind
    let text: String

    /// Como a linha vai para a área de transferência: com o sinal do diff.
    var copied: String {
        switch kind {
        case .add: "+ " + text
        case .remove: "- " + text
        case .context: "  " + text
        case .plain, .header: text
        }
    }
}

/// O pedido inteiro: o comando, o diff, o plano ou todos os argumentos. É o que se lê antes de "Permitir".
struct ApprovalDetail: Equatable, Sendable {
    var lines: [DetailLine] = []
    /// false = passou do limite e algo ficou de fora: não dá para permitir pelo notch.
    var complete = true
    /// O comando, para "Copiar comando" (nil nos outros pedidos, que copiam o texto da tela).
    var command: String?
    /// O resumo de uma linha já diz tudo (dá para decidir pelo cartão do notch fechado).
    var fitsSummary = true

    var text: String { command ?? lines.map(\.copied).joined(separator: "\n") }

    static let maxCharacters = 200_000
    static let maxLines = 4000
    /// Linha maior que isto é quebrada em pedaços: um Text gigante trava a interface.
    private static let chunk = 500

    private var size = 0

    mutating func add(_ kind: DetailLine.Kind, _ text: String) {
        guard complete else { return }
        for part in Self.split(text) {
            let clean = AgentText.flat(part.replacingOccurrences(of: "\t", with: "    "))
            var rest = Substring(clean)
            repeat {
                let piece = rest.prefix(Self.chunk)
                rest = rest.dropFirst(piece.count)
                size += piece.utf8.count
                if size > Self.maxCharacters || lines.count >= Self.maxLines {
                    complete = false
                    lines.append(DetailLine(id: lines.count, kind: .header, text: String(localized: "… the request goes on: check the terminal.")))
                    return
                }
                lines.append(DetailLine(id: lines.count, kind: kind, text: String(piece)))
            } while !rest.isEmpty
        }
    }

    private static func split(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    /// Monta a partir dos argumentos da ferramenta. Nenhum campo fica de fora: o que não é
    /// desenhado de um jeito próprio aparece como "chave=valor".
    static func make(tool: String, input: [String: Any], raw: String? = nil) -> ApprovalDetail {
        var d = ApprovalDetail()
        var rest = input
        func take(_ keys: String...) -> String? {
            for k in keys {
                if let s = rest[k] as? String { rest[k] = nil; return s }
            }
            return nil
        }
        func flag(_ k: String) -> Bool {
            if rest[k] as? Bool == true { rest[k] = nil; return true }
            return false
        }
        func path() -> String {
            take("file_path", "notebook_path", "path").map { ($0 as NSString).abbreviatingWithTildeInPath } ?? tool
        }

        switch tool {
        case "Bash", "bash", "shell", "local_shell", "exec_command":
            if flag("dangerouslyDisableSandbox") {
                d.add(.header, String(localized: "NO SANDBOX: the command runs outside the protected area."))
                d.fitsSummary = false
            }
            if let c = take("command", "cmd") {
                d.command = c
            } else if let parts = rest["command"] as? [String] {
                rest["command"] = nil
                d.command = parts.joined(separator: " ")
            }
            if let c = d.command { d.add(.plain, c) }
            if let why = take("description"), !why.isEmpty { d.add(.header, String(localized: "Description: \(why)")) }
            if rest.keys.contains(where: { !["timeout", "run_in_background"].contains($0) }) { d.fitsSummary = false }
            if rest["run_in_background"] as? Bool == false { rest["run_in_background"] = nil }

        case "Write", "create":
            d.fitsSummary = false
            d.add(.header, String(localized: "Writes the whole file: \(path())"))
            if let c = take("content", "file_text") { for l in split(c) { d.add(.add, l) } }

        case "Edit", "edit", "str_replace":
            d.fitsSummary = false
            let file = path()
            d.add(.header, flag("replace_all") ? String(localized: "\(file) (all occurrences)") : file)
            let old = take("old_string", "old_str"), new = take("new_string", "new_str")
            if old != nil || new != nil { d.diff(old ?? "", new ?? "") }
            if rest["replace_all"] as? Bool == false { rest["replace_all"] = nil }

        case "MultiEdit":
            d.fitsSummary = false
            let file = path()
            if let edits = rest["edits"] as? [[String: Any]] {
                rest["edits"] = nil
                for (i, e) in edits.enumerated() {
                    let all = e["replace_all"] as? Bool == true ? String(localized: " (all occurrences)") : ""
                    d.add(.header, String(localized: "\(file): part \(i + 1) of \(edits.count)\(all)"))
                    d.diff(e["old_string"] as? String ?? "", e["new_string"] as? String ?? "")
                    let extra = e.filter { !["old_string", "new_string", "replace_all"].contains($0.key) }
                    d.fields(extra)
                }
            } else {
                d.add(.header, file)
            }

        case "NotebookEdit":
            d.fitsSummary = false
            d.add(.header, path())
            if let c = take("new_source") { for l in split(c) { d.add(.add, l) } }

        case "apply_patch":
            d.fitsSummary = false
            var patch = take("command", "input", "patch")
            if patch == nil, let parts = rest["command"] as? [String] { rest["command"] = nil; patch = parts.joined(separator: "\n") }
            if let patch {
                d.command = nil
                for l in split(patch) {
                    if l.hasPrefix("***") || l.hasPrefix("@@") { d.add(.header, l) }
                    else if l.hasPrefix("+") { d.add(.add, String(l.dropFirst())) }
                    else if l.hasPrefix("-") { d.add(.remove, String(l.dropFirst())) }
                    else { d.add(.context, l.hasPrefix(" ") ? String(l.dropFirst()) : l) }
                }
            }

        case "ExitPlanMode":
            d.fitsSummary = false
            if let plan = take("plan") { d.add(.plain, plan) }
            // O caminho do arquivo do plano não é parte do que se aprova.
            rest["planFilePath"] = nil

        case "Task", "Agent":
            // O resumo mostra só a descrição; o que o subagente vai fazer está no prompt.
            d.fitsSummary = false
            if let why = take("description") { d.add(.header, why) }
            if let p = take("prompt") { d.add(.plain, p) }

        default:
            break
        }
        d.fields(rest)
        if d.lines.isEmpty, let raw, !raw.isEmpty { d.add(.plain, raw); d.fitsSummary = false }
        return d
    }

    private mutating func fields(_ values: [String: Any]) {
        for key in values.keys.sorted() {
            if let text = values[key] as? String {
                if text.contains("\n") { add(.header, "\(key):"); add(.plain, text) } else { add(.plain, "\(key)=\(text)") }
            } else {
                let json = try? JSONSerialization.data(withJSONObject: values[key]!,
                                                       options: [.fragmentsAllowed, .sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
                add(.plain, "\(key)=\(json.map { String(decoding: $0, as: UTF8.self) } ?? "?")")
            }
        }
    }

    /// Diff por linhas, com as que não mudam como contexto. Em trechos muito grandes, sai tudo e entra tudo.
    private mutating func diff(_ old: String, _ new: String) {
        let a = Self.split(old), b = Self.split(new)
        guard a.count + b.count <= 3000 else {
            for l in a { add(.remove, l) }
            for l in b { add(.add, l) }
            return
        }
        var removed = Set<Int>(), added = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { add(.remove, a[i]); i += 1 }
            else if j < b.count, added.contains(j) { add(.add, b[j]); j += 1 }
            else if i < a.count, j < b.count { add(.context, a[i]); i += 1; j += 1 }
            else { break }
        }
    }
}

/// Uma pergunta do `AskUserQuestion` do Claude Code.
struct AgentQuestion: Equatable, Sendable, Identifiable {
    struct Option: Equatable, Sendable, Identifiable {
        let label: String
        let detail: String
        var id: String { label }
    }
    /// O texto original: é a chave da resposta.
    let question: String
    let header: String
    let options: [Option]
    let multiSelect: Bool
    var id: String { question }

    /// nil quando o formato não é o documentado: aí a pergunta fica para o terminal.
    static func parse(_ input: [String: Any]) -> [AgentQuestion]? {
        guard let list = input["questions"] as? [[String: Any]], !list.isEmpty else { return nil }
        let parsed = list.compactMap { q -> AgentQuestion? in
            guard let text = q["question"] as? String, !text.isEmpty, let raw = q["options"] as? [[String: Any]] else { return nil }
            let options = raw.compactMap { o in
                (o["label"] as? String).map { Option(label: $0, detail: o["description"] as? String ?? "") }
            }
            guard !options.isEmpty, options.count == raw.count, Set(options.map(\.label)).count == options.count else { return nil }
            return AgentQuestion(question: text, header: q["header"] as? String ?? "", options: options,
                                 multiSelect: q["multiSelect"] as? Bool ?? false)
        }
        // Duas perguntas iguais dividiriam a mesma resposta.
        guard parsed.count == list.count, Set(parsed.map(\.question)).count == parsed.count else { return nil }
        return parsed
    }

    /// O valor mandado de volta: as escolhas na ordem das opções (várias, separadas por vírgula) e o texto livre.
    func answer(chosen: Set<String>, other: String) -> String? {
        let free = other.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = options.map(\.label).filter(chosen.contains)
        if !free.isEmpty { parts = multiSelect ? parts + [free] : [free] }
        return parts.isEmpty ? nil : parts.joined(separator: ",")
    }
}
