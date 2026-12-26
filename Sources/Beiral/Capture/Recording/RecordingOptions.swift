import AppKit

enum RecordingResolution: String, CaptureOption {
    case original, oneX, p1080, p720
    var title: String {
        switch self {
        case .original: String(localized: "Original")
        case .oneX: String(localized: "1x (no Retina)")
        case .p1080: String(localized: "Up to 1080p")
        case .p720: String(localized: "Up to 720p")
        }
    }

    /// Pixels por ponto de uma área de `height` pontos numa tela de `pointScale`.
    func scale(height: CGFloat, pointScale: CGFloat) -> CGFloat {
        let cap: CGFloat? = switch self {
        case .original: nil
        case .oneX: height
        case .p1080: 1080
        case .p720: 720
        }
        guard let cap, height * pointScale > cap else { return pointScale }
        return cap / height
    }
}

/// Que teclas aparecem no vídeo.
enum KeystrokeMode: String, CaptureOption {
    case off, shortcuts, all
    var title: String {
        switch self {
        case .off: String(localized: "none.feminine", defaultValue: "None")
        case .shortcuts: String(localized: "Shortcuts only")
        case .all: String(localized: "all.feminine", defaultValue: "All")
        }
    }
}

/// O que uma gravação usa, lido das preferências no começo dela.
struct RecordingOptions: Equatable {
    var fps = 30
    var resolution = RecordingResolution.original
    var showsCursor = true
    var systemAudio = false
    var microphone = false
    var microphoneID = ""

    /// GIF não tem som.
    static func current(gif: Bool, _ d: UserDefaults = .standard) -> RecordingOptions {
        RecordingOptions(fps: d.integer(forKey: Pref.recordFPS) == 60 ? 60 : 30,
                         resolution: RecordingResolution(rawValue: d.string(forKey: Pref.recordResolution) ?? "") ?? .original,
                         showsCursor: d.bool(forKey: Pref.recordCursor),
                         systemAudio: !gif && d.bool(forKey: Pref.recordSystemAudio),
                         microphone: !gif && d.bool(forKey: Pref.recordMicrophone),
                         microphoneID: d.string(forKey: Pref.recordMicrophoneID) ?? "")
    }

    /// Tamanho do vídeo em pixels: o H.264 pede medidas pares.
    func pixelSize(area: CGSize, pointScale: CGFloat) -> (width: Int, height: Int) {
        let s = resolution.scale(height: area.height, pointScale: pointScale)
        return (max(2, Int(area.width * s) / 2 * 2), max(2, Int(area.height * s) / 2 * 2))
    }
}
