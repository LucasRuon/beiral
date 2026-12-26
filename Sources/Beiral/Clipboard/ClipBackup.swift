import AppKit
import ImageIO

// History backup in a compatible .zip format: imports exported content without reading or changing the source
// database.

/// The `manifest.json` inside the .zip.
struct ClipBackupManifest: Codable {
    var format = "beiral-backup"
    var version = 1
    var exportedAt: Date
    var pinboards: [Board]
    var items: [Item]

    static let formats = ["beiral-backup", "meunotch-backup", "prancheta-backup", "meupaste-backup"]

    struct Board: Codable {
        var id: String
        var name: String
        var colorHex: String
        var createdAt: Date?
    }

    struct Item: Codable {
        var uuid: UUID
        var kind: String
        var text: String
        var title: String?
        var createdAt: Date
        var sourceAppBundleID: String?
        var sourceAppName: String?
        var isFavorite: Bool
        var pinboardIDs: [String]
        var linkTitle: String?
        var ocrText: String?
        var sensitiveKind: String?
        /// Attachment paths inside the .zip ("anexos/<uuid>-imagem").
        var imageFile: String?
        var rtfFile: String?
        var htmlFile: String?
        var linkImageFile: String?
    }

    /// ISO 8601 dates with milliseconds preserve the order of items copied within the same second.
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(.iso8601.year().month().day()
                .time(includingFractionalSeconds: true).timeZone(separator: .omitted)))
        }
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
            return try Date.ISO8601FormatStyle().parse(text)
        }
        return decoder
    }
}

enum ClipBackupError: LocalizedError, Equatable {
    case zip(String), invalid, needsDisk, locked, busy

    var errorDescription: String? {
        switch self {
        case .zip(let detail): String(localized: "The file couldn’t be compressed or opened (\(detail)).")
        case .invalid: String(localized: "This file isn’t a Prancheta or Beiral backup.")
        case .needsDisk: String(localized: "To import, turn on the history and “Save history on this Mac”.")
        case .locked: String(localized: "The saved history is locked: fix that first.")
        case .busy: String(localized: "An import is already in progress.")
        }
    }
}

/// Rules for reading a backup without trusting its contents.
enum ClipBackupSafety {
    /// Largest accepted attachment: enough for an image (up to 25 MB at capture), with room to spare.
    static let maxAttachmentBytes = 32 * 1024 * 1024
    static let maxManifestBytes = 200 * 1024 * 1024

    private static func attributes(_ url: URL) -> [FileAttributeKey: Any]? {
        // Inspects the file itself without following links.
        try? FileManager.default.attributesOfItem(atPath: url.path)
    }

    static func isFolder(_ url: URL) -> Bool { attributes(url)?[.type] as? FileAttributeType == .typeDirectory }

    static func isFile(_ url: URL, max: Int) -> Bool {
        guard let attributes = attributes(url), attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int else { return false }
        return size <= max
    }

    /// Accepts an attachment only inside the backup: "anexos/<nome>", a reasonably sized regular file, not a link. A
    /// tampered manifest could reference a Mac file and add it to history.
    static func attachment(_ relative: String?, in root: URL) -> URL? {
        guard let relative else { return nil }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "anexos", let name = parts.last,
              !name.isEmpty, name != ".", name != "..", !name.contains("\\"), !name.contains("\0") else { return nil }
        let folder = root.appendingPathComponent("anexos", isDirectory: true)
        let url = folder.appendingPathComponent(String(name), isDirectory: false)
        guard isFolder(folder), isFile(url, max: maxAttachmentBytes) else { return nil }
        return url
    }
}

enum ClipBackup {
    /// Suggested name of the exported .zip, in the interface language.
    static func fileName(date: Date = Date(), language: AppLanguage = .current) -> String {
        "Beiral-\(language == .portuguese ? "historico" : "history")-\(date.formatted(.iso8601.year().month().day())).zip"
    }

