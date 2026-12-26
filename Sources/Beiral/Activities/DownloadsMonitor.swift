import AppKit
import SwiftUI

/// Como um download em andamento aparece ao lado do notch.
enum DownloadStyle: String, CaseIterable, Identifiable {
    case ring, file, bar
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ring: String(localized: "Ring")
        case .file: String(localized: "File")
        case .bar: String(localized: "Bar")
        }
    }
    var caption: String {
        switch self {
        case .ring: String(localized: "Ring and percentage")
        case .file: String(localized: "File icon and time remaining")
        case .bar: String(localized: "Progress bar")
        }
    }
}

/// Estimativa de quanto falta, pelo avanço dos últimos segundos.
struct DownloadRate {
    private var samples: [(date: Date, fraction: Double)] = []
    static let window: TimeInterval = 15

    mutating func remaining(_ fraction: Double, at now: Date) -> TimeInterval? {
        // Recomeçou (outro download com o mesmo nome): o histórico não vale mais.
        if let last = samples.last, fraction < last.fraction { samples = [] }
        samples.append((now, fraction))
        samples.removeAll { now.timeIntervalSince($0.date) > Self.window }
        guard let first = samples.first else { return nil }
        let time = now.timeIntervalSince(first.date), gained = fraction - first.fraction
        guard time >= 2, gained > 0 else { return nil }
        return (1 - fraction) / (gained / time)
    }

    static func text(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        if s < 60 { return "\(max(s, 1)) s" }
        let m = Int((Double(s) / 60).rounded())
        return m < 60 ? String(localized: "\(m) min") : String(localized: "\(m / 60) h \(m % 60) min")
    }
}

/// Acompanha downloads em andamento na pasta Downloads (Safari, Chrome, Firefox, Arc, Edge…)
/// pelos arquivos temporários que cada navegador cria.
@MainActor
final class DownloadsMonitor {
    static let shared = DownloadsMonitor()
    nonisolated private static let exts: Set<String> = ["crdownload", "download", "part", "opdownload", "partial"]

    private var timer: Timer?
    private var watch: DispatchSourceFileSystemObject?
    /// Parciais vistos andando: quando um some, procura o arquivo pronto. Vale para cada download, não só o da tela.
    private var tracked: [URL: Partial] = [:]
    private var rates: [String: DownloadRate] = [:]
    private var scanning = false

    nonisolated private static var downloadsDir: URL? { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first }

