import AppKit

/// Deslize de dois dedos, na direção em que os dedos andaram (independe de "rolagem natural").
enum Swipe: Equatable { case up, down, left, right }

/// Junta os eventos de rolagem de um gesto e dispara uma vez só, no eixo que predominou.
struct SwipeRecognizer {
    static let threshold: CGFloat = 50
    /// Pausa que separa um gesto do próximo quando os eventos não trazem fase.
    static let pause: TimeInterval = 0.25

    private var x: CGFloat = 0, y: CGFloat = 0
    private var fired = false
    private var last: TimeInterval = 0

    /// `inverted`: rolagem natural ligada (`NSEvent.isDirectionInvertedFromDevice`).
    mutating func feed(dx: CGFloat, dy: CGFloat, inverted: Bool, began: Bool, ended: Bool, momentum: Bool, at time: TimeInterval) -> Swipe? {
        // A inércia não conta: o gesto já disparou ou desistiu quando os dedos saíram.
        guard !momentum else { return nil }
        if began || time - last > Self.pause { x = 0; y = 0; fired = false }
        last = time
        x += inverted ? dx : -dx
        y += inverted ? dy : -dy
        defer { if ended { x = 0; y = 0; fired = false } }
        guard !fired, max(abs(x), abs(y)) >= Self.threshold else { return nil }
        fired = true
        // `y` positivo = dedos para baixo; `x` positivo = dedos para a direita.
        return abs(x) > abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .down : .up)
    }
}

/// O que um deslize faz, conforme o estado do notch.
enum SwipeAction: Equatable {
    case open, close, dismiss, restore, next, previous, dismissMessage

    struct Context {
        var isOpen: Bool
        var vertical = true
        var horizontal = true
        var invert = false
        /// Há algo dispensado esperando para voltar.
        var hasDismissed = false
        /// Há uma mensagem no notch fechado: o deslize para os lados a fecha, em vez de trocar de faixa.
        var message = false
    }

    static func resolve(_ swipe: Swipe, _ c: Context) -> SwipeAction? {
        switch swipe {
        case .up, .down:
            guard c.vertical else { return nil }
            // Com atraso zero o notch já abriu sob o mouse quando o dedo desce: ainda assim traz de volta.
            if c.isOpen { return swipe == .up ? .close : (c.hasDismissed ? .restore : nil) }
            if swipe == .up { return .dismiss }
            return c.hasDismissed ? .restore : .open
        case .left, .right:
            // Aberto, quem troca de faixa é o próprio player, só com o mouse sobre ele.
            guard !c.isOpen else { return nil }
            if c.message { return .dismissMessage }
            guard c.horizontal else { return nil }
            return track(swipe, invert: c.invert)
        }
    }

    /// Dedos para a esquerda avançam, como quem empurra a faixa atual para fora; a opção troca os lados.
    static func track(_ swipe: Swipe, invert: Bool) -> SwipeAction? {
        guard swipe == .left || swipe == .right else { return nil }
        return (swipe == .left) != invert ? .next : .previous
    }
}

/// Onde o mouse está no notch fechado: no meio (o recorte) ou numa das abas, que mostram informação sem abrir.
enum ClosedZone: Equatable {
    case leading, trailing, center, card

    /// `notch` é a largura do recorte; `strip`, a altura da faixa de cima (abaixo dela fica o cartão).
    static func at(_ p: CGPoint, midX: CGFloat, top: CGFloat, notch: CGFloat, strip: CGFloat) -> ClosedZone {
        if p.y < top - strip { return .card }
        if p.x < midX - notch / 2 { return .leading }
        if p.x > midX + notch / 2 { return .trailing }
        return .center
    }
}
