import Darwin
import IOKit
import IOKit.ps
import SwiftUI

/// Contadores que só crescem (bytes por interface ou por disco), para tirar taxas entre duas leituras.
struct ByteCounters {
    var down: UInt64   // recebidos (rede) ou lidos (disco)
    var up: UInt64     // enviados (rede) ou gravados (disco)

    /// Bytes por segundo entre duas leituras, somando só o que existia nas duas: interface ou disco que
    /// aparece no meio não vira pico, e contador que volta atrás (reinício, estouro) conta como zero.
    static func rate(from old: [String: ByteCounters], to new: [String: ByteCounters], seconds: Double) -> (down: Double, up: Double) {
        guard seconds > 0 else { return (0, 0) }
        var down: UInt64 = 0, up: UInt64 = 0
        for (key, n) in new {
            guard let o = old[key] else { continue }
            if n.down >= o.down { down += n.down - o.down }
            if n.up >= o.up { up += n.up - o.up }
        }
        return (Double(down) / seconds, Double(up) / seconds)
    }

    /// "0 KB/s", "340 KB/s", "12.4 MB/s" ("12,4" in Portuguese).
    static func speed(_ bytesPerSecond: Double, language: AppLanguage = .current) -> String {
        let locale = language.locale
        let kb = bytesPerSecond / 1000
        if kb < 999.5 { return "\(Int(kb.rounded())) KB/s" }
        let mb = kb / 1000
        let text = mb < 99.95 ? String(format: "%.1f", locale: locale, mb) : "\(Int(mb.rounded()))"
        return mb < 999.5 ? "\(text) MB/s" : String(format: "%.1f GB/s", locale: locale, mb / 1000)
    }
}

/// Leituras do sistema usadas pelo Pulse.
enum SystemCounters {
    /// Placas físicas (Wi-Fi e Ethernet, "en*"): VPN, ponte e AirDrop repetiriam o mesmo tráfego.
    static func network() -> [String: ByteCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, u_int(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else { return [:] }
        var out: [String: ByteCounters] = [:]
        buffer.withUnsafeBytes { raw in
            var offset = 0
            // Só o começo comum das mensagens (tamanho, versão, tipo) é lido antes de saber o tipo.
            while offset + 4 <= length {
                let size = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size > 0 else { break }
                let type = Int32(raw.loadUnaligned(fromByteOffset: offset + 3, as: UInt8.self))
                if type == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(message.ifm_index), &name) != nil {
                        let id = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                        if id.hasPrefix("en") {
                            out[id] = ByteCounters(down: message.ifm_data.ifi_ibytes, up: message.ifm_data.ifi_obytes)
                        }
                    }
                }
                offset += size
            }
        }
        return out
    }

    static func disks() -> [String: ByteCounters] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var out: [String: ByteCounters] = [:]
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &id)
            guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            out[String(id)] = ByteCounters(down: (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0,
                                           up: (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0)
        }
        return out
    }

    /// Espaço do volume de inicialização, como o Finder mostra (conta o que o macOS pode liberar).
    static func diskSpace() -> (free: Double, total: Double)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage, total > 0 else { return nil }
        return (Double(free), Double(total))
    }
}

/// O que o Pulse sabe medir, na ordem em que aparece.
enum PulseMetric: String, CaseIterable, Identifiable {
    case cpu, gpu, memory, network, disk, battery
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: String(localized: "Memory")
        case .network: String(localized: "Network")
        case .disk: String(localized: "Disk")
        case .battery: String(localized: "Battery")
        }
    }
    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "cpu.fill"
        case .memory: "memorychip"
        case .network: "network"
        case .disk: "internaldrive"
        case .battery: "battery.75percent"
        }
    }
    static let defaults: [PulseMetric] = [.cpu, .memory, .network, .disk]

    /// A escolha gravada, na ordem fixa; vazia ou desconhecida volta ao padrão.
    static func chosen(_ saved: [String]?) -> [PulseMetric] {
        let set = Set(saved ?? [])
        let list = allCases.filter { set.contains($0.rawValue) }
        return list.isEmpty ? defaults : list
    }
}

