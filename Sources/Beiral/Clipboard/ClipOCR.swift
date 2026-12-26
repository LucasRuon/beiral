import Foundation
import Vision

/// Lê o texto de uma imagem com o Vision (o mesmo motor do Texto ao Vivo). Roda no Mac; nada vai à internet.
enum ClipOCR {
    /// Texto maior que isto é cortado: o índice é cifrado e regravado inteiro a cada mudança.
    static let maxCharacters = 20_000

    /// O Vision e o codificador HEIC bloqueiam a thread enquanto esperam: numa thread do pool cooperativo do
    /// Swift isso pode travar tudo. Trabalho pesado de imagem roda nesta fila, um de cada vez.
    nonisolated static func offMain<T: Sendable>(on target: DispatchQueue? = nil,
                                                 _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            (target ?? conversion).async { continuation.resume(returning: work()) }
        }
    }
    /// Filas separadas: converter a cópia nova não espera a leitura de outra imagem.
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

    /// Print com senha, chave, cartão ou documento: o texto lido não é guardado (a imagem fica).
    static func containsSensitive(_ text: String, categories: SensitiveCategories) -> Bool {
        // "Parece senha" erraria demais em código e em capturas de tela: senha só conta com o rótulo.
        if categories.passwords, text.range(of: #"\b(senha|password|passwd|pwd|passcode)\b\s*[:=]\s*\S{3,}"#,
                                            options: [.regularExpression, .caseInsensitive]) != nil { return true }
        var categories = categories
        categories.passwords = false
        if categories.tokens, SensitiveDetector.containsKnownSecret(text) { return true }
        // Linha a linha, e também o número no meio da linha ("CPF: 529.982.247-25").
        return text.split(whereSeparator: \.isNewline).contains { line in
            let line = String(line)
            return SensitiveDetector.detect(line, categories: categories) != nil
                || numbers(in: line).contains { SensitiveDetector.detect($0, categories: categories) != nil }
        }
    }

    /// Trechos com cara de CNPJ, CPF ou cartão.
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
