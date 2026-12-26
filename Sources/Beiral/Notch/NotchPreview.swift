import Foundation

/// O que mostrar no notch enquanto um ajuste muda. Sem isto o efeito não se vê: com a janela de Ajustes na frente
/// o notch está fechado.
enum NotchPreview: Equatable {
    /// O notch fechado, como estiver.
    case closed
    /// O notch fechado com algo nos lados (um exemplo, se não houver nada).
    case closedSides
    /// Uma área com medida própria.
    case area(Workspace)
    /// Qualquer área que use a largura geral.
    case generalWidth
    /// Aberto como estiver (altura, margem, vidro).
    case open

    /// A área a mostrar; `nil` é o notch fechado.
    func workspace(current: Workspace, isOpen: Bool, _ d: UserDefaults = .standard) -> Workspace? {
        switch self {
        case .closed, .closedSides: return nil
        case .area(let ws): return ws
        // O Calendário cresce com os eventos: não mostraria a altura escolhida.
        case .open: return isOpen && current != .calendar ? current : .nook
        case .generalWidth:
            func fits(_ ws: Workspace) -> Bool { ws != .nook && ws.widthCells == nil && ws.isAvailable(d) }
            if isOpen && fits(current) { return current }
            return [.capture, .agents, .messages].first(where: fits) ?? .widgets
        }
    }
}
