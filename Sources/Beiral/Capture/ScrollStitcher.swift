import CoreGraphics
import Foundation

/// Costura os quadros de uma rolagem numa imagem só. Portado do Printou.
///
/// Cada quadro vira uma assinatura: o brilho médio de cada linha em `bins` faixas. Para cada deslocamento possível,
/// as linhas com mais detalhe do quadro novo são comparadas com as do anterior; as 30% piores saem da média, o que
/// tolera um cabeçalho fixo.
struct ScrollStitcher {
    static let bins = 64

    enum AddResult: Equatable {
        case first
        case appended(Int)
        case unchanged
        /// Quadro liso (um trecho em branco): não dá para saber se a página andou.
        case blank
        case lost
        /// Passou do tamanho máximo: o que já entrou fica.
        case full
    }

    /// Só a faixa nova de cada quadro, copiada: guardar o quadro inteiro custaria dezenas de MB por passo.
    private(set) var slices: [CGImage] = []
    private var lastSignature: [Float] = []
    private(set) var width = 0
    private(set) var height = 0
    private(set) var totalHeight = 0
    var maxHeight = 40_000
    /// Teto do resultado em pixels (≈ 400 MB na memória).
    var maxPixels = 100_000_000

    var frameCount: Int { slices.count }
    private var limit: Int { min(maxHeight, maxPixels / max(1, width)) }

    mutating func add(_ image: CGImage) -> AddResult {
        if slices.isEmpty {
            guard let first = Self.copy(image, fromRow: 0) else { return .lost }
            slices = [first]
            lastSignature = Self.signature(image)
            width = image.width
            height = image.height
            totalHeight = image.height
            return .first
        }
        guard image.width == width, image.height == height else { return .lost }
        let signature = Self.signature(image)
        guard let d = Self.findOffset(prev: lastSignature, next: signature, rows: height) else { return .lost }
        guard d > 0 else { return Self.isFlat(signature) ? .blank : .unchanged }
        guard totalHeight + d <= limit else { return .full }
        guard let slice = Self.copy(image, fromRow: height - d) else { return .lost }
        slices.append(slice)
        totalHeight += d
        lastSignature = signature
        return .appended(d)
    }

    func render() -> CGImage? { draw(scale: 1) }

    /// Uma cópia reduzida do que já foi costurado, para a prévia (escala entre 0 e 1).
    func preview(scale: CGFloat) -> CGImage? { draw(scale: scale) }

    private func draw(scale: CGFloat) -> CGImage? {
        guard !slices.isEmpty, scale > 0 else { return nil }
        let w = max(1, Int((CGFloat(width) * scale).rounded()))
        let h = max(1, Int((CGFloat(totalHeight) * scale).rounded()))
        guard let ctx = makeTopLeftContext(width: w, height: h) else { return nil }
        if scale < 1 { ctx.interpolationQuality = .medium }
        var y = 0
        for slice in slices {
            let y0 = Int((CGFloat(y) * scale).rounded())
            let y1 = Int((CGFloat(y + slice.height) * scale).rounded())
            drawImageTopLeft(slice, in: CGRect(x: 0, y: y0, width: w, height: max(1, y1 - y0)), ctx: ctx)
            y += slice.height
        }
        return ctx.makeImage()
    }

    /// Cópia própria das linhas a partir de `fromRow`: uma subimagem seguraria o quadro inteiro.
    private static func copy(_ image: CGImage, fromRow: Int) -> CGImage? {
        let rows = image.height - fromRow
        guard rows > 0, let part = image.cropping(to: CGRect(x: 0, y: fromRow, width: image.width, height: rows)),
              let ctx = makeTopLeftContext(width: image.width, height: rows) else { return nil }
        drawImageTopLeft(part, in: CGRect(x: 0, y: 0, width: image.width, height: rows), ctx: ctx)
        return ctx.makeImage()
    }

    // MARK: Algoritmo

    static func signature(_ image: CGImage) -> [Float] {
        let w = image.width, h = image.height
        var gray = [UInt8](repeating: 0, count: w * h)
        gray.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var signature = [Float](repeating: 0, count: bins * h)
        let binWidth = max(1, w / bins)
        gray.withUnsafeBufferPointer { g in
            for row in 0..<h {
                let base = row * w
                for b in 0..<bins {
                    let start = b * w / bins
                    let end = min(w, start + binWidth)
                    var sum = 0
                    for x in start..<end { sum += Int(g[base + x]) }
                    signature[row * bins + b] = Float(sum) / Float(max(1, end - start))
                }
            }
        }
        return signature
    }

    /// Nenhuma linha com borda que dê para medir.
    static func isFlat(_ signature: [Float]) -> Bool {
        let b = bins
        return stride(from: 0, to: signature.count - b, by: b).allSatisfy { p in
            var e: Float = 0
            for k in 0..<(b - 1) { e += abs(signature[p + k] - signature[p + k + 1]) }
            for k in 0..<b { e += abs(signature[p + k] - signature[p + b + k]) }
            return e <= Float(b) * 0.5
        }
    }