enum PulseStyle: String, CaseIterable, Identifiable {
    case cards, rings, list
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cards: String(localized: "Cards")
        case .rings: String(localized: "Rings")
        case .list: String(localized: "List")
        }
    }
}

extension SystemCounters {
    /// Uso da GPU (0...1), como o driver informa; `nil` se não informar.
    static func gpu() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var out: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let percent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            out = max(out ?? 0, min(max(percent / 100, 0), 1))
        }
        return out
    }

    /// Carga da bateria do Mac (0...1); `nil` em Mac sem bateria.
    static func battery() -> (level: Double, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = info[kIOPSCurrentCapacityKey] as? Int,
                  let full = info[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            return (Double(now) / Double(full), info[kIOPSIsChargingKey] as? Bool ?? false)
        }
        return nil
    }
}

/// Leitura de CPU, GPU, memória, rede, disco e bateria, só enquanto o widget está na tela.
@MainActor
final class PulseSampler: ObservableObject {
    static let shared = PulseSampler()

    @Published private(set) var cpu: [Double] = []          // 0...1 por amostra
    @Published private(set) var cpuNow = 0.0
    @Published private(set) var memUsed = 0.0               // bytes
    @Published private(set) var memTotal = Double(ProcessInfo.processInfo.physicalMemory)
    @Published private(set) var memPressure = 0.0           // 0...1
    @Published private(set) var swapUsed = 0.0
    @Published private(set) var netDown = 0.0               // bytes por segundo
    @Published private(set) var netUp = 0.0
    @Published private(set) var netHistory: [Double] = []   // baixados + enviados
    @Published private(set) var diskRead = 0.0
    @Published private(set) var diskWrite = 0.0
    @Published private(set) var diskFree = 0.0              // bytes
    @Published private(set) var diskTotal = 0.0
    @Published private(set) var gpuNow: Double?
    @Published private(set) var gpu: [Double] = []
    @Published private(set) var battery: (level: Double, charging: Bool)?

    private var prevNet: [String: ByteCounters] = [:]
    private var prevDisks: [String: ByteCounters] = [:]
    private var prevTime: TimeInterval = 0
    private var ticks = 0

    private var timer: Timer?
    private var prev: [UInt32]?
    static let samples = 40
    private var users = 0

