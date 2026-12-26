import AppKit
import UniformTypeIdentifiers

/// Promised files (Photos, Mail attachments, some browsers) exist only after being requested from the source.
/// Nothing here waits on the main thread.
enum FilePromises {
    /// Types a SwiftUI drop target must accept to allow a drag containing only promises. The last two are legacy
    /// promise types not listed by `readableDraggedTypes`.
    nonisolated static let dropTypes: [UTType] = (NSFilePromiseReceiver.readableDraggedTypes
        + ["com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-name"])
        .map { UTType($0) ?? UTType(importedAs: $0) }

    /// Where promises are written before entering the list: hidden so partial files do not appear.
    nonisolated static let staging = ".promised"

    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Requests files and moves them to `directory`. `each` runs for every arriving file; `all` runs once after all
    /// promises respond, with or without errors.
    @MainActor
    static func receive(_ promises: [NSFilePromiseReceiver], into directory: URL,
                        each: @escaping @MainActor @Sendable (URL) -> Void, all: (@MainActor @Sendable ([URL]) -> Void)? = nil) {
        let folder = directory.appendingPathComponent(staging, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let batch = PromiseBatch(count: promises.count) { urls in
            all?(urls)
            // Removed only if empty: a file that could not be moved stays there.
            rmdir(folder.path)
            rmdir(folder.deletingLastPathComponent().path)
        }
        for (index, promise) in promises.enumerated() {
            defer { batch.expect(promise.fileNames.count, from: index) }   // known only after the request
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                if let error { NSLog("Beiral Shelf: the file promise failed: \(error.localizedDescription)") }
                let file = error == nil ? take(url, into: directory) : nil
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if let file { each(file) }
                    batch.received(file, from: index)
                } }
            }
        }
    }

    /// Moves the received file into the folder with an available name. A web shortcut remains a link.
    nonisolated static func take(_ url: URL, into directory: URL) -> URL? {
        if ["webloc", "inetloc"].contains(url.pathExtension.lowercased()) { TrayOrigin.link.mark(url) }
        return TrayStore.place(url.lastPathComponent, in: directory) {
            (try? FileManager.default.moveItem(at: url, to: $0)) != nil
        }
    }
}

/// Combines files from multiple promises into one notification. A modern promise delivers one file; a legacy
/// promise may deliver several, counted in `expect`. The batch closes when all deliver their announced counts; if
/// fewer arrive, only stacking is lost (each file entered the Shelf on arrival).
@MainActor
final class PromiseBatch {
    private var waiting: [Int: Int]
    private var files: [URL] = []
    private let done: ([URL]) -> Void

    init(count: Int, done: @escaping ([URL]) -> Void) {
        waiting = Dictionary(uniqueKeysWithValues: (0..<count).map { ($0, 1) })
        self.done = done
    }

    /// Call before the first response.
    func expect(_ files: Int, from index: Int) {
        if waiting[index] != nil { waiting[index] = max(1, files) }
    }

    func received(_ file: URL?, from index: Int) {
        guard !waiting.isEmpty else { return }
        if let left = waiting[index] { waiting[index] = left > 1 ? left - 1 : nil }
        if let file { files.append(file) }
        if waiting.isEmpty { done(files.sorted { $0.lastPathComponent < $1.lastPathComponent }) }
    }
}
