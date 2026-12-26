import SwiftUI

/// Os apps antigos que estão abertos, acompanhando abrir e fechar.
@MainActor
final class RivalWatch: ObservableObject {
    @Published private(set) var running: [Rival] = Rival.running
    private var watcher: NSKeyValueObservation?

    init() {
        watcher = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.running = Rival.running } }
        }
    }
}

/// Uma linha por módulo: liga e desliga, o que ele faz, o que pede e se o app antigo está aberto.
struct ModuleRows: View {
    /// No tour fica só o essencial.
    var compact = false
    var modules = AppModule.allCases
    @StateObject private var rivals = RivalWatch()

    var body: some View {
        ForEach(modules) { module in
            ModuleRow(module: module, compact: compact, rivals: rivals.running.filter { $0.module == module })
        }
    }
}

private struct ModuleRow: View {
    let module: AppModule
    let compact: Bool
    let rivals: [Rival]
    @AppStorage private var on: Bool

    init(module: AppModule, compact: Bool, rivals: [Rival]) {
        self.module = module
        self.compact = compact
        self.rivals = rivals
        _on = AppStorage(wrappedValue: true, module.prefKey)
    }

    var body: some View {
        Toggle(isOn: $on) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: module.symbol).frame(width: 20).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(module.title)
                    Text(compact ? module.permissions : "\(module.summary) \(module.permissions)")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if on {
                        ForEach(rivals) { rival in
                            Label(rival.warning, systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

struct ModuleSettings: View {
    var body: some View {
        Section("Modules") {
            ModuleRows()
        }
        Section {
            Text("A module that is off leaves the notch and the menu and keeps no shortcut or watcher on. What it stored stays on the Mac and comes back when you turn it on. Turning off recording midway saves what was already recorded.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Prancheta, Printou, Ledge and Entalhe may stay open: Beiral warns you, leaves the shortcuts to them and never quits them.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
