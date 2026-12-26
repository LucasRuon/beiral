import CoreBluetooth
import SwiftUI

/// A chave geral das Live Activities desligada cala avisos ajustados em outras páginas: diz isso onde eles estão.
struct ActivitiesOffNotice: View {
    let what: String
    @AppStorage(Pref.liveActivities) private var activities = true

    var body: some View {
        if !activities {
            SettingsText(String(localized: "Live Activities are off: \(what). Turn them on in Settings > Live Activities."))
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
                    Label("Bluetooth access was denied to Beiral.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button("Open System Settings") { NSWorkspace.shared.open(AppPermission.bluetooth.settingsURL) }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in denied = Self.isDenied }
    }
}