    func attach() {
        users += 1
        guard timer == nil else { return }
        ticks = 0
        sample()
        schedule()
        if observer == nil {
            // Mudar o intervalo nos Ajustes vale na hora.
            observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, let t = self.timer, t.timeInterval != Self.interval { self.schedule() } }
            }
        }
    }

    private var observer: Any?
    static var interval: TimeInterval { TimeInterval(min(max(UserDefaults.standard.integer(forKey: Pref.pulseInterval), 1), 10)) }

    private func schedule() {
        timer?.invalidate()
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        t.tolerance = t.timeInterval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func detach() {
        users = max(users - 1, 0)
        guard users == 0 else { return }
        stop()
    }

    /// Para mesmo que alguma tela tenha saído sem avisar.
    func releaseAll() {
        users = 0
        stop()
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        prev = nil
        // Sem a leitura anterior, a volta começa do zero em vez de diluir o tempo em que ficou fechado.
        prevNet = [:]; prevDisks = [:]
        netHistory = []; cpu = []; gpu = []
    }

    private func sample() {
        if let c = readCPU() {
            cpuNow = c
            cpu.append(c)
            if cpu.count > Self.samples { cpu.removeFirst(cpu.count - Self.samples) }
        }
        readMemory()
        readTraffic()
        gpuNow = SystemCounters.gpu()
        if let gpuNow {
            gpu.append(gpuNow)
            if gpu.count > Self.samples { gpu.removeFirst(gpu.count - Self.samples) }
        }
        battery = SystemCounters.battery()
        // Espaço livre muda devagar e a consulta pode demorar: a cada 30 s, fora da thread principal.
        if ticks % max(1, Int(30 / Self.interval)) == 0 { readDiskSpace() }
        ticks += 1
    }

    private func readTraffic() {
        let now = ProcessInfo.processInfo.systemUptime
        let net = SystemCounters.network(), disks = SystemCounters.disks()
        if !prevNet.isEmpty || !prevDisks.isEmpty {
            (netDown, netUp) = ByteCounters.rate(from: prevNet, to: net, seconds: now - prevTime)
            (diskRead, diskWrite) = ByteCounters.rate(from: prevDisks, to: disks, seconds: now - prevTime)
            netHistory.append(netDown + netUp)
            if netHistory.count > Self.samples { netHistory.removeFirst(netHistory.count - Self.samples) }
        }
        prevNet = net; prevDisks = disks; prevTime = now
    }

    private func readDiskSpace() {
        Task.detached(priority: .utility) {
            guard let space = SystemCounters.diskSpace() else { return }
            await MainActor.run {
                PulseSampler.shared.diskFree = space.free
                PulseSampler.shared.diskTotal = space.total
            }
        }
    }

    /// Uso de CPU entre duas leituras dos contadores de tick de todos os núcleos.
    private func readCPU() -> Double? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size)) }
        let n = Int(infoCount)
        let ticks = (0..<n).map { UInt32(bitPattern: info[$0]) }
        defer { prev = ticks }
        guard let prev, prev.count == ticks.count else { return nil }
        var busy = 0.0, total = 0.0
        let stride = Int(CPU_STATE_MAX)
        for core in 0..<Int(count) {
            let base = core * stride
            let user = Double(ticks[base + Int(CPU_STATE_USER)] &- prev[base + Int(CPU_STATE_USER)])
            let sys = Double(ticks[base + Int(CPU_STATE_SYSTEM)] &- prev[base + Int(CPU_STATE_SYSTEM)])
            let nice = Double(ticks[base + Int(CPU_STATE_NICE)] &- prev[base + Int(CPU_STATE_NICE)])
            let idle = Double(ticks[base + Int(CPU_STATE_IDLE)] &- prev[base + Int(CPU_STATE_IDLE)])
            busy += user + sys + nice
            total += user + sys + nice + idle
        }
        return total > 0 ? busy / total : 0
    }

    private func readMemory() {
        var stats = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
        }
        guard kr == KERN_SUCCESS else { return }
        let page = Double(vm_kernel_page_size)
        // Como o Monitor de Atividade: app + wired + comprimida.
        let used = Double(stats.internal_page_count - stats.purgeable_count + stats.wire_count + stats.compressor_page_count) * page
        memUsed = used
        memPressure = min(used / memTotal, 1)
        var sw = xsw_usage()
        var swSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &swSize, nil, 0) == 0 { swapUsed = Double(sw.xsu_used) }
    }
}

struct PulseWidget: View {
    /// Na fileira do Nook: menor, sem as linhas de detalhe.
    var compact = false
    @ObservedObject private var s = PulseSampler.shared
    @AppStorage(Pref.pulseStyle) private var styleRaw = PulseStyle.cards.rawValue
    /// Só para redesenhar quando a escolha das medidas muda.
    @AppStorage(Pref.widgetsRevision) private var revision = 0

    /// Uma medida pronta para desenhar.
    private struct Reading: Identifiable {
        let metric: PulseMetric
        let value: String
        /// 0...1, para anel e barra.
        let fraction: Double
        let tint: Color
        let detail: String
        /// Histórico para o gráfico; `nil` usa a barra.
        var history: [Double]?
        var id: PulseMetric { metric }
        var help: String { "\(metric.title): \(value)\(detail.isEmpty ? "" : " · " + detail)" }
    }

