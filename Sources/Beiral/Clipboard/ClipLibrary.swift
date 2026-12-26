import Foundation

/// History item type, used for filtering and card color.
enum ClipKind: String, Codable, CaseIterable, Identifiable {
    case text, link, color, image, file
    var id: String { rawValue }
    var title: String {
        switch self {
        case .text: String(localized: "Text")
        case .link: String(localized: "Link")
        case .color: String(localized: "Color")
        case .image: String(localized: "Image")
        case .file: String(localized: "File")
        }
    }
    var plural: String {
        switch self {
        case .text: String(localized: "Texts")
        case .link: String(localized: "Links")
        case .color: String(localized: "Colors")
        case .image: String(localized: "Images")
        case .file: String(localized: "Files")
        }
    }
    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "link"
        case .color: "paintpalette"
        case .image: "photo"
        case .file: "doc"
        }
    }

    /// Copied text containing only a link or color gets its own card type.
    static func of(_ text: String) -> ClipKind {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if RGBA(s) != nil { return .color }
        if s.count < 4000, !s.contains(where: \.isWhitespace), let url = URL(string: s), let scheme = url.scheme?.lowercased() {
            if ["http", "https"].contains(scheme), url.host()?.isEmpty == false { return .link }
            if scheme == "mailto", s.contains("@") { return .link }
        }
        return .text
    }
}

/// Color written as `#RGB`, `#RRGGBB`, `#RRGGBBAA`, `rgb()`, or `rgba()`.
struct RGBA: Equatable {
    var r, g, b, a: Double

    init?(_ s: String) {
        if s.hasPrefix("#") {
            var hex = String(s.dropFirst())
            guard hex.allSatisfy(\.isHexDigit) else { return nil }
            if hex.count == 3 {
                // "#123" is usually a task number, not a color.
                guard hex.contains(where: \.isLetter) else { return nil }
                hex = hex.map { "\($0)\($0)" }.joined()
            }
            guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
            let n = hex.count == 8 ? v : v << 8 | 0xFF
            (r, g, b, a) = (Double(n >> 24 & 0xFF) / 255, Double(n >> 16 & 0xFF) / 255, Double(n >> 8 & 0xFF) / 255, Double(n & 0xFF) / 255)
            return
        }
        let low = s.lowercased()
        guard low.count < 40, low.hasSuffix(")"), low.hasPrefix("rgb(") || low.hasPrefix("rgba("), let open = low.firstIndex(of: "(") else { return nil }
        let parts = low[low.index(after: open)...].dropLast().split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 3 || parts.count == 4, parts.allSatisfy({ $0 != nil }) else { return nil }
        let v = parts.compactMap { $0 }
        guard v.prefix(3).allSatisfy({ (0...255).contains($0) }), v.count == 3 || (0...1).contains(v[3]) else { return nil }
        (r, g, b, a) = (v[0] / 255, v[1] / 255, v[2] / 255, v.count == 4 ? v[3] : 1)
    }

    /// Dark backgrounds need light text.
    var isDark: Bool { 0.299 * r + 0.587 * g + 0.114 * b < 0.55 }
}

struct ClipItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: ClipKind
    /// Text, link, or color. Empty for images and files.
    var text = ""
    var paths: [String] = []
    /// Image filename (on disk when history is saved, otherwise in memory).
    var imageFile: String?
    /// Text formatting file (RTF and HTML), stored alongside images.
    var richFile: String?
    var width = 0
    var height = 0
    /// Identifies content: copying the same content again does not create another item.
    var digest: String
    var app: String?
    var appName: String?
    /// The source as shown. The name saved for the iPhone's clipboard never changes with the interface language.
    var sourceName: String? { app == ClipPasteboard.remoteSource ? String(localized: "iPhone or iPad") : appName }
    var date = Date()
    var copies = 1
    var favorite = false
    /// Format through 0.55 (one category per item). Read only: converted to a pinboard in `ClipLibrary.init(from:)`.
    var category: UUID?
    var boards: [UUID]?
    /// Name set with "Rename".
    var title: String?
    /// Text read from the image (OCR), for search and preview.
    var ocr: String?
    /// The image has already been scanned, even if no text was found.
    var ocrDone: Bool?
    var linkTitle: String?
    /// File containing the link preview image.
    var linkImage: String?
    var linkDone: Bool?
    /// Storage used by the item's files, for the storage limit.
    var bytes: Int?
    /// `SensitiveKind` for passwords, keys, cards, or identity documents: displayed hidden.
    var sensitive: String?
    /// When sensitive data is automatically deleted.
    var expiresAt: Date?

    /// Sensitive data cannot be edited: the editor would expose it and lose its deletion deadline.
    var isEditable: Bool { sensitive == nil && (kind == .text || kind == .link || kind == .color) }
    var sensitiveKind: SensitiveKind? { sensitive.flatMap(SensitiveKind.init(rawValue:)) }
    /// Text safe to display on screen.
    var shownText: String { sensitiveKind.map { SensitiveDetector.masked(text, kind: $0) } ?? text }
    /// Pinboards containing the item.
    var pinboards: [UUID] {
        get { boards ?? [] }
        set { boards = newValue.isEmpty ? nil : newValue }
    }
    /// Favorites and pinboard items survive limits and "Clear history".
    var pinned: Bool { favorite || boards != nil }

    /// The item's files stored outside the index.
    var dataFiles: [String] { [imageFile, richFile, linkImage].compactMap { $0 } }

    var fileNames: String { paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") }
}

