import SwiftUI

/// A lista de permissões com o estado de cada uma. Usada no tour da primeira abertura e nos Ajustes.
struct PermissionRows: View {
    @StateObject private var watch = PermissionWatch()

    var body: some View {
        ForEach(AppPermission.allCases) { p in
            let state = watch.states[p] ?? .unknown
            HStack(spacing: 10) {
                Image(systemName: p.symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title)
                    Text(p.why).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        if state == .granted { Image(systemName: "checkmark.circle.fill") }
                        Text(p.title(for: state))
                    }
                    .font(.caption)
                    .foregroundStyle(state == .granted ? Color.green : state == .denied ? Color.orange : Color.secondary)
                }
                Spacer(minLength: 8)
                button(p, state)
            }
        }
        .onAppear { watch.rowAppeared() }
        .onDisappear { watch.rowDisappeared() }
    }

    @ViewBuilder private func button(_ p: AppPermission, _ state: PermissionState) -> some View {
        switch p.action(for: state) {
        case .request(let title): Button(title) { p.request() }
        case .openSettings: Button("Abrir Ajustes") { NSWorkspace.shared.open(p.settingsURL) }
        case .none: EmptyView()
        }
    }
}

/// Um laço de consulta só para a lista inteira: os modificadores do `ForEach` valem para cada linha.
@MainActor
private final class PermissionWatch: ObservableObject {
    @Published private(set) var states: [AppPermission: PermissionState] = [:]
    private var rows = 0
    private var loop: Task<Void, Never>?

    func rowAppeared() {
        rows += 1
        guard loop == nil else { return }
        // O macOS não avisa quando uma permissão muda: relê enquanto a lista está aberta.
        loop = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func rowDisappeared() {
        rows = max(rows - 1, 0)
        guard rows == 0 else { return }
        loop?.cancel(); loop = nil
    }

    private func refresh() {
        let now = Dictionary(uniqueKeysWithValues: AppPermission.allCases.map { ($0, $0.state()) })
        guard now != states else { return }
        // Acabou de liberar o banco: a área Mensagens tenta de novo sem esperar.
        if now[.fullDisk] == .granted && states[.fullDisk] == .notAsked { MessagesStore.shared.retryAccess() }
        if now[.contacts] != states[.contacts] { ContactNames.shared.refreshStatus() }
        states = now
    }
}
