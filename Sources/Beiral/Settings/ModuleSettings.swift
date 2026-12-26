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
        Section("Módulos") {
            ModuleRows()
        }
        Section {
            Text("Desligado, um módulo sai do notch e do menu e não deixa atalho nem vigia ligados. O que ele guardou continua no Mac e volta quando você ligar. Desligar a gravação no meio salva o que já foi gravado.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Prancheta, Printou, Ledge e Entalhe podem ficar abertos: o Beiral avisa, deixa os atalhos com eles e nunca os encerra.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