/// A named, colored collection. An item can belong to several.
struct ClipPinboard: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// If no color was chosen (legacy categories), derives one from the identifier.
    var color: String?

    /// Pinboard colors.
    static let palette: [(hex: String, name: String)] = [
        ("#FF453A", String(localized: "Red")), ("#FF9F0A", String(localized: "Orange")), ("#FFD60A", String(localized: "Yellow")), ("#32D74B", String(localized: "Green")),
        ("#64D2FF", String(localized: "Light Blue")), ("#0A84FF", String(localized: "Blue")), ("#BF5AF2", String(localized: "Purple")), ("#FF375F", String(localized: "Pink")), ("#8E8E93", String(localized: "Gray")),
    ]
    var hex: String { color.flatMap { RGBA($0) == nil ? nil : $0 } ?? Self.palette[Int(id.uuid.0) % Self.palette.count].hex }
}

/// How long an unpinned item is kept.
enum ClipRetention: String, CaseIterable, Identifiable {
    case day, week, month, forever
    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: String(localized: "1 day")
        case .week: String(localized: "7 days")
        case .month: String(localized: "30 days")
        case .forever: String(localized: "Forever")
        }
    }
    var maxAge: TimeInterval? {
        switch self {
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        case .forever: nil
        }
    }
}

/// What to do when copied content is sensitive data.
enum SensitiveAction: String, CaseIterable, Identifiable {
    case mask, expire, skip
    static let defaultSeconds = 300
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mask: String(localized: "hide.masked", defaultValue: "Hide")
        case .expire: String(localized: "Hide and delete later")
        case .skip: String(localized: "Don’t save")
        }
    }
}

/// History itself, without accessing disk or the clipboard.
struct ClipLibrary: Codable, Equatable {
    var items: [ClipItem] = []
    var pinboards: [ClipPinboard] = []

    init(items: [ClipItem] = [], pinboards: [ClipPinboard] = []) {
        (self.items, self.pinboards) = (items, pinboards)
    }

    /// On disk, pinboards still use their old name, `categories`.
    private enum CodingKeys: String, CodingKey { case items, pinboards = "categories" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decode([ClipItem].self, forKey: .items)
        pinboards = try values.decode([ClipPinboard].self, forKey: .pinboards)
        for i in items.indices {
            guard let old = items[i].category else { continue }
            if !items[i].pinboards.contains(old) { items[i].pinboards.append(old) }
            items[i].category = nil
        }
    }

    /// Merges memory-only items into saved history: duplicate content keeps selections made on either side.
    mutating func unite(_ memory: ClipItem) {
        insert(memory)
        items[0].favorite = items[0].favorite || memory.favorite
        items[0].pinboards += memory.pinboards.filter { !items[0].pinboards.contains($0) }
        if let title = memory.title { items[0].title = title }
        if items[0].pinned { items[0].expiresAt = nil }
    }

    /// Moves to the front. Duplicate content keeps its identity, name, favorite status, and pinboards.
    mutating func insert(_ new: ClipItem) {
        var item = new
        if let i = items.firstIndex(where: { $0.digest == new.digest }) {
            let old = items.remove(at: i)
            item.id = old.id
            item.favorite = old.favorite
            item.boards = old.boards
            item.title = old.title
            item.imageFile = old.imageFile ?? new.imageFile
            // Retains text already read from the image and metadata fetched for the link.
            if old.imageFile != nil { (item.width, item.height, item.bytes) = (old.width, old.height, old.bytes) }
            (item.ocr, item.ocrDone) = (old.ocr, old.ocrDone)
            if new.kind == .link {
                (item.linkTitle, item.linkImage, item.linkDone) = (old.linkTitle, old.linkImage, old.linkDone)
                if old.linkImage != nil { item.bytes = old.bytes }
            }
            item.copies = old.copies + 1
            if item.pinned { item.expiresAt = nil }
        }
        items.insert(item, at: 0)
    }

