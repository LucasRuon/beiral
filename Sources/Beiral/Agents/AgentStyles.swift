import AppKit
import SwiftUI

/// Quanto o cartão de conclusão fica aberto.
enum DoneCardTime: Int, CaseIterable, Identifiable {
    case short = 3, medium = 6, long = 10
    var id: Int { rawValue }
    var title: String { "\(rawValue) s" }

    /// Esperando a sua resposta, o cartão leva a algum lugar: não some antes de 12 s.
    static func seconds(_ saved: Int, waitingReply: Bool) -> TimeInterval {
        let chosen = TimeInterval((DoneCardTime(rawValue: saved) ?? .short).rawValue)
        return waitingReply ? max(chosen, 12) : chosen
    }
}

/// O ícone animado enquanto um agente trabalha.
enum ThinkingIcon: String, CaseIterable, Identifiable {
    case orbits, globe, ring
    var id: String { rawValue }
    var title: String {
        switch self {
        case .orbits: String(localized: "Orbits")
        case .globe: String(localized: "Globe")
        case .ring: String(localized: "Ring")
        }
    }
}

/// A barra animada da sessão que está trabalhando.
enum TaskEffect: String, CaseIterable, Identifiable {
    case dots, wave, trails
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dots: String(localized: "Dots")
        case .wave: String(localized: "Wave")
        case .trails: String(localized: "Trails")
        }
    }
}

/// Ícone de "pensando" no estilo escolhido.
struct ThinkingIndicator: View {
    var color: Color = .white
    var size: CGFloat = 14
    var lineWidth: CGFloat = 1.8
    /// `nil` segue os Ajustes; a prévia passa o estilo dela.
    var style: ThinkingIcon?
    @AppStorage(Pref.agentThinkingIcon) private var saved = ThinkingIcon.orbits.rawValue

    var body: some View {
        switch style ?? ThinkingIcon(rawValue: saved) ?? .orbits {
        case .ring: Spinner(color: color, size: size, lineWidth: lineWidth)
        case .orbits: LayerAnimation(color: NSColor(color), build: AgentLayers.orbits).frame(width: size, height: size)
        case .globe: LayerAnimation(color: NSColor(color), build: AgentLayers.globe).frame(width: size, height: size)
        }
    }
}

struct TaskEffectBar: View {
    var color: Color
    var style: TaskEffect?
    @AppStorage(Pref.agentTaskEffect) private var saved = TaskEffect.dots.rawValue

    var body: some View {
        let effect = style ?? TaskEffect(rawValue: saved) ?? .dots
        LayerAnimation(color: NSColor(color), build: AgentLayers.build(effect))
            .id(effect)
            .frame(height: 8)
            .accessibilityHidden(true)
    }
}

/// Animações em Core Animation: rodam fora do app, sem gastar CPU com o notch fechado à vista.
struct LayerAnimation: NSViewRepresentable {
    /// Desenha as camadas em `root`; `moving` é falso com "Reduzir movimento".
    typealias Build = (_ root: CALayer, _ color: CGColor, _ moving: Bool) -> Void
    var color: NSColor
    var build: Build
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> Host { Host() }

    func updateNSView(_ view: Host, context: Context) {
        view.configure(color: color, moving: !reduceMotion, build: build)
    }

    final class Host: NSView {
        private var color = NSColor.white
        private var moving = true
        private var build: Build?
        private var built: (size: CGSize, color: NSColor, moving: Bool)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            // O traço do arco passa um pouco da caixa; a barra recorta o que corre para fora.
            layer?.masksToBounds = false
        }
        required init?(coder: NSCoder) { fatalError() }

        /// Só enfeite: o clique é de quem está embaixo.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(color: NSColor, moving: Bool, build: @escaping Build) {
            self.color = color
            self.moving = moving
            self.build = build
            needsLayout = true
        }

        override func layout() {
            super.layout()
            redraw(force: false)
        }

        /// Sair da janela remove as animações: ao voltar, monta de novo.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { redraw(force: true) }
        }

        private func redraw(force: Bool) {
            guard let layer, let build, bounds.width > 0, bounds.height > 0 else { return }
            if !force, let built, built == (bounds.size, color, moving) { return }
            built = (bounds.size, color, moving)
            layer.sublayers?.forEach { $0.removeFromSuperlayer() }
            let root = CALayer()
            root.frame = bounds
            layer.addSublayer(root)
            build(root, color.cgColor, moving)
        }
    }
}

