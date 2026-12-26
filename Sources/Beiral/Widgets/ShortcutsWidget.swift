import AppKit
import SwiftUI

/// A user shortcut: a Shortcuts app shortcut, a shell script, or an app/link to open.
struct QuickAction: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case shortcut, script, open
        var id: String { rawValue }
        var title: String {
            switch self {
            case .shortcut: String(localized: "Shortcut (Shortcuts app)")
            case .script: String(localized: "Shell script")
            case .open: String(localized: "Open app, file or link")
            }
        }
        var symbol: String {
            switch self {
            case .shortcut: "square.stack.3d.up.fill"
            case .script: "terminal.fill"
            case .open: "arrow.up.forward.app.fill"
            }
        }
        var placeholder: String {
            switch self {
            case .shortcut: String(localized: "Shortcut name")
            case .script: String(localized: "echo hello")
            case .open: String(localized: "https://… or /Applications/Notes.app")
            }
        }
    }
    var id = UUID()
    var name: String
    var kind: Kind
    var command: String
}

@MainActor
final class QuickActionStore: ObservableObject {
    static let shared = QuickActionStore()
    @Published var actions: [QuickAction] { didSet { JSONStore.save(actions, as: "quick-actions") } }
    /// Latest result per action (to show success/error).
    @Published var results: [UUID: Result] = [:]
    enum Result: Equatable { case running, ok, failed(String) }

    private init() { actions = JSONStore.load("quick-actions") ?? [] }

    func add(_ a: QuickAction) { actions.append(a) }
    func remove(_ a: QuickAction) { actions.removeAll { $0.id == a.id } }
    func update(_ a: QuickAction) {
        if let i = actions.firstIndex(where: { $0.id == a.id }), actions[i] != a { actions[i] = a }
    }
    func move(from: IndexSet, to: Int) { actions.move(fromOffsets: from, toOffset: to) }
    /// One position earlier (-1) or later (+1).
    func shift(_ a: QuickAction, by step: Int) { actions = Self.shifted(actions, a.id, by: step) }
    nonisolated static func shifted(_ list: [QuickAction], _ id: UUID, by step: Int) -> [QuickAction] {
        var out = list
        guard let i = out.firstIndex(where: { $0.id == id }), out.indices.contains(i + step) else { return list }
        out.swapAt(i, i + step)
        return out
    }

    nonisolated static func isBlank(_ command: String) -> Bool { command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func run(_ a: QuickAction) {
        // If empty, "open" would open the app's working directory (the disk root).
        guard !Self.isBlank(a.command) else { flash(a, .failed(String(localized: "Fill in the field"))); return }
        switch a.kind {
        case .open:
            let c = a.command.trimmingCharacters(in: .whitespaces)
            let url = c.contains("://") ? URL(string: c) : URL(fileURLWithPath: (c as NSString).expandingTildeInPath)
            if let url, NSWorkspace.shared.open(url) { flash(a, .ok) } else { flash(a, .failed(String(localized: "Couldn’t open"))) }
        case .shortcut: exec("/usr/bin/shortcuts", ["run", a.command], for: a)
        case .script: exec("/bin/zsh", ["-lc", a.command], for: a)
        }
    }

    private func exec(_ path: String, _ args: [String], for a: QuickAction) {
        // Repeated clicks while running do not queue another execution.
        guard results[a.id] != .running else { return }
        results[a.id] = .running
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        let box = StderrBox()
        // Avoid readDataToEndOfFile: a background child (`sleep 600 &`) inherits the pipe, so the read would never return.
        err.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            // Empty means end of file: without releasing the handler, it is called repeatedly until the script exits.
            if data.isEmpty { h.readabilityHandler = nil } else { box.append(data) }
        }
        p.terminationHandler = { proc in
            err.fileHandleForReading.readabilityHandler = nil
            var result: Result = .ok
            if box.timedOut { result = .failed(String(localized: "Took too long (60 s) and was stopped")) }
            else if proc.terminationStatus != 0 {
                let msg = box.text
                result = .failed(msg.isEmpty ? String(localized: "Code \(proc.terminationStatus)") : String(msg.prefix(80)))
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.flash(a, result) } }
        }
        do { try p.run() } catch {
            err.fileHandleForReading.readabilityHandler = nil
            flash(a, .failed(error.localizedDescription)); return
        }
        // Time limit: terminate the process after 60 s.
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { if p.isRunning { box.markTimedOut(); p.terminate() } }
    }

    private func flash(_ a: QuickAction, _ r: Result) {
        results[a.id] = r
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.results[a.id] == r { self?.results[a.id] = nil }
        }
    }

    /// Shortcuts available in the Shortcuts app (to choose when creating an action).
    nonisolated static func installedShortcuts() async -> [String] {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                p.arguments = ["list"]
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { cont.resume(returning: []); return }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let names = String(data: data, encoding: .utf8)?.split(separator: "\n").map(String.init) ?? []
                cont.resume(returning: names)
            }
        }
    }
}