    /// Copies an item already in history again.
    mutating func touch(_ id: UUID, now: Date = Date()) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: i)
        item.copies += 1
        item.date = now
        items.insert(item, at: 0)
    }

    mutating func update(_ id: UUID, _ change: (inout ClipItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        // Favoriting an item or adding it to a category stops automatic deletion.
        if items[i].pinned { items[i].expiresAt = nil }
    }

    /// Hides content recognized by the detector without scheduling deletion: it was saved before the detector existed.
    mutating func maskSensitive(_ categories: SensitiveCategories = .all) {
        for i in items.indices where items[i].sensitive == nil && (items[i].kind == .text || items[i].kind == .link) {
            items[i].sensitive = SensitiveDetector.detect(items[i].text, categories: categories)?.rawValue
        }
    }

    /// Applies count (0 = unlimited), retention, and image limits. Changes only unpinned items. `held`: exempt from
    /// count limits, but not retention. `imageMaxAge` is image-only retention; `maxBytes` (0 = unlimited) limits stored
    /// files.
    mutating func prune(limit: Int, maxImages: Int, maxAge: TimeInterval?, imageMaxAge: TimeInterval? = nil,
                        maxBytes: Int = 0, held: Set<UUID> = [], now: Date = Date()) {
        var count = 0, images = 0
        items = items.filter { item in
            if item.pinned { return true }
            if let expiresAt = item.expiresAt, expiresAt <= now { return false }
            if let maxAge, now.timeIntervalSince(item.date) > maxAge { return false }
            if limit > 0, count >= limit, !held.contains(item.id) { return false }
            if item.kind == .image {
                if let imageMaxAge, now.timeIntervalSince(item.date) > imageMaxAge { return false }
                if images >= maxImages, !held.contains(item.id) { return false }
                images += 1
            }
            count += 1
            return true
        }
        enforce(maxBytes: maxBytes, held: held)
    }

    /// Above the limit, removes the oldest images first. If needed, removes attachments (formatting, preview images)
    /// from other items but keeps their text. Pinned items count toward the limit and stay unchanged; the newest item
    /// also stays.
    private mutating func enforce(maxBytes: Int, held: Set<UUID>) {
        var total = items.reduce(0) { $0 + ($1.bytes ?? 0) }
        guard maxBytes > 0, total > maxBytes else { return }
        let loose = items.dropFirst().reversed().filter { !$0.pinned && !held.contains($0.id) && ($0.bytes ?? 0) > 0 }
        var out: Set<UUID> = []
        for item in loose where item.kind == .image {
            guard total > maxBytes else { break }
            total -= item.bytes ?? 0
            out.insert(item.id)
        }
        for item in loose where item.kind != .image {
            guard total > maxBytes else { break }
            total -= item.bytes ?? 0
            edit(item.id) { ($0.richFile, $0.linkImage, $0.bytes) = (nil, nil, nil) }
        }
        items.removeAll { out.contains($0.id) }
    }

    /// Updates discovered item metadata (recognized text, preview) without treating it as a user choice.
    mutating func edit(_ id: UUID, _ change: (inout ClipItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    mutating func clearHistory() { items.removeAll { !$0.pinned } }

    mutating func removePinboard(_ id: UUID) {
        pinboards.removeAll { $0.id == id }
        for i in items.indices { items[i].pinboards.removeAll { $0 == id } }
    }

    /// An empty name creates nothing; an existing name returns the existing pinboard.
    @discardableResult
    mutating func addPinboard(_ name: String, color: String? = nil) -> ClipPinboard? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let same = pinboards.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) { return same }
        let board = ClipPinboard(name: name, color: color ?? ClipPinboard.palette[pinboards.count % ClipPinboard.palette.count].hex)
        pinboards.append(board)
        return board
    }

    /// Adds an item to a pinboard or removes it.
    mutating func pin(_ id: UUID, to board: UUID, _ on: Bool) {
        guard pinboards.contains(where: { $0.id == board }) else { return }
        update(id) {
            if !on { $0.pinboards.removeAll { $0 == board } }
            else if !$0.pinboards.contains(board) { $0.pinboards.append(board) }
        }
    }

    /// Item name; empty restores the default.
    mutating func rename(_ id: UUID, to name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        edit(id) { $0.title = name.isEmpty ? nil : name }
    }

    /// Replaces text in a text, link, or color item. Removes data tied to the old text (formatting, preview, sensitive
    /// flag); the caller reapplies the flag.
    mutating func setText(_ id: UUID, _ text: String) {
        edit(id) { item in
            guard item.kind == .text || item.kind == .link || item.kind == .color, item.text != text else { return }
            item.text = text
            item.kind = ClipKind.of(text)
            item.digest = ClipPasteboard.digest(.text(text))
            (item.richFile, item.linkTitle, item.linkImage, item.linkDone, item.bytes) = (nil, nil, nil, nil, nil)
            (item.sensitive, item.expiresAt) = (nil, nil)
        }
    }
}

/// What the Clipboard panel displays.
struct ClipFilter: Equatable {
    var query = ""
    var kind: ClipKind?
    var favorites = false
    var pinboard: UUID?

    func apply(_ items: [ClipItem], pinboards: [ClipPinboard] = []) -> [ClipItem] {
        let search = ClipSearch(query)
        let names = Dictionary(pinboards.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return items.filter { item in
            if let kind, item.kind != kind { return false }
            if favorites, !item.favorite { return false }
            if let pinboard, !item.pinboards.contains(pinboard) { return false }
            return search.isEmpty || search.matches(item, pinboards: item.pinboards.compactMap { names[$0] })
        }
    }
}
