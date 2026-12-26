import AppKit
import Vision

/// Text and QR codes from a screen area or capture, read locally on this Mac.
enum TextRecognizer {
    struct Result: Equatable {
        var text: String
        var codes: [String]
        var combined: String { (codes + (text.isEmpty ? [] : [text])).joined(separator: "\n\n") }
    }

    /// Vision blocks the thread while reading: runs on a dedicated queue outside Swift's pool.
    nonisolated static func recognize(_ image: CGImage, language: CaptureTextLanguage) async throws -> Result {
        try await ClipOCR.offMain(on: queue) { Swift.Result { try recognizeSync(image, language: language) } }.get()
    }

    private static let queue = DispatchQueue(label: "com.lucasruon.Beiral.texto-da-captura", qos: .userInitiated)

    nonisolated static func recognizeSync(_ image: CGImage, language: CaptureTextLanguage) throws -> Result {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        text.recognitionLanguages = language.codes
        text.automaticallyDetectsLanguage = language == .auto
        let barcodes = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([text, barcodes])
        let lines = (text.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { (observation.boundingBox, $0.string) }
        }
        var codes: [String] = []
        for code in (barcodes.results ?? []).compactMap(\.payloadStringValue) where !codes.contains(code) { codes.append(code) }
        return Result(text: joinLines(lines), codes: codes)
    }

    /// Joins in reading order; fragments on the same line are separated by spaces.
    nonisolated static func joinLines(_ items: [(CGRect, String)]) -> String {
        // Vision's Y axis points upward.
        func sameRow(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.midY - b.midY) < min(a.height, b.height) * 0.5 }
        var rows: [[(CGRect, String)]] = []
        for item in items.sorted(by: { $0.0.midY > $1.0.midY }) {
            if let last = rows.last?.last, sameRow(last.0, item.0) {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.map { $0.sorted { $0.0.minX < $1.0.minX }.map(\.1).joined(separator: " ") }.joined(separator: "\n")
    }

    /// What goes to the clipboard.
    nonisolated static func output(_ result: Result, keepLineBreaks: Bool) -> String {
        let text = result.combined
        return keepLineBreaks ? text : text.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The first web link in the recognized content. Only http and https: a QR code cannot open another scheme.
    nonisolated static func link(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap(\.url).first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    /// QR code containing a secret: a second-factor key or network password.
    nonisolated static func isSecretCode(_ code: String) -> Bool {
        let lower = code.lowercased()
        return lower.hasPrefix("otpauth:") || lower.hasPrefix("otpauth-migration:")
            || lower.hasPrefix("wifi:") && lower.range(of: #"[:;]p:[^;]"#, options: .regularExpression) != nil
    }

    /// Do not display onscreen or keep in history.
    nonisolated static func isSensitive(_ result: Result, categories: SensitiveCategories) -> Bool {
        result.codes.contains(where: isSecretCode) || ClipOCR.containsSensitive(result.combined, categories: categories)
    }

    /// Writes recognized content. Sensitive content is marked concealed so history does not store it.
    nonisolated static func write(_ output: String, hidden: Bool, to pasteboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setString(output, forType: .string)
        if hidden { item.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
        pasteboard.clearForOwnWrite()
        pasteboard.writeObjects([item])
    }

    /// The notch notification text. Sensitive data never appears onscreen.
    nonisolated static func notice(for output: String, isCode: Bool, sensitive: Bool) -> String {
        let what = isCode ? String(localized: "QR code copied") : String(localized: "Text copied")
        if sensitive { return String(localized: "\(what) (\(output.count) characters)") }
        if let host = link(in: output)?.host() { return String(localized: "\(what) · link: \(host)") }
        let line = output.replacingOccurrences(of: "\n", with: " ")
        return "\(what): \(line.count > 60 ? String(line.prefix(60)) + "…" : line)"
    }
}