    private var readings: [Reading] {
        _ = revision
        let chosen = PulseMetric.chosen(UserDefaults.standard.stringArray(forKey: Pref.pulseMetrics)).compactMap(reading)
        // Só bateria num Mac de mesa (ou só GPU sem leitura): melhor as de sempre que um widget em branco.
        return chosen.isEmpty ? PulseMetric.defaults.compactMap(reading) : chosen
    }

    private func reading(_ m: PulseMetric) -> Reading? {
        switch m {
        case .cpu:
            return Reading(metric: m, value: percent(s.cpuNow), fraction: s.cpuNow, tint: tint(s.cpuNow), detail: "", history: s.cpu)
        case .gpu:
            guard let g = s.gpuNow else { return nil }
            return Reading(metric: m, value: percent(g), fraction: g, tint: tint(g), detail: "", history: s.gpu)
        case .memory:
            return Reading(metric: m, value: percent(s.memPressure), fraction: s.memPressure, tint: .blue,
                           detail: String(localized: "\(gb(s.memUsed)) of \(gb(s.memTotal)) · swap \(gb(s.swapUsed))"))
        case .network:
            // A escala acompanha o maior pico da janela, com piso de 100 KB/s para o ruído não virar montanha.
            let top = max(s.netHistory.max() ?? 0, 100_000)
            return Reading(metric: m, value: "↓ \(ByteCounters.speed(s.netDown))", fraction: min((s.netHistory.last ?? 0) / top, 1),
                           tint: .teal, detail: String(localized: "↑ \(ByteCounters.speed(s.netUp)) upload"), history: s.netHistory.map { $0 / top })
        case .disk:
            let used = s.diskTotal > 0 ? min(max(1 - s.diskFree / s.diskTotal, 0), 1) : 0
            return Reading(metric: m, value: s.diskTotal > 0 ? String(localized: "\(space(s.diskFree)) free") : "…", fraction: used, tint: .purple,
                           detail: String(localized: "Read \(ByteCounters.speed(s.diskRead)) · write \(ByteCounters.speed(s.diskWrite))"))
        case .battery:
            guard let b = s.battery else { return nil }
            return Reading(metric: m, value: percent(b.level), fraction: b.level, tint: b.level <= 0.2 && !b.charging ? .red : .green,
                           detail: b.charging ? String(localized: "Charging") : "")
        }
    }

    var body: some View {
        Group {
            let list = readings
            switch PulseStyle(rawValue: styleRaw) ?? .cards {
            case .cards: cards(list)
            case .rings: rings(list)
            case .list: rows(list)
            }
        }
        .onAppear { s.attach() }
        .onDisappear { s.detach() }
    }

    /// Na fileira cabem quatro cartões; na área Widgets, todos.
    private func cards(_ all: [Reading]) -> some View {
        let list = compact ? Array(all.prefix(4)) : all
        let columns = list.count > 4 ? 3 : min(list.count, 2)
        return VStack(spacing: compact ? 6 : 8) {
            ForEach(Array(stride(from: 0, to: list.count, by: max(columns, 1))), id: \.self) { start in
                HStack(spacing: compact ? 6 : 8) {
                    ForEach(list[start..<min(start + columns, list.count)]) { r in
                        if compact { mini(r) } else { card(r) }
                    }
                }
            }
        }
    }

