import AppKit
import ServiceManagement
import SwiftUI

/// "Abrir ao iniciar sessão". Registrado mas ainda não aprovado (`.requiresApproval`) aparece ligado, com a
/// explicação e o atalho para os Itens de Início.
struct LoginItemRows: View {
    @State private var status = SMAppService.mainApp.status

    nonisolated static func isOn(_ status: SMAppService.Status) -> Bool { status == .enabled || status == .requiresApproval }

    var body: some View {
        Toggle("Launch at Login", isOn: Binding(get: { Self.isOn(status) }, set: { apply($0) }))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                status = SMAppService.mainApp.status
            }
        if status == .requiresApproval {
            HStack {
                Label("Beiral still needs to be approved in the macOS Login Items.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                Spacer()
                Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
            }
        }
    }

    private func apply(_ on: Bool) {
        // A falha aparece no próprio estado relido.
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
        status = SMAppService.mainApp.status
    }
}
