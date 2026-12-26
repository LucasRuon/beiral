import CoreBluetooth
import SwiftUI

/// A chave geral das Live Activities desligada cala avisos ajustados em outras páginas: diz isso onde eles estão.
struct ActivitiesOffNotice: View {
    let what: String
    @AppStorage(Pref.liveActivities) private var activities = true

    var body: some View {
        if !activities {
            SettingsText("As Live Activities estão desligadas: \(what). Ligue em Ajustes > Live Activities.")
                .font(.callout).foregroundStyle(.orange)
        }
    }
}

/// Bluetooth negado: o macOS não pergunta de novo.
struct BluetoothDeniedNotice: View {
    @State private var denied = Self.isDenied
    private static var isDenied: Bool { [.denied, .restricted].contains(CBManager.authorization) }

    var body: some View {
        Group {
            if denied {
                HStack {
                    Label("O Bluetooth foi negado ao Beiral.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button("Abrir Ajustes do Sistema") { NSWorkspace.shared.open(AppPermission.bluetooth.settingsURL) }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in denied = Self.isDenied }
    }
}
