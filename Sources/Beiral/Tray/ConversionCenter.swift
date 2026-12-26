import SwiftUI

/// Active conversions. State lives here rather than in the view: closing the notch preserves results.
@MainActor
final class ConversionCenter: ObservableObject {
    static let shared = ConversionCenter()

    @Published private(set) var status: String?
    private var running = 0
    private var done = 0
    private var failures: [String] = []
    private var clearWork: Task<Void, Never>?

    /// Callers outside the Shelf receive the new files and any errors.
    typealias Finished = @MainActor ([URL], [String]) -> Void

    /// Convert each file to `format`; send results to the Shelf or, with `finished`, to the caller.
    func convert(_ urls: [URL], to format: FileConverter.Target, finished: Finished? = nil) {
        let quality = FileConverter.Quality.saved
        run(urls, String(localized: "Converting"), finished) { url, directory in
            try await FileConverter.convert(url, to: format, quality: quality, into: directory)
        }
    }

    /// Merge images and PDFs into one PDF.
    func merge(_ urls: [URL], finished: Finished? = nil) {
        let quality = FileConverter.Quality.saved
        run([urls], String(localized: "Merging"), finished) { all, directory in [try await FileConverter.merge(all, quality: quality, into: directory)] }
    }

    /// One ZIP containing everything.
    func compress(_ urls: [URL], finished: Finished? = nil) {
        run([urls], String(localized: "Compressing"), finished) { all, directory in [try await Archive.zip(all, into: directory)] }
    }

    private var total = 0
    /// Some conversion in this batch targets the Shelf: the completion notice opens it.
    private var forTray = false

    private func run<T: Sendable>(_ jobs: [T], _ verb: String, _ finished: Finished?,
                                  _ job: @escaping @Sendable (T, URL) async throws -> [URL]) {
        clearWork?.cancel()
        if running == 0 { done = 0; failures = []; total = 0; forTray = false }
        running += 1
        total += jobs.count
        if finished == nil { forTray = true }
        // Outside the Shelf, create results in a temporary folder; the caller keeps them.
        let directory = finished == nil ? TrayStore.supportDirectory
            : FileManager.default.temporaryDirectory.appendingPathComponent("Beiral-pocket/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        status = "\(verb)…"
        announce(verb)
        Task {
            var made: [URL] = []
            var mine: [String] = []
            for j in jobs {
                do { made += try await job(j, directory); done += 1 }
                catch { failures.append(error.localizedDescription); mine.append(error.localizedDescription) }
                TrayStore.shared.reload()
                announce(verb)
            }
            if let finished {
                if made.isEmpty { try? FileManager.default.removeItem(at: directory) }
                finished(made, mine)
            }
            running -= 1
            guard running == 0 else { return }
            status = Self.summary(done: done, failures: failures)
            announceEnd()
            clearWork = Task {
                try? await Task.sleep(for: .seconds(failures.isEmpty ? 3 : 6))
                if !Task.isCancelled { status = nil }
            }
        }
    }

    /// Conversion in the closed notch: closing the notch does not hide progress.
    private func announce(_ verb: String) {
        let finished = done + failures.count
        guard finished < total else { return }
        LiveActivityService.shared.post(LiveActivity(
            id: "conversion", kind: .conversion, symbol: "arrow.triangle.2.circlepath", tint: .cyan, title: verb,
            detail: total > 1 ? String(localized: "\(finished + 1) of \(total)") : "…",
            progress: total > 1 ? Double(finished) / Double(total) : nil, priority: 55))
    }

    private func announceEnd() {
        let ok = failures.isEmpty
        LiveActivityService.shared.post(LiveActivity(
            id: "conversion", kind: .conversion, symbol: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            tint: ok ? .green : .orange, title: ok ? (forTray ? String(localized: "Ready in Shelf") : String(localized: "Ready in Basket")) : String(localized: "Conversion failed"),
            detail: Self.summary(done: done, failures: failures), priority: 55, card: forTray ? .converted : nil), duration: 6)
    }

    nonisolated static func summary(done: Int, failures: [String]) -> String {
        guard let first = failures.first else { return done == 1 ? String(localized: "1 converted") : String(localized: "\(done) converted") }
        return done == 0 && failures.count == 1 ? first : String(localized: "\(done) ok, \(failures.count) failed: \(first)")
    }
}
