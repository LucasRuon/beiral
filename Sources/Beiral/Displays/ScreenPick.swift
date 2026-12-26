import Foundation

/// Escolha de tela por posição do mouse, para várias telas.
enum ScreenPick {
    /// Índice da tela onde está o ponto. A borda de cima conta (o mouse no topo tem `y == maxY`); um ponto fora
    /// de todas vai para a mais próxima.
    static func index(of p: CGPoint, in frames: [CGRect]) -> Int? {
        func distance(_ r: CGRect) -> CGFloat {
            hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
        }
        if let i = frames.firstIndex(where: { $0.contains(p) }) { return i }
        return frames.indices.min { distance(frames[$0]) < distance(frames[$1]) }
    }
}
