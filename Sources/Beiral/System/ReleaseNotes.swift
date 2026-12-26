import Foundation

/// O que mudou em cada versão, escrito para quem usa. A primeira da lista é a versão deste app
/// (um teste compara com o Info.plist).
struct ReleaseNote: Identifiable, Equatable {
    struct Item: Identifiable, Equatable {
        let symbol: String
        let title: String
        let text: String
        var id: String { title }
    }
    let version: String
    let date: String
    let items: [Item]
    var id: String { version }

    static let all: [ReleaseNote] = [
        ReleaseNote(version: "1.0.0", date: "25/12/2026", items: [
            Item(symbol: "sparkles", title: String(localized: "Welcome to Beiral"),
                 text: String(localized: "Files, notes, history and the day’s activities in a handy area in the notch.")),
        ]),
    ]

    /// Versões ainda não vistas: as mais novas que `lastSeen` (sem registro, só a atual).
    static func unseen(since lastSeen: String?, in notes: [ReleaseNote] = all) -> [ReleaseNote] {
        guard let lastSeen else { return Array(notes.prefix(1)) }
        return notes.filter { AppVersion.isNewer($0.version, than: lastSeen) }
    }
}

enum AppVersion {
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Compara número a número ("0.10" é mais nova que "0.9"; "1.0" é igual a "1.0.0").
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

/// O que abrir sozinho quando o app inicia.
enum LaunchScreen: Equatable {
    case tour, news, nothing

    /// Primeira abertura neste Mac: o guia. Versão nova para quem já usava: as novidades, uma vez.
    static func pick(isFirstRun: Bool, lastSeen: String?, current: String) -> LaunchScreen {
        if isFirstRun { return .tour }
        guard let lastSeen else { return .news }
        return AppVersion.isNewer(current, than: lastSeen) ? .news : .nothing
    }
}
