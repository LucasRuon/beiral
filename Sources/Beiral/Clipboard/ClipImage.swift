import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ClipImageQuality: String, CaseIterable, Identifiable {
    case original, high, economy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: String(localized: "Original (PNG)")
        case .high: String(localized: "High (HEIC)")
        case .economy: String(localized: "Compact (HEIC, up to 2000 px)")
        }
    }
    var maxPixels: Int? { self == .economy ? 2000 : nil }
    var compression: Double { self == .economy ? 0.75 : 0.8 }
}

/// Prazo próprio das imagens, que pode ser menor que o do resto.
enum ClipImageRetention: String, CaseIterable, Identifiable {
    case history, week, month, quarter, year
    var id: String { rawValue }
    var title: String {
        switch self {
        case .history: String(localized: "Like the rest")
        case .week: String(localized: "7 days")
        case .month: String(localized: "30 days")
        case .quarter: String(localized: "3 months")
        case .year: String(localized: "1 year")
        }
    }
    var maxAge: TimeInterval? {
        switch self {
        case .history: nil
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        case .quarter: 90 * 86_400
        case .year: 365 * 86_400
        }
    }
}

/// Teto do que as imagens e anexos ocupam, em MB (0 = sem limite).
enum ClipSpace {
    static let choices = [250, 500, 1024, 2048, 5120, 0]
    static let defaultMB = 1024
    static func title(_ mb: Int) -> String {
        mb == 0 ? String(localized: "No limit") : mb < 1024 ? String(localized: "\(mb) MB") : String(localized: "\(mb / 1024) GB")
    }
}

/// HEIC, o formato das fotos do iPhone: capturas ficam bem menores sem diferença visível (portado da Prancheta).
enum ClipImage {
    struct Stored: Sendable {
        var data: Data
        var heic: Bool
        var width: Int
        var height: Int
        var fileExtension: String { heic ? "heic" : "png" }
    }

    /// O que vai ser guardado. Se o HEIC não sair menor, fica o PNG.
    nonisolated static func store(png: Data, width: Int, height: Int, quality: ClipImageQuality) -> Stored {
        let original = Stored(data: png, heic: false, width: width, height: height)
        guard quality != .original, let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = image(source, maxPixels: quality.maxPixels),
              let heic = encode(image, as: .heic, quality: quality.compression,
                                dpi: dpi(source, scale: Double(image.width) / Double(max(width, 1)))),
              heic.count < png.count
        else { return original }
        return Stored(data: heic, heic: true, width: image.width, height: image.height)
    }

    /// Reduzida, em HEIC: a imagem da prévia de um link.
    nonisolated static func thumbnail(_ data: Data, maxPixels: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = image(source, maxPixels: maxPixels) else { return nil }
        return encode(image, as: .heic, quality: 0.75)
    }

    /// Quem recebe a colagem nem sempre entende HEIC: sai em PNG.
    nonisolated static func png(_ data: Data) -> Data? {
        // PNG começa com 0x89 "PNG".
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return encode(image, as: .png, quality: 1, dpi: dpi(source))
    }

    private nonisolated static func image(_ source: CGImageSource, maxPixels: Int?) -> CGImage? {
        if let maxPixels, let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
           max(w, h) > maxPixels {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Captura Retina é 144 dpi: sem isso ela cola com o dobro do tamanho. `scale` acompanha a redução.
    private nonisolated static func dpi(_ source: CGImageSource, scale: Double = 1) -> [CFString: Any] {
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var out: [CFString: Any] = [:]
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
            if let value = info[key] as? Double { out[key] = value * scale }
        }
        return out
    }

    private nonisolated static func encode(_ image: CGImage, as type: UTType, quality: Double, dpi: [CFString: Any] = [:]) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image,
                                   dpi.merging([kCGImageDestinationLossyCompressionQuality: quality]) { a, _ in a } as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