    /// Em repouso não há timer: uma fonte de eventos na pasta Downloads acorda a varredura quando entra ou sai um arquivo.
    /// O ciclo de 1,5 s só roda enquanto há um download em andamento.
    func start() {
        guard watch == nil, !opening, let dir = Self.downloadsDir else { return }
        opening = true
        // O open() em ~/Downloads pode esperar o aviso de permissão do macOS: nunca na thread principal.
        DispatchQueue.global(qos: .utility).async {
            let fd = open(dir.path, O_EVTONLY)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.opening = false
                guard fd >= 0 else { return }
                // Foi desligado enquanto esperava a permissão: não monta a fonte.
                guard Preferences.liveActivitiesEnabled, UserDefaults.standard.bool(forKey: Pref.laDownloads), self.watch == nil else { close(fd); return }
                let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
                src.setEventHandler { MainActor.assumeIsolated { DownloadsMonitor.shared.poll() } }
                src.setCancelHandler { close(fd) }
                src.resume()
                self.watch = src
                self.poll()
            } }
        }
    }
    private var opening = false
    private var rescan = false

    func stop() {
        watch?.cancel(); watch = nil
        stopTimer()
        tracked = [:]
        rates = [:]
        LiveActivityService.shared.remove("download")
        LiveActivityService.shared.remove("download-done")
    }

    /// `interval` curto com download andando; longo enquanto só há um parcial parado (retomar
    /// escreve num arquivo que já existe e não dispara o evento da pasta).
    private func startTimer(every interval: TimeInterval = 1.5) {
        if timer?.timeInterval == interval { return }
        stopTimer()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = interval / 3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }

    struct Found: Equatable { var name: String; var bytes: Int64; var fraction: Double? }

    /// Um temporário de navegador. Os números de arquivo (inode) sobrevivem ao "renomear para o nome final",
    /// inclusive quando o nome muda por completo (o "Não confirmado 123.crdownload" do Chrome).
    struct Partial: Equatable { var url: URL; var name: String; var inodes: Set<UInt64> }

    private struct Scan { var found: Found?; var active: [Partial]; var gone: [URL]; var done: [URL]; var idle: TimeInterval? }

    private func poll() {
        guard Preferences.liveActivitiesEnabled, UserDefaults.standard.bool(forKey: Pref.laDownloads) else { return }
        // Evento durante uma varredura: refaz ao terminar (senão um .crdownload novo ficaria sem aparecer).
        if scanning { rescan = true; return }
        scanning = true
        let known = Array(tracked.values)
        DispatchQueue.global(qos: .utility).async {
            guard let dir = Self.downloadsDir else { return }
            let found = Self.scan(dir)
            let gone = known.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
            let result = Scan(found: found, active: Self.partials(dir), gone: gone.map(\.url),
                              done: gone.compactMap { Self.finished($0, in: dir) },
                              idle: found == nil ? Self.idleInterval(dir) : nil)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.apply(result) } }
        }
    }

    private func apply(_ scan: Scan) {
        scanning = false
        guard watch != nil else { return }   // desligado enquanto a varredura rodava
        for url in scan.gone {
            if let name = tracked.removeValue(forKey: url)?.name { rates[name] = nil }
        }
        for p in scan.active { tracked[p.url] = p }
        let service = LiveActivityService.shared
        if let f = scan.found {
            startTimer()
            let detail = f.fraction.map { "\(Int(($0 * 100).rounded()))%" }
                ?? ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file)
            var activity = Self.activity(name: f.name, progress: f.fraction, detail: detail)
            if let fraction = f.fraction {
                var rate = rates[f.name] ?? DownloadRate()
                activity.eta = rate.remaining(fraction, at: Date()).map(DownloadRate.text)
                rates[f.name] = rate
            }
            service.post(activity)
        } else {
            service.remove("download")
            // Inclui o parcial que já estava parado quando o app abriu.
            if let interval = scan.idle { startTimer(every: interval) } else { stopTimer() }
        }
        // Só há "Concluído" quando o arquivo pronto existe: download cancelado some sem aviso falso.
        for url in scan.done { announceDone(url) }
        // Só depois de atualizar `tracked`: antes, a nova varredura partia da lista velha (aviso perdido ou em dobro).
        // Um parcial que sumiu enquanto esta rodava também pede outra, senão o aviso esperaria o próximo download.
        if rescan || scan.active.contains(where: { !FileManager.default.fileExists(atPath: $0.url.path) }) {
            rescan = false
            poll()
        }
    }

    /// Cartão com "Mostrar no Finder", ou só "Concluído" ao lado do notch.
    func announceDone(_ url: URL) {
        let d = UserDefaults.standard
        let card = d.bool(forKey: Pref.downloadCard)
        LiveActivityService.shared.post(
            LiveActivity(id: "download-done", kind: .download, symbol: "checkmark.circle.fill", tint: .green,
                         title: url.lastPathComponent, detail: String(localized: "Completed"), progress: nil, priority: 35,
                         card: card ? .download(url, reveal: d.bool(forKey: Pref.downloadReveal)) : nil),
            duration: card ? 7 : 4)
    }

    /// Temporários andando agora (mexidos há menos de 20 s), de todos os navegadores.
    nonisolated static func partials(_ dir: URL, now: Date = Date()) -> [Partial] {
        items(dir).compactMap { url in
            guard now.timeIntervalSince(modified(url)) < 20 else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            // O pacote .download do Safari guarda o arquivo dentro: é o de dentro que vai para a pasta.
            let inodes = Set([url, url.appendingPathComponent(name)].compactMap(inode))
            return Partial(url: url, name: name, inodes: inodes)
        }
    }

    /// O arquivo pronto de um temporário que sumiu: o mesmo arquivo com outro nome ou, na falta, o nome esperado.
    nonisolated static func finished(_ partial: Partial, in dir: URL) -> URL? {
        let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        let ready = all.filter { !exts.contains($0.pathExtension.lowercased()) }
        if let same = ready.first(where: { inode($0).map(partial.inodes.contains) ?? false }) { return same }
        // Arquivo vazio com o nome certo é o lugar guardado pelo Firefox, não o download.
        return ready.first { $0.lastPathComponent == partial.name && ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil) != 0 }
    }

    nonisolated private static func inode(_ url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? UInt64
    }

    nonisolated private static func items(_ dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { exts.contains($0.pathExtension.lowercased()) }
    }

    nonisolated private static func modified(_ url: URL) -> Date {
        var date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        // Pacote .download do Safari: reescrever o Info.plist não muda a data da pasta.
        if let d = try? url.appendingPathComponent("Info.plist").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d > date { date = d }
        return date
    }

    /// Há um parcial mexido na última hora (o mais provável de ser retomado).
    nonisolated static func idleInterval(_ dir: URL, now: Date = Date()) -> TimeInterval? {
        if hasPartials(dir, now: now) { return 8 }
        // Parado há mais de uma hora ainda pode ser retomado, e retomar não dispara o evento da pasta.
        return items(dir).isEmpty ? nil : 60
    }

    nonisolated static func hasPartials(_ dir: URL, now: Date = Date()) -> Bool {
        // A mesma data do `scan`: no Safari, um pacote antigo pode ter sido escrito há pouco.
        items(dir).contains { now.timeIntervalSince(modified($0)) < 3600 }
    }

    static func activity(name: String, progress: Double?, detail: String) -> LiveActivity {
        LiveActivity(id: "download", kind: .download, symbol: "arrow.down.circle.fill", tint: .cyan,
                     title: name, detail: detail, progress: progress, priority: 20)
    }

    /// Procura o arquivo temporário alterado mais recentemente (parado há mais de 20 s não conta).
    nonisolated static func scan(_ dir: URL, now: Date = Date()) -> Found? {
        var best: (url: URL, date: Date)?
        for url in items(dir) {
            let date = modified(url)
            guard now.timeIntervalSince(date) < 20 else { continue }
            if best == nil || date > best!.date { best = (url, date) }
        }
        guard let (url, _) = best else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        // Safari guarda os totais no Info.plist do pacote .download.
        let plist = url.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: plist),
           let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let total = (d["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.doubleValue, total > 0 {
            let got = (d["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.doubleValue ?? 0
            return Found(name: name, bytes: Int64(got), fraction: min(got / total, 1))
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        return Found(name: name, bytes: Int64(size), fraction: nil)
    }
}