    private func rings(_ list: [Reading]) -> some View {
        let columns = compact && list.count > 2 ? (list.count > 4 ? 3 : 2) : max(list.count, 1)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(list) { r in
                VStack(spacing: 3) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.14), lineWidth: compact ? 3.5 : 6)
                        Circle().trim(from: 0, to: min(max(r.fraction, 0), 1))
                            .stroke(r.tint, style: StrokeStyle(lineWidth: compact ? 3.5 : 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: r.metric.symbol).font(.system(size: compact ? 10 : 15)).foregroundStyle(.secondary)
                    }
                    .frame(width: compact ? (list.count > 2 ? 30 : 48) : 62, height: compact ? (list.count > 2 ? 30 : 48) : 62)
                    Text(r.value).font(.system(size: compact ? 9 : 12, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if !compact { Text(r.metric.title).font(.system(size: 10)).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .help(r.help)
            }
        }
        .frame(maxHeight: .infinity)
        .widgetCard(padding: compact ? 6 : 10)
    }

    private func rows(_ list: [Reading]) -> some View {
        VStack(spacing: 0) {
            ForEach(list) { r in
                HStack(spacing: 6) {
                    Image(systemName: r.metric.symbol).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 16)
                    if !compact { Text(r.metric.title).font(.system(size: 11, weight: .medium)).frame(width: 60, alignment: .leading) }
                    bar(r)
                    Text(r.value).font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.7).frame(width: compact ? 74 : 110, alignment: .trailing)
                    if !compact { detail(r.detail).frame(width: 190, alignment: .leading) }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .help(r.help)
            }
        }
        .widgetCard(padding: compact ? 7 : 10)
    }

    private func mini(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: r.metric.symbol).font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(miniValue(r)).font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(r.tint)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            chart(r).frame(maxHeight: .infinity)
        }
        .widgetCard(padding: 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .help(r.help)
    }

    /// No cartão pequeno não cabem a seta nem o "livres".
    private func miniValue(_ r: Reading) -> String {
        switch r.metric {
        case .network: ByteCounters.speed(s.netDown)
        case .disk: s.diskTotal > 0 ? space(s.diskFree) : "…"
        default: r.value
        }
    }

    @ViewBuilder private func chart(_ r: Reading) -> some View {
        if let history = r.history { Sparkline(values: history, tint: r.tint) }
        else { bar(r) }
    }

    /// Desenhada à mão: fora da janela ativa o `ProgressView` fica cinza, e o notch quase nunca é a ativa.
    private func bar(_ r: Reading) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule().fill(r.tint).frame(width: geo.size.width * min(max(r.fraction, 0), 1))
            }
        }
        .frame(height: 5)
    }

    private func card(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(r.metric.title, systemImage: r.metric.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(r.value).font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(r.tint)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            VStack(alignment: .leading, spacing: 2) {
                chart(r)
                if !r.detail.isEmpty { detail(r.detail) }
            }
            .frame(maxHeight: .infinity)
        }
        .widgetCard(padding: 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .help(r.help)
    }

    private func tint(_ v: Double) -> Color { v > 0.8 ? .red : v > 0.5 ? .orange : .green }
    private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    private func gb(_ bytes: Double) -> String { String(format: "%.1f GB", locale: AppLanguage.current.locale, bytes / 1_073_741_824) }
    /// Espaço em disco na mesma base do Finder (1 GB = 1.000.000.000).
    private func space(_ bytes: Double) -> String {
        bytes >= 1e12 ? String(format: "%.2f TB", locale: AppLanguage.current.locale, bytes / 1e12) : "\(Int((bytes / 1e9).rounded())) GB"
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }
}

/// Gráfico de linha preenchido, de 0 a 100%.
private struct Sparkline: View {
    let values: [Double]
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let n = PulseSampler.samples
            let step = geo.size.width / CGFloat(n - 1)
            let offset = CGFloat(n - values.count) * step
            let points = values.enumerated().map { CGPoint(x: offset + CGFloat($0.offset) * step, y: geo.size.height * (1 - CGFloat($0.element))) }
            ZStack {
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: CGPoint(x: first.x, y: geo.size.height))
                    points.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: points.last!.x, y: geo.size.height))
                    p.closeSubpath()
                }
                .fill(LinearGradient(colors: [tint.opacity(0.4), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    points.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
            }
        }
    }
}
