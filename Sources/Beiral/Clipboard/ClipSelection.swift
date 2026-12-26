import Foundation

/// A seleção múltipla da prateleira, na ordem em que os itens vão ser colados (portada da Prancheta).
/// Vazia quer dizer "só o cartão marcado": um item sozinho não é seleção múltipla.
struct ClipSelection: Equatable {
    private(set) var ids: [UUID] = []
    private var anchor: UUID?

    var isActive: Bool { !ids.isEmpty }
    /// Posição na ordem de colar (1, 2, 3…).
    func number(of id: UUID) -> Int? { ids.firstIndex(of: id).map { $0 + 1 } }

    /// ⌘ clique: põe ou tira. `current` é o cartão marcado, que começa a seleção.
    /// Devolve o item que sobrou quando a seleção se desfaz, para ele ficar marcado.
    @discardableResult
    mutating func toggle(_ id: UUID, current: UUID?) -> UUID? {
        var list = ids
        if list.isEmpty, let current { list = [current] }
        if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
        anchor = id
        set(list)
        return list.count == 1 ? list[0] : nil
    }

    /// ⇧ clique e ⇧ setas: do ponto de partida até `id`, na ordem em que o gesto andou.
    mutating func extend(to id: UUID, in visible: [UUID], current: UUID?) {
        guard let start = anchor.flatMap({ visible.contains($0) ? $0 : nil }) ?? current,
              let from = visible.firstIndex(of: start), let to = visible.firstIndex(of: id) else { return }
        set(from <= to ? Array(visible[from...to]) : visible[to...from].reversed())
        anchor = start
    }

    mutating func all(_ visible: [UUID]) {
        anchor = visible.first
        set(visible)
    }

    /// Cartões que saíram da tela (busca, exclusão) saem da seleção.
    mutating func keep(_ visible: [UUID]) {
        let on = Set(visible)
        set(ids.filter(on.contains))
    }

    mutating func clear() { (ids, anchor) = ([], nil) }

    private mutating func set(_ list: [UUID]) { ids = list.count > 1 ? list : [] }
}
