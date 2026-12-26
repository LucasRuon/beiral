import Foundation

struct LyricLine: Equatable, Sendable {
    let time: Double
    let text: String
}

/// Lyrics in LRC format ("[mm:ss.xx] text"), with no dependencies.
enum LRC {
    /// Lines in time order. A line with multiple timestamps is repeated; metadata ("[ar:…]") is ignored.
    static func parse(_ text: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw)
            var times: [Double] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close].split(separator: ":")
                guard tag.count == 2, let m = Int(tag[0]), let s = Double(tag[1]), m >= 0, s >= 0 else { break }
                times.append(Double(m) * 60 + s)
                rest = rest[rest.index(after: close)...]
            }
            let line = rest.trimmingCharacters(in: .whitespaces)
            out += times.map { LyricLine(time: $0, text: line) }
        }
        return out.sorted { $0.time < $1.time }
    }

    /// Index of the line being sung at `position`; `nil` before the first.
    static func index(at position: Double, in lines: [LyricLine]) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= position { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }
}

/// Fetch synced lyrics from LRCLIB (lrclib.net, community database, no account or key). Only when enabled and the
/// player is visible; send only title, artist, album and duration.
@MainActor
final class LyricsService: ObservableObject {
    static let shared = LyricsService()

    enum State: Equatable {
        case idle, loading, none, failed
        case found([LyricLine])
        var lines: [LyricLine]? { if case .found(let l) = self { l } else { nil } }
    }

    struct Query: Equatable, Hashable, Sendable {
        var title, artist, album: String
        var duration: Int
        init?(_ t: NowPlayingService.Track) {
            let title = t.title.trimmingCharacters(in: .whitespaces), artist = t.artist.trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty, !artist.isEmpty else { return nil }
            self.title = title; self.artist = artist; album = t.album
            duration = t.duration.isFinite && t.duration > 0 && t.duration < 86_400 ? Int(t.duration.rounded()) : 0
        }
    }

    @Published private(set) var state: State = .idle
    private var query: Query?
    private var task: Task<Void, Never>?
    private var cache: [Query: State] = [:]
    private let fetch: @Sendable (Query) async -> State

    init(fetch: @escaping @Sendable (Query) async -> State = LyricsService.fetchRemote) { self.fetch = fetch }

    private nonisolated static let musicApps: Set<String> = [
        "com.apple.Music", "com.spotify.client", "com.tidal.desktop", "com.deezer.deezer-desktop", "com.amazon.music",
    ]

    /// Outside music apps (browsers, video players), only send tracks with an album: videos, lessons and meeting
    /// recordings do not report one, and their titles must not leave the app.
    nonisolated static func mayLookUp(_ track: NowPlayingService.Track, from source: NowPlayingService.Source?) -> Bool {
        !track.album.trimmingCharacters(in: .whitespaces).isEmpty || source.map { musicApps.contains($0.rawValue) } == true
    }

    /// The visible track (`nil`: option disabled or nothing playing).
    func load(_ track: NowPlayingService.Track?, from source: NowPlayingService.Source?) {
        let q = track.flatMap { Self.mayLookUp($0, from: source) ? Query($0) : nil }
        guard q != query else {
            if state == .failed, let q { start(q) }   // reopening the notch retries
            return
        }
        query = q
        task?.cancel()
        guard let q else { state = .idle; return }
        if let c = cache[q] { state = c } else { start(q) }
    }

    private func start(_ q: Query) {
        state = .loading
        task?.cancel()
        task = Task { [fetch] in
            // Skipping several tracks in a row must not trigger a lookup for each track.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let result = await fetch(q)
            guard !Task.isCancelled, self.query == q else { return }
            if result != .failed {
                if self.cache.count >= 50 { self.cache.removeAll() }
                self.cache[q] = result
            }
            self.state = result
        }
    }

    nonisolated static func url(_ path: String, _ items: [(String, String)]) -> URL? {
        var c = URLComponents(string: "https://lrclib.net/api/\(path)")
        c?.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        // The server reads "+" in a query as a space.
        let plus = c?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        c?.percentEncodedQuery = plus
        return c?.url
    }

    private struct Entry: Decodable {
        let duration: Double?
        let syncedLyrics: String?
    }

    /// First search result with synced lyrics and a similar duration (if duration is unknown, the first with lyrics).
    nonisolated static func pick(search data: Data, duration: Int) -> [LyricLine]? {
        guard let list = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        for e in list where duration == 0 || abs((e.duration ?? 0) - Double(duration)) <= 3 {
            let lines = LRC.parse(e.syncedLyrics ?? "")
            if !lines.isEmpty { return lines }
        }
        return []
    }

    @Sendable nonisolated static func fetchRemote(_ q: Query) async -> State {
        var exact = [("track_name", q.title), ("artist_name", q.artist)]
        if !q.album.isEmpty { exact.append(("album_name", q.album)) }
        if q.duration > 0 { exact.append(("duration", String(q.duration))) }
        do {
            if let u = url("get", exact), let (data, code) = try await get(u), code == 200,
               let e = try? JSONDecoder().decode(Entry.self, from: data) {
                let lines = LRC.parse(e.syncedLyrics ?? "")
                if !lines.isEmpty { return .found(lines) }
            }
            try Task.checkCancellation()
            // Album or duration differs from the database: retry with title and artist only.
            guard let u = url("search", [("track_name", q.title), ("artist_name", q.artist)]),
                  let (data, code) = try await get(u), code == 200,
                  let lines = pick(search: data, duration: q.duration) else { return .failed }
            return lines.isEmpty ? .none : .found(lines)
        } catch { return .failed }
    }

    /// No disk cache: the URL contains the song name.
    private nonisolated static let session = URLSession(configuration: .ephemeral)

    private nonisolated static func get(_ url: URL) async throws -> (Data, Int)? {
        var r = URLRequest(url: url, timeoutInterval: 10)
        // Generic name: URLSession's default would include the app name and system version.
        r.setValue("lyrics-client", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: r)
        guard let code = (response as? HTTPURLResponse)?.statusCode else { return nil }
        return (data, code)
    }
}