/// Os desenhos, todos feitos aqui.
enum AgentLayers {
    private static func dot(_ diameter: CGFloat, _ color: CGColor, at point: CGPoint) -> CALayer {
        let d = CALayer()
        d.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        d.cornerRadius = diameter / 2
        d.backgroundColor = color
        d.position = point
        return d
    }

    private static func loop(_ keyPath: String, _ from: CGFloat, _ to: CGFloat, _ seconds: CFTimeInterval,
                             phase: Double = 0, back: Bool = false) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: keyPath)
        a.fromValue = from
        a.toValue = to
        a.duration = seconds
        a.autoreverses = back
        a.repeatCount = .infinity
        a.timeOffset = phase * seconds * (back ? 2 : 1)
        a.isRemovedOnCompletion = false
        return a
    }

    static func arc(lineWidth: CGFloat) -> LayerAnimation.Build {
        { root, color, moving in
            let line = CAShapeLayer()
            line.frame = root.bounds
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: root.bounds.midX, y: root.bounds.midY),
                        radius: min(root.bounds.width, root.bounds.height) / 2, startAngle: 0, endAngle: 0.72 * 2 * .pi, clockwise: false)
            line.path = path
            line.fillColor = nil
            line.strokeColor = color
            line.lineWidth = lineWidth
            line.lineCap = .round
            root.addSublayer(line)
            // Camada do AppKit com y para cima: o giro horário é negativo.
            if moving { line.add(loop("transform.rotation.z", 0, -2 * .pi, 0.9), forKey: "spin") }
        }
    }

    /// Três pontos, cada um na sua elipse inclinada.
    static func orbits(_ root: CALayer, _ color: CGColor, _ moving: Bool) {
        let side = min(root.bounds.width, root.bounds.height), r = side * 0.42
        let center = CGPoint(x: root.bounds.midX, y: root.bounds.midY)
        for i in 0..<3 {
            var tilt = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: CGFloat(i) * .pi / 3)
            let path = CGPath(ellipseIn: CGRect(x: -r, y: -r * 0.38, width: 2 * r, height: r * 0.76), transform: &tilt)
            let track = CAShapeLayer()
            track.path = path
            track.fillColor = nil
            track.strokeColor = color.copy(alpha: 0.3)
            track.lineWidth = max(0.5, side * 0.035)
            root.addSublayer(track)
            let angle = CGFloat(i) * 2.1
            let start = CGPoint(x: r * cos(angle), y: r * 0.38 * sin(angle)).applying(tilt)
            let point = dot(max(1.6, side * 0.17), color, at: start)
            root.addSublayer(point)
            guard moving else { continue }
            let a = CAKeyframeAnimation(keyPath: "position")
            a.path = path
            a.calculationMode = .paced
            a.duration = 1.1 + Double(i) * 0.25
            a.repeatCount = .infinity
            a.timeOffset = Double(i) * 0.4
            a.isRemovedOnCompletion = false
            point.add(a, forKey: "orbit")
        }
    }

    /// Esfera de pontos com os meridianos acendendo em sequência.
    static func globe(_ root: CALayer, _ color: CGColor, _ moving: Bool) {
        let side = min(root.bounds.width, root.bounds.height), r = side * 0.44
        let center = CGPoint(x: root.bounds.midX, y: root.bounds.midY)
        for p in globePoints {
            let d = dot(max(1.1, side * 0.11 * (0.6 + 0.4 * p.depth)), color,
                        at: CGPoint(x: center.x + p.x * r, y: center.y + p.y * r))
            d.opacity = Float(0.35 + 0.65 * p.depth)
            root.addSublayer(d)
            if moving { d.add(loop("opacity", 1, 0.15, 0.6, phase: p.phase, back: true), forKey: "spin") }
        }
    }

    /// Posições de -1 a 1; `depth` é 1 no meio e 0 na borda; `phase` cresce da esquerda para a direita.
    static let globePoints: [(x: CGFloat, y: CGFloat, depth: CGFloat, phase: Double)] = {
        [(-0.8, 3), (-0.4, 5), (0.0, 5), (0.4, 5), (0.8, 3)].flatMap { y, count in
            let half = (1 - y * y).squareRoot()
            return (0..<count).map { i in
                let longitude = -1.2 + 2.4 * Double(i) / Double(count - 1)
                return (CGFloat(sin(longitude) * half), CGFloat(y), CGFloat(cos(longitude) * half), (longitude + 1.2) / 2.4)
            }
        }
    }()

    static func build(_ effect: TaskEffect) -> LayerAnimation.Build {
        let draw: LayerAnimation.Build = switch effect {
        case .dots: dots
        case .wave: wave
        case .trails: trails
        }
        return { root, color, moving in
            root.masksToBounds = true
            draw(root, color, moving)
        }
    }

    /// Os três efeitos são a mesma matriz de pontos (três linhas); muda como ela acende.
    static let matrixRows = 3

    /// Uma coluna por vez, cada ponto com o seu brilho ao longo da volta.
    private static func matrix(_ root: CALayer, _ color: CGColor, _ moving: Bool, seconds: CFTimeInterval,
                               steps: Int, brightness: (_ column: Int, _ row: Int, _ moment: Double) -> Double) {
        let size = root.bounds.size, step: CGFloat = 5
        for column in 0..<Int(size.width / step) {
            for row in 0..<matrixRows {
                let values = (0..<steps).map { brightness(column, row, Double($0) / Double(steps)) }
                let d = dot(2, color, at: CGPoint(x: step * (CGFloat(column) + 0.5),
                                                  y: size.height / 2 + CGFloat(row - 1) * 3))
                d.opacity = Float(values[0])
                root.addSublayer(d)
                guard moving else { continue }
                let a = CAKeyframeAnimation(keyPath: "opacity")
                a.values = values + [values[0]]
                a.duration = seconds
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false
                d.add(a, forKey: "light")
            }
        }
    }

    /// Cintilação: cada ponto pisca no seu instante.
    static func twinkle(column: Int, row: Int, moment: Double) -> Double {
        let v = sin(Double(column * 7 + row * 13 + 1) * 12.9898) * 43758.5453
        let distance = abs(moment - (v - v.rounded(.down)))
        return 0.15 + 0.85 * max(0, 1 - min(distance, 1 - distance) * 5)
    }

    /// Onda: a altura acesa de cada coluna, de baixo para cima, corre para a direita.
    static func swell(column: Int, row: Int, moment: Double) -> Double {
        let level = 1.5 + 1.5 * sin((Double(column) / 16 - moment) * 2 * .pi)
        return 0.15 + 0.85 * min(1, max(0, level - Double(row)))
    }

    /// Trilha: um ponto forte em cada linha, com a cauda apagando, um terço de volta depois do de cima.
    static func comet(column: Int, row: Int, moment: Double) -> Double {
        let head = (moment + Double(row) / 3).truncatingRemainder(dividingBy: 1) * 24
        let behind = (head - Double(column % 24) + 24).truncatingRemainder(dividingBy: 24)
        return 0.15 + 0.85 * max(0, 1 - behind / 8)
    }

    private static func dots(_ root: CALayer, _ color: CGColor, _ moving: Bool) {
        matrix(root, color, moving, seconds: 1.6, steps: 16, brightness: twinkle)
    }

    private static func wave(_ root: CALayer, _ color: CGColor, _ moving: Bool) {
        matrix(root, color, moving, seconds: 1.2, steps: 12, brightness: swell)
    }

    private static func trails(_ root: CALayer, _ color: CGColor, _ moving: Bool) {
        matrix(root, color, moving, seconds: 1.4, steps: 24, brightness: comet)
    }
}
