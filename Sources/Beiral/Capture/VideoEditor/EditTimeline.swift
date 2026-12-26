import Foundation

/// Um trecho da linha do tempo. Os tempos são sempre os do vídeo original.
struct TimelinePiece: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var removed = false

    var duration: Double { end - start }
}

/// Aparar, dividir, remover e devolver trechos. Nada aqui mexe no arquivo. Portado do Printou.
struct EditTimeline: Equatable {
    /// O menor pedaço que uma divisão ou o aparo deixam.
    static let minimumPiece = 0.15

    private(set) var pieces: [TimelinePiece]
    private(set) var trimStart = 0.0
    private(set) var trimEnd: Double

    init(duration: Double) {
        let duration = max(0.1, duration)
        pieces = [TimelinePiece(start: 0, end: duration)]
        trimEnd = duration
    }

    var duration: Double { pieces.last?.end ?? 0 }
    var isTrimmed: Bool { trimStart > 0.001 || trimEnd < duration - 0.001 }
    var hasEdits: Bool { isTrimmed || pieces.count > 1 || pieces.contains { $0.removed } }

    func piece(at t: Double) -> TimelinePiece? {
        pieces.first { t >= $0.start && t < $0.end } ?? (t >= duration ? pieces.last : nil)
    }

    func piece(id: UUID?) -> TimelinePiece? { pieces.first { $0.id == id } }

    /// Divide em `t`; devolve o pedaço da direita, ou `nil` perto demais de uma ponta.
    @discardableResult
    mutating func split(at t: Double) -> UUID? {
        guard let i = pieces.firstIndex(where: { t > $0.start + Self.minimumPiece && t < $0.end - Self.minimumPiece }) else { return nil }
        let left = pieces[i]
        let right = TimelinePiece(start: t, end: left.end, removed: left.removed)
        pieces[i].end = t
        pieces.insert(right, at: i + 1)
        return right.id
    }

    mutating func toggleRemoved(id: UUID) {
        guard let i = pieces.firstIndex(where: { $0.id == id }) else { return }
        pieces[i].removed.toggle()
    }

    mutating func trim(start: Double) { trimStart = min(max(0, start), trimEnd - Self.minimumPiece) }
    mutating func trim(end: Double) { trimEnd = max(min(duration, end), trimStart + Self.minimumPiece) }

    /// Volta ao vídeo inteiro.
    mutating func reset() {
        // O primeiro trecho mantém a identidade: desfazer tudo volta a ser igual ao que se abriu.
        var first = pieces[0]
        first.end = duration
        first.removed = false
        pieces = [first]
        trimStart = 0
        trimEnd = first.end
    }

    /// O que fica no vídeo final, com os vizinhos juntos.
    var keptRanges: [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for p in pieces where !p.removed {
            let lo = max(p.start, trimStart), hi = min(p.end, trimEnd)
            guard hi - lo > 0.001 else { continue }
            if let last = result.last, abs(last.upperBound - lo) < 0.001 {
                result[result.count - 1] = last.lowerBound...hi
            } else {
                result.append(lo...hi)
            }
        }
        return result
    }

    var finalDuration: Double { keptRanges.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    /// Para a prévia: se `t` está fora do que fica, para onde pular; `nil` se `t` fica.
    /// Depois do último trecho, devolve a duração inteira.
    func skipTarget(from t: Double) -> Double? {
        let kept = keptRanges
        // O tocador devolve tempos arredondados ao quadro: um fio antes da borda já é o trecho.
        if kept.contains(where: { t >= $0.lowerBound - 0.02 && t < $0.upperBound }) { return nil }
        return kept.first { $0.lowerBound > t }?.lowerBound ?? duration
    }
}
