import Foundation

/// Modelo, tokens e contexto de uma sessão, lidos do registro que o próprio agente grava.
struct SessionStats: Equatable, Sendable, Codable {
    var model: String?
    /// Soma da sessão (entrada, cache e saída). Subagentes têm registro próprio e não entram.
    var tokens = 0
    var cost = 0.0
    /// Quanto da janela a última chamada ocupou.
    var context = 0
    var window = 0
    /// Tokens por segundo da última resposta medida; nil sem horários no registro.
    var speed: Double?

    /// Resposta curta é quase só a espera pelo primeiro token; abaixo disso o número não diz nada.
    static let speedTokens = 50

    static func speed(output: Int, from start: Date?, to end: Date?) -> Double? {
        guard output >= speedTokens, let start, let end else { return nil }
        let seconds = end.timeIntervalSince(start)
        return seconds >= 0.5 ? Double(output) / seconds : nil
    }

    var contextFraction: Double? { window > 0 && context > 0 ? min(Double(context) / Double(window), 1) : nil }

    /// Janela do modelo do Claude quando o registro não diz: Fable, Sonnet 5 em diante, Haiku 5.5 e Opus 4.7
    /// em diante têm 1 milhão; os anteriores, 200 mil (code.claude.com/docs/en/model-config). O registro não traz
    /// o sufixo `[1m]`: passando de 200 mil, só pode ser a janela grande.
    static func claudeWindow(_ model: String, context: Int) -> Int {
        let m = model.lowercased()
        // "claude-opus-4-8" → (4, 8); "claude-sonnet-4-20250514" → (4, 0): a data não é versão.
        let numbers = m.split(separator: "-").compactMap { $0.count < 6 ? Int($0) : nil }
        let version = (numbers.first ?? 0) * 10 + (numbers.count > 1 ? numbers[1] : 0)
        let big = m.contains("fable") || m.contains("mythos") || (m.contains("sonnet") && version >= 50)
            || (m.contains("haiku") && version >= 55) || (m.contains("opus") && version >= 47)
        return big || context > 200_000 ? 1_000_000 : 200_000
    }