private final class StderrBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var _timedOut = false
    func append(_ d: Data) { lock.withLock { if data.count < 4096 { data.append(d) } } }
    func markTimedOut() { lock.withLock { _timedOut = true } }
    var timedOut: Bool { lock.withLock { _timedOut } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } }
}

struct ShortcutsWidget: View {
    var compact = false
    @ObservedObject private var store = QuickActionStore.shared
    @State private var adding = false
    /// 0: quantas couberem.
    @AppStorage(Pref.actionColumns) private var columns = 0

    private var grid: [GridItem] {
        // The Home row fits no more than two columns.
        columns > 0 ? Array(repeating: GridItem(.flexible(), spacing: 8), count: compact ? min(columns, 2) : columns)
            : [GridItem(.adaptive(minimum: compact ? 90 : 120), spacing: 8)]
    }

    var body: some View {
        Group {
            if adding {
                AddActionForm(compact: compact, done: { adding = false })
            } else if store.actions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bolt.fill").font(.system(size: 24))
                    Text("No shortcuts yet").font(.system(size: 13, weight: .semibold))
                    Text("Run Shortcuts, shell scripts or open apps and links with one click.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .padding(.horizontal, compact ? 4 : 40)
                    Button("Add") { adding = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: grid, spacing: 8) {
                        ForEach(store.actions) { a in ActionTile(action: a) }
                        Button { adding = true } label: {
                            Label(compact ? "New" : "Add", systemImage: "plus").font(.system(size: 12, weight: .medium))
                                .frame(maxWidth: .infinity).frame(height: 44)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        }
                        .buttonStyle(.plain)
                        Button { AppWindowController.showActions() } label: {
                            Label(compact ? "Edit" : "Edit…", systemImage: "pencil").font(.system(size: 12, weight: .medium))
                                .frame(maxWidth: .infinity).frame(height: 44)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Edit and reorder in a window")
                    }
                }
            }
        }
    }
}

private struct ActionTile: View {
    let action: QuickAction
    @ObservedObject private var store = QuickActionStore.shared
    @State private var hovering = false

    var body: some View {
        let result = store.results[action.id]
        Button { store.run(action) } label: {
            HStack(spacing: 8) {
                Group {
                    switch result {
                    case .running: ProgressView().controlSize(.small)
                    case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    case nil: Image(systemName: action.kind.symbol).foregroundStyle(.white.opacity(0.85))
                    }
                }
                .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(action.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if case .failed(let msg) = result {
                        Text(msg).font(.system(size: 9)).foregroundStyle(.orange).lineLimit(1)
                    } else {
                        Text(action.kind.title).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 44)
            .background(.white.opacity(hovering ? 0.16 : 0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Edit…") { QuickActionSelection.shared.id = action.id; AppWindowController.showActions() }
            Button("Move Earlier") { store.shift(action, by: -1) }.disabled(store.actions.first?.id == action.id)
            Button("Move Later") { store.shift(action, by: 1) }.disabled(store.actions.last?.id == action.id)
            Divider()
            Button("Remove", role: .destructive) { store.remove(action) }
        }
    }
}

private struct AddActionForm: View {
    var compact = false
    let done: () -> Void
    @State private var kind: QuickAction.Kind = .shortcut
    @State private var name = ""
    @State private var command = ""
    @State private var installed: [String] = []

    private var kindPicker: some View {
        Picker("", selection: $kind) {
            ForEach(QuickAction.Kind.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
    }
    private var nameField: some View { TextField("Name", text: $name).textFieldStyle(.roundedBorder) }
    private var commandField: some View { TextField(kind.placeholder, text: $command).textFieldStyle(.roundedBorder) }
    private var shortcutMenu: some View {
        Menu("Choose") {
            ForEach(installed, id: \.self) { s in Button(s) { command = s; if name.isEmpty { name = s } } }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            if compact {
                kindPicker.pickerStyle(.menu)
                nameField
                commandField
                if kind == .shortcut && !installed.isEmpty { shortcutMenu }
            } else {
                kindPicker.pickerStyle(.segmented)
                HStack(spacing: 8) {
                    nameField.frame(width: 150)
                    commandField
                    if kind == .shortcut && !installed.isEmpty { shortcutMenu.frame(width: 84) }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel", action: done)
                Spacer()
                Button("Add") {
                    let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
                    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    QuickActionStore.shared.add(QuickAction(name: n.isEmpty ? c : n, kind: kind, command: c))
                    done()
                }
                .buttonStyle(.borderedProminent)
                .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(4)
        .task { installed = await QuickActionStore.installedShortcuts() }
    }
}
