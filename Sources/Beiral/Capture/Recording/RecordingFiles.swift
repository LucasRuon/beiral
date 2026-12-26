@preconcurrency import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Espaço livre no disco da gravação.
enum DiskSpace {
    /// Abaixo disto a gravação não começa.
    static let minimumToStart: Int64 = 300 * 1_048_576
    /// Abaixo disto, avisa.
    static let warning: Int64 = 1_000 * 1_048_576
    /// Abaixo disto, para e salva o que já há.
    static let critical: Int64 = 150 * 1_048_576

    enum Level: Equatable { case fine, low, critical }

    static func level(_ free: Int64?) -> Level {
        guard let free else { return .fine }
        return free < critical ? .critical : free < warning ? .low : .fine
    }

    static func available(at url: URL) -> Int64? {
        // A pasta pode ainda não existir: sobe até uma que exista.
        var url = url
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // Em disco que não é o do sistema a medida "importante" vem zerada: vale a comum.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Uma pasta por gravação, com os trechos e um `manifest.json`: se o app cair, os trechos fechados continuam lá.
/// Não fica em Caches: o macOS pode esvaziar Caches, e isto é o único exemplar até a gravação terminar.
struct RecordingFolder {
    struct Manifest: Codable, Equatable {
        var asGIF: Bool
        var scale: Double
        var started = Date()
    }

    static var root: URL {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, let p = env["BEIRAL_DATA_DIR"] {
            return URL(fileURLWithPath: p, isDirectory: true).appendingPathComponent("Gravacoes", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beiral/Gravacoes", isDirectory: true)
    }

    let url: URL
    let manifest: Manifest

    private var manifestURL: URL { url.appendingPathComponent("manifest.json") }

    static func create(_ manifest: Manifest, in root: URL) throws -> RecordingFolder {
        let folder = RecordingFolder(url: root.appendingPathComponent(UUID().uuidString, isDirectory: true), manifest: manifest)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(manifest).write(to: folder.manifestURL, options: .atomic)
        return folder
    }

    /// Gravações que não terminaram, da mais antiga para a mais nova.
    static func pending(in root: URL, excluding active: URL? = nil) -> [RecordingFolder] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir -> RecordingFolder? in
            guard dir.lastPathComponent != active?.lastPathComponent,
                  let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return nil }
            return RecordingFolder(url: dir, manifest: manifest)
        }
        .sorted { $0.manifest.started < $1.manifest.started }
    }

    func segmentURL(_ index: Int) -> URL { url.appendingPathComponent(String(format: "trecho-%03d.mp4", index)) }

    /// Os trechos gravados, na ordem.
    var segments: [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "mp4" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Os eventos do zoom automático vão junto, para a recuperação também os ter.
    private var eventsURL: URL { url.appendingPathComponent("eventos.json") }

    func save(_ events: StudioEvents) {
        guard !events.isEmpty, let data = try? JSONEncoder().encode(events) else { return }
        try? data.write(to: eventsURL, options: .atomic)
    }

    func removeEvents() { try? FileManager.default.removeItem(at: eventsURL) }

    var events: StudioEvents? {
        (try? Data(contentsOf: eventsURL)).flatMap { try? JSONDecoder().decode(StudioEvents.self, from: $0) }
    }

    /// Apaga a pasta só quando não sobrou nenhum trecho nela.
    func removeIfEmpty() {
        guard segments.isEmpty else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Junta os trechos e leva o resultado para a pasta de capturas.
enum RecordingAssembly {
    struct Result: Equatable {
        /// O vídeo pronto ou, se não deu para juntar, cada trecho.
        var files: [URL]
        /// O que deu errado, para avisar; nada do que foi gravado é apagado por isso.
        var problem: String?
    }

    /// Um trecho interrompido no meio fica sem o índice do MP4 e não abre.
    static func isPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let ok = try? await asset.load(.isPlayable), ok, let d = try? await asset.load(.duration).seconds else { return false }
        return d > 0.05
    }

    static func duration(_ url: URL) async -> Double {
        (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
    }

    /// Os trechos não são recomprimidos: só passam para um arquivo só.
    static func concatenate(_ urls: [URL], to dest: URL) async throws {
        let composition = AVMutableComposition()
        var cursor = CMTime.zero
        var video: AVMutableCompositionTrack?
        var audios: [AVMutableCompositionTrack] = []
        for url in urls {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            let range = CMTimeRange(start: .zero, duration: duration)
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                if video == nil {
                    video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                    video?.preferredTransform = try await track.load(.preferredTransform)
                }
                try video?.insertTimeRange(range, of: track, at: cursor)
            }
            for (i, track) in try await asset.loadTracks(withMediaType: .audio).enumerated() {
                if i >= audios.count {
                    guard let new = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { break }
                    audios.append(new)
                }
                // Cada faixa de som no lugar dela, mesmo que um trecho anterior não a tivesse.
                try audios[i].insertTimeRange(range, of: track, at: cursor)
            }
            cursor = CMTimeAdd(cursor, duration)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CaptureError.encodingFailed
        }
        try await session.export(to: dest, as: .mp4)
    }

    /// `name` sem extensão. Os trechos só saem da pasta da gravação quando o resultado existe.
    @MainActor
    static func assemble(_ recording: RecordingFolder, name: String, into folder: URL,
                         concatenate: ([URL], URL) async throws -> Void = concatenate) async -> Result {
        var parts: [URL] = []
        var broken = 0
        for segment in recording.segments {
            if await isPlayable(segment) { parts.append(segment) } else { broken += 1 }
        }
        var problem = broken > 0 ? String(localized: "One segment was left incomplete and wasn’t included.") : nil
        guard !parts.isEmpty else { return Result(files: [], problem: problem) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return Result(files: parts, problem: String(localized: "Couldn’t use the captures folder: \(error.localizedDescription)"))
        }
        if parts.count > 1 {
            let dest = TrayStore.freeURL(for: "\(name).mp4", in: folder)
            do {
                try await concatenate(parts, dest)
                guard await isPlayable(dest) else { throw CaptureError.encodingFailed }
                parts.forEach { try? FileManager.default.removeItem(at: $0) }
                return Result(files: [dest], problem: problem)
            } catch {
                try? FileManager.default.removeItem(at: dest) // o pedaço que sobrou da tentativa
                problem = String(localized: "Couldn’t join the segments (\(error.localizedDescription)): they were kept separate.")
            }
        }
        var files: [URL] = []
        for (i, part) in parts.enumerated() {
            let title = parts.count > 1 ? String(localized: "\(name) (part \(i + 1))") : name
            let dest = TrayStore.freeURL(for: "\(title).mp4", in: folder)
            do {
                // Para outro volume é uma cópia de vários GB: fora da thread principal.
                try await Task.detached(priority: .userInitiated) { try ClipBackup.move(part, to: dest) }.value
                files.append(dest)
            } catch {
                files.append(part)
                problem = String(localized: "Couldn’t move to the captures folder: \(error.localizedDescription)")
            }
        }
        return Result(files: files, problem: problem)
    }
}

enum GIFExporter {
    /// Os quadros ficam na memória até o fim: acima disto, a gravação continua vídeo.
    static let maxFrames = 1800

    /// O GIF conta em centésimos: a 15 quadros por segundo, 7 em todos tocaria devagar. Os quadros alternam
    /// entre 6 e 7 para o total bater.
    static func delay(frame i: Int, fps: Int) -> Double {
        let cs = 100 / Double(fps)
        return ((Double(i + 1) * cs).rounded() - (Double(i) * cs).rounded()) / 100
    }

    static func frameCount(duration: Double, fps: Int) -> Int { max(1, Int(duration * Double(fps))) }

    /// Teto para os quadros somados, que ficam na memória.
    static let maxBytes = 800 * 1_048_576
    /// Abaixo desta largura o GIF já não se lê: fica o vídeo.
    static let minWidth = 320

    /// A largura que cabe no teto, sem passar de `maxWidth` nem da do vídeo. `nil`: não cabe.
    static func fittedWidth(video: CGSize, maxWidth: Int, frames: Int) -> Int? {
        guard video.width > 0, video.height > 0, frames > 0 else { return nil }
        let wanted = min(Double(maxWidth), video.width)
        let fits = (Double(maxBytes) / (4 * Double(frames) * video.height / video.width)).squareRoot()
        if fits >= wanted { return Int(wanted) }
        return fits >= Double(minWidth) ? Int(fits) : nil
    }

    static func export(_ video: URL, to dest: URL, fps: Int, maxWidth: Int) async throws {
        try await export(asset: AVURLAsset(url: video), videoComposition: nil, to: dest, fps: fps, maxWidth: maxWidth)
    }

    /// O mesmo, com os cortes e o zoom do editor de vídeo. Cancelar a tarefa para entre um quadro e outro.
    static func export(asset: AVAsset, videoComposition: AVVideoComposition?, to dest: URL, fps: Int,
                       maxWidth: Int) async throws {
        let duration = try await asset.load(.duration).seconds
        let count = frameCount(duration: duration, fps: fps)
        guard count <= maxFrames else { throw Failure.tooLong }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CaptureError.encodingFailed }
        let natural = try await track.load(.naturalSize)
        let size = videoComposition?.renderSize ?? natural
        guard let width = fittedWidth(video: size, maxWidth: maxWidth, frames: count),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw CaptureError.encodingFailed
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = videoComposition
        generator.appliesPreferredTrackTransform = videoComposition == nil
        generator.maximumSize = CGSize(width: width, height: width * 4)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
        CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<count {
            try Task.checkCancellation()
            let image = try await generator.image(at: CMTime(seconds: Double(i) / Double(fps), preferredTimescale: 600)).image
            CGImageDestinationAddImage(out, image, [kCGImagePropertyGIFDictionary:
                [kCGImagePropertyGIFDelayTime: delay(frame: i, fps: fps)]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(out) else { throw CaptureError.encodingFailed }
    }

    enum Failure: LocalizedError {
        case tooLong
        var errorDescription: String? { String(localized: "Too long for GIF: trim the video or export as MP4.") }
    }
}

enum RecordingThumbnail {
    static func make(for url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        return try? await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600)).image
    }
}