    /// Quantas linhas o conteúdo subiu entre os dois quadros; `nil` quando não dá para casar.
    static func findOffset(prev: [Float], next: [Float], rows h: Int) -> Int? {
        let b = bins
        guard h > 20, prev.count == b * h, next.count == b * h else { return nil }

        // As linhas do quadro novo com mais bordas, na horizontal e na vertical.
        let lo = Int(Double(h) * 0.05), hi = Int(Double(h) * 0.95) - 1
        var energy: [(row: Int, e: Float)] = []
        energy.reserveCapacity(hi - lo)
        next.withUnsafeBufferPointer { n in
            for r in lo..<hi {
                var e: Float = 0
                let p = r * b
                for k in 0..<(b - 1) { e += abs(n[p + k] - n[p + k + 1]) }
                for k in 0..<b { e += abs(n[p + k] - n[p + b + k]) }
                energy.append((r, e))
            }
        }
        energy.sort { $0.e > $1.e }
        guard let top = energy.first, top.e > Float(b) * 0.5 else { return 0 } // área lisa: nada para medir
        let candidates = energy.prefix(160).map(\.row)

        var best = (d: 0, score: Float.infinity, all: Float.infinity)
        let maxD = Int(Double(h) * 0.85)
        var diffs = [Float]()
        diffs.reserveCapacity(candidates.count)
        prev.withUnsafeBufferPointer { pv in
            next.withUnsafeBufferPointer { nx in
                for d in 0...maxD {
                    diffs.removeAll(keepingCapacity: true)
                    for r in candidates where r + d < h {
                        var s: Float = 0
                        let pa = (r + d) * b, pn = r * b
                        for k in 0..<b { s += abs(pv[pa + k] - nx[pn + k]) }
                        diffs.append(s / Float(b))
                    }
                    guard diffs.count >= 16 else { continue }
                    diffs.sort()
                    let keep = max(1, diffs.count * 7 / 10)
                    var sum: Float = 0
                    for i in 0..<keep { sum += diffs[i] }
                    let score = sum / Float(keep)
                    guard score <= best.score else { continue }
                    // Empate (linhas vizinhas iguais): decide pela média sem descartar nada, senão erra por um pixel.
                    let all = diffs.reduce(0, +) / Float(diffs.count)
                    if score < best.score || all < best.all { best = (d, score, all) }
                }
            }
        }
        return best.score < 5 ? best.d : nil
    }
}

/// Descobre o eixo da rolagem no segundo quadro. Na horizontal, gira os quadros 90° e usa a mesma costura.
struct DirectionalStitcher {
    enum Direction { case undecided, vertical, horizontal }

    private(set) var direction: Direction = .undecided
    private var vertical = ScrollStitcher()
    private var horizontal = ScrollStitcher()
    private var firstFrame: CGImage?

    var maxLength = 40_000

    var totalLength: Int { direction == .horizontal ? horizontal.totalHeight : vertical.totalHeight }
    var frameCount: Int { direction == .horizontal ? horizontal.frameCount : vertical.frameCount }

    mutating func add(_ image: CGImage) -> ScrollStitcher.AddResult {
        switch direction {
        case .vertical:
            return vertical.add(image)
        case .horizontal:
            guard let turned = Self.rotate(image, clockwise: true) else { return .lost }
            return horizontal.add(turned)
        case .undecided:
            guard let first = firstFrame else {
                firstFrame = image
                vertical.maxHeight = maxLength
                return vertical.add(image)
            }
            var v = vertical
            let asVertical = v.add(image)
            if case .appended = asVertical {
                vertical = v
                direction = .vertical
                firstFrame = nil
                return asVertical
            }
            // Tenta de lado.
            if let r0 = Self.rotate(first, clockwise: true), let r1 = Self.rotate(image, clockwise: true) {
                var h = ScrollStitcher()
                h.maxHeight = maxLength
                _ = h.add(r0)
                let asHorizontal = h.add(r1)
                if case .appended = asHorizontal {
                    horizontal = h
                    direction = .horizontal
                    firstFrame = nil
                    return asHorizontal
                }
            }
            return asVertical
        }
    }

    func render() -> CGImage? {
        direction == .horizontal ? horizontal.render().flatMap { Self.rotate($0, clockwise: false) } : vertical.render()
    }

    /// A prévia cabendo em `box` (pixels), sem ampliar.
    func preview(fitting box: CGSize) -> CGImage? {
        let turned = direction == .horizontal
        let stitcher = turned ? horizontal : vertical
        let width = CGFloat(turned ? stitcher.totalHeight : stitcher.width)
        let height = CGFloat(turned ? stitcher.width : stitcher.totalHeight)
        guard width > 0, height > 0 else { return nil }
        let image = stitcher.preview(scale: min(box.width / width, box.height / height, 1))
        return turned ? image.flatMap { Self.rotate($0, clockwise: false) } : image
    }

    /// Gira 90°. No sentido horário, a borda direita vai para baixo.
    static func rotate(_ image: CGImage, clockwise: Bool) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Contexto com a origem embaixo.
        if clockwise {
            ctx.translateBy(x: 0, y: CGFloat(w))
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.translateBy(x: CGFloat(h), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}
