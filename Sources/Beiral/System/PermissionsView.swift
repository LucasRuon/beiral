import SwiftUI

/// Permission list with each permission's state. Used in the first-launch tour and Settings.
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
        case .openSettings: Button("Open Settings") { NSWorkspace.shared.open(p.settingsURL) }
        case .none: EmptyView()
        }
    }
}

/// One polling loop for the entire list: `ForEach` modifiers apply to each row.
@MainActor
private final class PermissionWatch: ObservableObject {
    @Published private(set) var states: [AppPermission: PermissionState] = [:]
    private var rows = 0
    private var loop: Task<Void, Never>?

    func rowAppeared() {
        rows += 1
        guard loop == nil else { return }
        // macOS does not notify permission changes: check again while the list is open.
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
        // Database access was just granted: the Messages area retries immediately.
        if now[.fullDisk] == .granted && states[.fullDisk] == .notAsked { MessagesStore.shared.retryAccess() }
        if now[.contacts] != states[.contacts] { ContactNames.shared.refreshStatus() }
        states = now
    }
}