    /// Nome curto para a lista: "claude-opus-5-6" → "Opus 5.6", "claude-haiku-4-5-20251001" → "Haiku 4.5".
    static func shortModel(_ model: String) -> String {
        guard model.lowercased().hasPrefix("claude-") else { return model }
        let parts = model.dropFirst(7).split(separator: "-").map(String.init)
        let numbers = parts.filter { Int($0) != nil && $0.count < 6 }
        let names = parts.filter { Int($0) == nil }.map { $0.capitalized }
        return (names + [numbers.joined(separator: ".")]).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// Lê um registro de sessão aos poucos: a cada chamada, só as linhas que chegaram desde a anterior.
struct TranscriptReader: Sendable {
    let kind: AgentKind
    let path: String
    private(set) var stats = SessionStats()
    private var offset: UInt64 = 0
    private var seen = Set<String>()
    /// Para a velocidade: a última linha vista e a resposta que está sendo medida.
    private var lastAt: Date?
    private var response: (id: String, start: Date?)?
    /// Codex: a resposta vai do que o modelo recebeu até o último item que ele escreveu.
    private var outStart: Date?
    private var outEnd: Date?

    init(kind: AgentKind, path: String) { self.kind = kind; self.path = path }

    /// Só o Claude Code e o Codex registram tokens num formato que sabemos ler.
    static func supports(_ kind: AgentKind, path: String) -> Bool {
        AgentKind.withUsage.contains(kind) && path.hasSuffix(".jsonl")
    }

    mutating func read() -> SessionStats {
        guard let handle = FileHandle(forReadingAtPath: path) else { return stats }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        // Arquivo menor que antes é outro arquivo: recomeça.
        if size < offset { self = TranscriptReader(kind: kind, path: path) }
        guard size > offset, (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.readToEnd() else { return stats }
        // A última linha pode estar pela metade: fica para a próxima.
        guard let end = data.lastIndex(of: 10) else { return stats }
        offset += UInt64(end - data.startIndex + 1)
        let marker = Data((kind == .claude ? "\"usage\":{" : "\"token_count\"").utf8)
        // Além dos tokens, as linhas que marcam o tempo (e o modelo, no Codex).
        let extra = (kind == .claude ? ["\"type\":\"user\""] : ["\"turn_context\"", "\"response_item\"", "\"task_started\""])
            .map { Data($0.utf8) }
        for line in data[data.startIndex..<end].split(separator: 10) {
            guard line.range(of: marker) != nil || extra.contains(where: { line.range(of: $0) != nil }),
                  let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if kind == .claude { claude(o) } else { codex(o) }
        }
        return stats
    }

    private static func time(_ o: [String: Any]) -> Date? {
        (o["timestamp"] as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
    }

    private mutating func claude(_ o: [String: Any]) {
        if o["type"] as? String == "user" {
            if o["isSidechain"] as? Bool != true { lastAt = Self.time(o) ?? lastAt }
            return
        }
        guard let m = o["message"] as? [String: Any], let u = m["usage"] as? [String: Any] else { return }
        func n(_ d: [String: Any], _ k: String) -> Int { d[k] as? Int ?? 0 }
        let input = n(u, "input_tokens"), output = n(u, "output_tokens")
        let read = n(u, "cache_read_input_tokens"), write = n(u, "cache_creation_input_tokens")
        // Mensagem sintética (erro, interrupção): sem tokens e sem modelo de verdade.
        guard input + output + read + write > 0 else { return }
        let side = o["isSidechain"] as? Bool == true
        if !side {
            if let model = m["model"] as? String { stats.model = model }
            stats.context = input + read + write + output
            stats.window = SessionStats.claudeWindow(stats.model ?? "", context: stats.context)
            // A mesma resposta vem em várias linhas: o começo é o da primeira, o fim o da última.
            if let id = m["id"] as? String, let now = Self.time(o) {
                if response?.id != id { response = (id, lastAt) }
                if let s = SessionStats.speed(output: output, from: response?.start, to: now) { stats.speed = s }
                lastAt = now
            }
        }
        // O streaming repete a mesma mensagem: conta cada uma só uma vez.
        if let id = m["id"] as? String, !seen.insert(id + (o["requestId"] as? String ?? "")).inserted { return }
        let p = UsageScanner.price(model: m["model"] as? String ?? "claude")
        let w1h = min((u["cache_creation"] as? [String: Any]).map { n($0, "ephemeral_1h_input_tokens") } ?? 0, write)
        stats.tokens += input + output + read + write
        stats.cost += (Double(input) * p.input + Double(output) * p.output + Double(read) * p.cacheRead
            + Double(write - w1h) * p.cacheWrite + Double(w1h) * p.cacheWrite1h) / 1_000_000
    }

    private mutating func codex(_ o: [String: Any]) {
        guard let p = o["payload"] as? [String: Any] else { return }
        if o["type"] as? String == "turn_context", let model = p["model"] as? String { stats.model = model; return }
        let item = p["type"] as? String ?? ""
        if item == "task_started" { lastAt = Self.time(o); outStart = nil; outEnd = nil; return }
        if o["type"] as? String == "response_item" {
            if item.hasSuffix("_output") || (item == "message" && p["role"] as? String == "user") {
                lastAt = Self.time(o) ?? lastAt
            } else if item == "reasoning" || item.hasSuffix("_call") || (item == "message" && p["role"] as? String == "assistant") {
                if outStart == nil { outStart = lastAt }
                outEnd = Self.time(o)
            }
            return
        }
        guard let info = p["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any] else { return }
        let input = total["input_tokens"] as? Int ?? 0, output = total["output_tokens"] as? Int ?? 0
        let cached = total["cached_input_tokens"] as? Int ?? 0
        let price = UsageScanner.price(model: "gpt")
        // Os totais do Codex já são cumulativos.
        stats.tokens = input + output
        stats.cost = (Double(max(input - cached, 0)) * price.input + Double(cached) * price.cacheRead + Double(output) * price.output) / 1_000_000
        if let last = info["last_token_usage"] as? [String: Any] {
            stats.context = (last["input_tokens"] as? Int ?? 0) + (last["output_tokens"] as? Int ?? 0)
            if let s = SessionStats.speed(output: last["output_tokens"] as? Int ?? 0, from: outStart, to: outEnd) { stats.speed = s }
            outStart = nil; outEnd = nil
        }
        if let window = info["model_context_window"] as? Int { stats.window = window }
    }
}

/// Os leitores das sessões, numa fila própria: o primeiro passe de um registro grande não pode travar o notch.
final class TranscriptReaders: @unchecked Sendable {
    static let shared = TranscriptReaders()
    private let queue = DispatchQueue(label: "beiral.transcripts", qos: .utility)
    /// Só tocado na fila.
    private var readers: [String: TranscriptReader] = [:]

    func read(key: String, kind: AgentKind, path: String, done: @escaping @Sendable @MainActor (SessionStats) -> Void) {
        queue.async { [self] in
            var reader = readers[key].flatMap { $0.path == path ? $0 : nil } ?? TranscriptReader(kind: kind, path: path)
            let stats = reader.read()
            readers[key] = reader
            DispatchQueue.main.async { MainActor.assumeIsolated { done(stats) } }
        }
    }

    func forget(_ key: String) { queue.async { [self] in readers[key] = nil } }
}
