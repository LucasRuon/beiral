import Foundation
import Vision

/// Reads image text with Vision (the Live Text engine). Runs on the Mac; nothing goes online.
enum ClipOCR {
    /// Text beyond this limit is truncated: the entire index is encrypted and rewritten on every change.
    static let maxCharacters = 20_000

    /// Vision and the HEIC encoder block their thread while waiting, which could stall Swift's cooperative pool. Heavy
    /// image work runs serially on this queue.
    nonisolated static func offMain<T: Sendable>(on target: DispatchQueue? = nil,
                                                 _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            (target ?? conversion).async { continuation.resume(returning: work()) }
        }
    }
    /// Separate queues: converting newly copied content does not wait for another image's text recognition.
    private static let conversion = DispatchQueue(label: "com.lucasruon.Beiral.imagem", qos: .userInitiated)
    static let reading = DispatchQueue(label: "com.lucasruon.Beiral.ocr", qos: .utility)

    nonisolated static func recognize(_ data: Data) -> String? {
        let handler = VNImageRequestHandler(data: data)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["pt-BR", "en-US"]
        guard (try? handler.perform([request])) != nil else { return nil }
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(maxCharacters))
    }

    /// Screenshot with a password, key, card, or identity document: recognized text is discarded (the image stays).
    static func containsSensitive(_ text: String, categories: SensitiveCategories) -> Bool {
        // "Looks like a password" would misclassify too much code and too many screenshots: passwords require a label.
        if categories.passwords, text.range(of: #"\b(senha|password|passwd|pwd|passcode)\b\s*[:=]\s*\S{3,}"#,
                                            options: [.regularExpression, .caseInsensitive]) != nil { return true }
        var categories = categories
        categories.passwords = false
        if categories.tokens, SensitiveDetector.containsKnownSecret(text) { return true }
        // Checks each line and numbers within it ("CPF: 529.982.247-25").
        return text.split(whereSeparator: \.isNewline).contains { line in
            let line = String(line)
            return SensitiveDetector.detect(line, categories: categories) != nil
                || numbers(in: line).contains { SensitiveDetector.detect($0, categories: categories) != nil }
        }
    }

    /// Segments resembling a CNPJ, CPF, or card number.
    private static func numbers(in line: String) -> [String] {
        let pattern = #"\d{2}\.?\d{3}\.?\d{3}/\d{4}-?\d{2}|\d{3}\.\d{3}\.\d{3}-\d{2}|\d(?:[ -]?\d){10,18}"#
        var found: [String] = []
        var rest = line[...]
        while let range = rest.range(of: pattern, options: .regularExpression) {
            found.append(String(rest[range]))
            rest = rest[range.upperBound...]
        }
        return found
    }
}