    /// `ditto` is what Finder uses to create and open .zip files.
    static func ditto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ClipBackupError.zip(String(decoding: message.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Moves the completed file to its destination, replacing any existing file. `replaceItemAt` cannot cross volumes
    /// (USB drives, external disks), so the file first goes through a folder on the destination volume.
    static func move(_ file: URL, to destination: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else { return try fm.moveItem(at: file, to: destination) }
        let near = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        let staged = near.appendingPathComponent(destination.lastPathComponent)
        // Cleans up the folder only when it no longer contains the sole copy.
        defer { if !fm.fileExists(atPath: staged.path) { try? fm.removeItem(at: near) } }
        try fm.moveItem(at: file, to: staged)
        do { _ = try fm.replaceItemAt(destination, withItemAt: staged) }
        catch {
            // If the destination is blocked, for example, returns the file to its original location.
            try? fm.moveItem(at: staged, to: file)
            throw error
        }
    }

    private static let workPrefix = "Beiral-backup-"
    /// Leftovers from the old app name are also plaintext.
    private static let workPrefixes = [workPrefix, "\(Rename.oldName)-backup-"]

    /// Deletes plaintext leftovers from an interrupted export or import (quit or crash). Names include the creating
    /// process; files from another running instance are kept.
    static func purge(includingOwn: Bool = false, in temporary: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        for name in names {
            guard let prefix = workPrefixes.first(where: name.hasPrefix) else { continue }
            let owner = pid_t(name.dropFirst(prefix.count).prefix { $0 != "-" }) ?? 0
            let alive = owner > 0 && (kill(owner, 0) == 0 || errno == EPERM)
            if !alive || includingOwn && owner == getpid() {
                try? FileManager.default.removeItem(at: temporary.appendingPathComponent(name))
            }
        }
    }

    /// User-only working folder: its contents are plaintext.
    static func workFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(workPrefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    struct Opened {
        let folder: URL
        let root: URL
        let manifest: ClipBackupManifest
        func close() { try? FileManager.default.removeItem(at: folder) }
    }

    /// Extracts and reads the manifest. The caller removes the folder with `close()`.
    static func open(_ zip: URL) throws -> Opened {
        let folder = try workFolder()
        do {
            try ditto(["-x", "-k", zip.path, folder.path])
            let inside = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            let roots = [folder] + inside.sorted().map { folder.appendingPathComponent($0, isDirectory: true) }
            guard let root = roots.first(where: {
                ClipBackupSafety.isFolder($0) && ClipBackupSafety.isFile($0.appendingPathComponent("manifest.json"),
                                                                         max: ClipBackupSafety.maxManifestBytes)
            }), let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
                  let manifest = try? ClipBackupManifest.decoder.decode(ClipBackupManifest.self, from: data),
                  ClipBackupManifest.formats.contains(manifest.format) else { throw ClipBackupError.invalid }
            return Opened(folder: folder, root: root, manifest: manifest)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

// MARK: - Merge into history

struct ClipImportRules {
    var limit: Int
    var maxImages: Int
    var maxAge: TimeInterval?
    var imageMaxAge: TimeInterval?
    var maxBytes: Int
    var now = Date()
}

struct ClipImportSummary: Equatable {
    var added = 0
    var alreadyPresent = 0
    /// Would exceed the chosen size, retention, or storage limits.
    var outsideLimits = 0
    /// Sensitive data with "Do not save" selected.
    var skippedSensitive = 0
    /// Missing or unreadable attachment.
    var failed = 0
    /// Favorites and pinboard items exceed the storage limit, so it has been disabled.
    var spaceUnlimited = false

    var text: String {
        var parts = [added == 1 ? String(localized: "1 item imported") : String(localized: "\(added) items imported")]
        if alreadyPresent > 0 { parts.append(String(localized: "\(alreadyPresent) were already in the history")) }
        if outsideLimits > 0 { parts.append(String(localized: "\(outsideLimits) were left out because of size, age or space limits (raise them and import again)")) }
        if skippedSensitive > 0 { parts.append(String(localized: "\(skippedSensitive) sensitive items weren’t saved")) }
        if failed > 0 { parts.append(String(localized: "\(failed) with a missing attachment")) }
        if spaceUnlimited { parts.append(String(localized: "the space limit was changed to “No limit” so nothing gets deleted")) }
        return parts.joined(separator: "; ") + "."
    }
}

extension ClipLibrary {
    /// Merges a backup from newest to oldest without removing existing items: only incoming items exceeding the limits
    /// are excluded. Pinboards with the same name are merged.
    mutating func merge(_ incoming: [ClipItem], pinboards theirs: [ClipPinboard], rules: ClipImportRules)
        -> (added: Set<UUID>, alreadyPresent: Int, outside: Set<UUID>, unlimitSpace: Bool) {
        var map: [UUID: UUID] = [:]
        for board in theirs {
            if let mine = addPinboard(board.name, color: board.color) { map[board.id] = mine.id }
        }
        var loose = 0, images = 0, bytes = 0
        for item in items {
            if !item.pinned { loose += 1; if item.kind == .image { images += 1 } }
            bytes += item.bytes ?? 0
        }
        var byID = Set(items.map(\.id)), added: Set<UUID> = []
        var present = 0, outside: Set<UUID> = []
        var digests = Dictionary(items.map { ($0.digest, $0.id) }, uniquingKeysWith: { a, _ in a })
        for var item in incoming.sorted(by: { $0.date > $1.date }) {
            item.pinboards = item.pinboards.compactMap { map[$0] }
            if let existing = digests[item.digest] ?? (byID.contains(item.id) ? item.id : nil) {
                present += 1
                update(existing) {
                    $0.favorite = $0.favorite || item.favorite
                    $0.pinboards += item.pinboards.filter { [current = $0.pinboards] in !current.contains($0) }
                    if $0.title == nil { $0.title = item.title }
                }
                continue
            }
            let size = item.bytes ?? 0
            if !item.pinned {
                let age = rules.now.timeIntervalSince(item.date)
                let tooOld = rules.maxAge.map { age > $0 } ?? false
                    || (item.kind == .image && rules.imageMaxAge.map { age > $0 } ?? false)
                if tooOld || (rules.limit > 0 && loose >= rules.limit)
                    || (item.kind == .image && images >= rules.maxImages)
                    || (rules.maxBytes > 0 && size > 0 && bytes + size > rules.maxBytes) {
                    outside.insert(item.id)
                    continue
                }
                loose += 1
                if item.kind == .image { images += 1 }
            }
            bytes += size
            items.append(item)
            byID.insert(item.id)
            digests[item.digest] = item.id
            added.insert(item.id)
        }
        items.sort { $0.date > $1.date }
        let unlimit = rules.maxBytes > 0 && bytes > rules.maxBytes && !added.isEmpty
        return (added, present, outside, unlimit)
    }
}

// MARK: - Export and import

/// A converted backup item whose attachments have yet to be written.
private struct Candidate {
    var item: ClipItem
    /// Name in history and content source.
    var files: [(name: String, load: @Sendable () -> Data?)] = []
}

extension ClipboardHistory {
    /// Writes history to a plaintext .zip. Returns the number exported and the number of sensitive items excluded.
    func exportBackup(to destination: URL, includeSensitive: Bool) async throws -> (items: Int, skippedSensitive: Int) {
        guard locked == nil else { throw ClipBackupError.locked }
        let work = try ClipBackup.workFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let root = work.appendingPathComponent("Beiral Backup", isDirectory: true)
        let attachments = root.appendingPathComponent("anexos", isDirectory: true)
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)

        let snapshot = library, read = attachmentReader
        // Reading, decrypting, and writing hundreds of images must not stall the interface.
        return try await Task.detached(priority: .utility) {
            let done = try Self.write(snapshot, attachments: read, includeSensitive: includeSensitive, into: root)
            // Builds in the private folder first: the destination changes only when the .zip is ready.
            let zip = work.appendingPathComponent("backup.zip")
            try ClipBackup.ditto(["-c", "-k", "--keepParent", root.path, zip.path])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zip.path)
            try ClipBackup.move(zip, to: destination)
            return done
        }.value
    }

    private nonisolated static func write(_ snapshot: ClipLibrary, attachments read: @Sendable (String) -> Data?,
                                          includeSensitive: Bool, into root: URL) throws -> (items: Int, skippedSensitive: Int) {
        let ids = Dictionary(uniqueKeysWithValues: snapshot.pinboards.enumerated().map { ($1.id, "p\($0)") })
        var out: [ClipBackupManifest.Item] = []
        var skipped = 0
        for item in snapshot.items {
            if item.sensitive != nil, !includeSensitive { skipped += 1; continue }
            func save(_ data: Data?, _ suffix: String) throws -> String? {
                guard let data else { return nil }
                let relative = "anexos/\(item.id.uuidString)-\(suffix)"
                try data.write(to: root.appendingPathComponent(relative))
                return relative
            }
            let formatting = item.richFile.flatMap(read).flatMap { ClipRich(encoded: $0) }
            let entry = ClipBackupManifest.Item(
                uuid: item.id, kind: item.kind.rawValue,
                text: item.kind == .file ? item.paths.joined(separator: "\n") : item.text,
                title: item.title, createdAt: item.date, sourceAppBundleID: item.app, sourceAppName: item.appName,
                isFavorite: item.favorite, pinboardIDs: item.pinboards.compactMap { ids[$0] },
                linkTitle: item.linkTitle, ocrText: item.ocr, sensitiveKind: item.sensitive,
                imageFile: try save(item.imageFile.flatMap(read), "imagem"), rtfFile: try save(formatting?.rtf, "formatacao.rtf"),
                htmlFile: try save(formatting?.html, "formatacao.html"),
                linkImageFile: try save(item.linkImage.flatMap(read), "previa-link"))
            // The image is missing from disk: the item is unusable without it.
            if item.kind == .image, entry.imageFile == nil { continue }
            out.append(entry)
        }
        let manifest = ClipBackupManifest(
            exportedAt: Date(),
            pinboards: snapshot.pinboards.map { .init(id: ids[$0.id] ?? "", name: $0.name, colorHex: $0.hex, createdAt: nil) },
            items: out)
        try ClipBackupManifest.encoder.encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
        return (out.count, skipped)
    }

    /// Merges a compatible history backup. Requires history saved on disk; otherwise imported items would vanish on
    /// quit. Importing the same file again creates no duplicates.
    func importBackup(_ zip: URL, progress: @escaping (Double) -> Void = { _ in }) async throws -> ClipImportSummary {
        guard locked == nil else { throw ClipBackupError.locked }
        guard enabled, isPersisting else { throw ClipBackupError.needsDisk }
        guard !importing else { throw ClipBackupError.busy }
        importing = true
        defer { importing = false; saveSoon() }
        let asked = generation

        let opened = try await Task.detached(priority: .utility) { try ClipBackup.open(zip) }.value
        defer { opened.close() }
        var summary = ClipImportSummary()
        let boards = opened.manifest.pinboards.map { ($0.id, ClipPinboard(name: $0.name, color: $0.colorHex)) }
        let boardIDs = Dictionary(boards.map { ($0.0, $0.1.id) }, uniquingKeysWith: { a, _ in a })

        var candidates: [Candidate] = []
        let total = max(opened.manifest.items.count, 1)
        for (index, entry) in opened.manifest.items.enumerated() {
            let root = opened.root, rules = importSensitiveRules, reading = readsImages
            let made = await Task.detached(priority: .utility) {
                Self.candidate(entry, in: root, boards: boardIDs, sensitive: rules, keepsOCR: reading)
            }.value
            switch made {
            case .success(let candidate): candidates.append(candidate)
            case .failure(.sensitive): summary.skippedSensitive += 1
            case .failure(.broken): summary.failed += 1
            }
            if index % 20 == 0 { progress(Double(index) / Double(total) * 0.5) }
        }
        guard asked == generation else { return ClipImportSummary() }

        // Writes attachments only for items that will be imported.
        var preview = library
        let plan = preview.merge(candidates.map(\.item), pinboards: boards.map(\.1), rules: importRules)
        var written: Set<UUID> = []
        for (index, candidate) in candidates.enumerated() {
            var ok = true
            if plan.added.contains(candidate.item.id) {
                for file in candidate.files {
                    let load = file.load
                    guard let data = await Task.detached(priority: .utility, operation: { load() }).value,
                          asked == generation, storeAttachment(data, as: file.name) else { ok = false; break }
                }
            }
            if !ok { summary.failed += 1 } else if plan.added.contains(candidate.item.id) { written.insert(candidate.item.id) }
            if index % 20 == 0 { progress(0.5 + Double(index) / Double(total) * 0.5) }
        }
        // Clearing history or disabling disk storage midway cancels the import.
        guard asked == generation, isPersisting else { return ClipImportSummary() }
        // Also includes duplicates of items already in history or just written, never items excluded by the plan (their
        // attachments do not exist).
        let have = library.items + candidates.map(\.item).filter { written.contains($0.id) }
        let digests = Set(have.map(\.digest)), known = Set(have.map(\.id))
        let accepted = candidates.map(\.item).filter {
            written.contains($0.id) || (!plan.added.contains($0.id) && !plan.outside.contains($0.id)
                && (digests.contains($0.digest) || known.contains($0.id)))
        }
        let result = mergeImported(accepted, pinboards: boards.map(\.1))
        summary.added = result.added.count
        summary.alreadyPresent = result.alreadyPresent
        summary.outsideLimits = plan.outside.count + result.outside.count
        summary.spaceUnlimited = result.unlimitSpace
        progress(1)
        return summary
    }

    private enum Rejected: Error { case sensitive, broken }

    private nonisolated static func candidate(_ entry: ClipBackupManifest.Item, in root: URL, boards: [String: UUID],
                                              sensitive rules: (categories: SensitiveCategories?, skips: Bool, expiry: Int?),
                                              keepsOCR: Bool) -> Result<Candidate, Rejected> {
        let pinned = entry.isFavorite || entry.pinboardIDs.contains { boards[$0] != nil }
        let content: ClipPasteboard.Content
        var files: [(name: String, load: @Sendable () -> Data?)] = []
        var bytes = 0
        var image: (width: Int, height: Int, file: String)?

        switch entry.kind {
        case "image":
            guard let url = ClipBackupSafety.attachment(entry.imageFile, in: root), let data = try? Data(contentsOf: url)
            else { return .failure(.broken) }
            let png = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            let heic = data.dropFirst(4).starts(with: Data("ftyp".utf8))
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
                  png || heic else { return .failure(.broken) }
            content = .image(png: data, width: w, height: h)
            let name = "\(ClipPasteboard.digest(content)).\(heic ? "heic" : "png")"
            image = (w, h, name)
            bytes += data.count
            files.append((name, { try? Data(contentsOf: url) }))
        case "file":
            let paths = entry.text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }
            guard !paths.isEmpty else { return .failure(.broken) }
            content = .files(paths)
        default:
            guard !entry.text.isEmpty, entry.text.utf8.count <= ClipPasteboard.maxTextBytes else { return .failure(.broken) }
            content = .text(entry.text)
        }

        var item = ClipPasteboard.item(content, app: entry.sourceAppBundleID, appName: entry.sourceAppName, date: entry.createdAt)
        item.id = entry.uuid
        item.title = entry.title.flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }
        item.favorite = entry.isFavorite
        item.pinboards = entry.pinboardIDs.compactMap { boards[$0] }
        if let image { (item.imageFile, item.width, item.height) = (image.file, image.width, image.height) }

        // Sensitive data rules also apply to imported content.
        if item.kind == .text || item.kind == .link {
            var kind = entry.sensitiveKind.flatMap(SensitiveKind.init(rawValue:))
            if kind == nil, let categories = rules.categories { kind = SensitiveDetector.detect(item.text, categories: categories) }
            if let kind {
                if rules.skips, !pinned { return .failure(.sensitive) }
                item.sensitive = kind.rawValue
                if let seconds = rules.expiry, kind != .password, !pinned {
                    item.expiresAt = Date().addingTimeInterval(TimeInterval(seconds))
                }
            }
        }
        if keepsOCR, item.kind == .image, let text = entry.ocrText,
           !(rules.categories.map { ClipOCR.containsSensitive(text, categories: $0) } ?? false) {
            (item.ocr, item.ocrDone) = (text, true)
        }

        if item.kind == .text || item.kind == .color || item.kind == .link {
            func read(_ path: String?) -> Data? {
                ClipBackupSafety.attachment(path, in: root)
                    .flatMap { try? Data(contentsOf: $0) }.flatMap { $0.count <= ClipPasteboard.maxRichBytes ? $0 : nil }
            }
            if let data = ClipRich(rtf: read(entry.rtfFile), html: read(entry.htmlFile))?.encoded {
                let name = ClipRich.fileName(data)
                item.richFile = name
                bytes += data.count
                files.append((name, { data }))
            }
        }
        if item.kind == .link, item.sensitive == nil {
            item.linkTitle = entry.linkTitle
            if let url = ClipBackupSafety.attachment(entry.linkImageFile, in: root), let data = try? Data(contentsOf: url) {
                let name = ClipRich.fileName(data).replacingOccurrences(of: ".formato", with: ".previa")
                item.linkImage = name
                bytes += data.count
                files.append((name, { data }))
            }
            if item.linkTitle != nil || item.linkImage != nil { item.linkDone = true }
        }
        item.bytes = bytes > 0 ? bytes : nil
        return .success(Candidate(item: item, files: files))
    }
}
