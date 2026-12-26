import SwiftUI

/// Timers widget: multiple named timers and stopwatches, with duration entered or selected on the ruler.
struct TimersWidget: View {
    @ObservedObject private var service = TimerService.shared
    @State private var creating = false
    @State private var name = ""
    /// Duration as written; the ruler writes here.
    @State private var text = "5:00"

    private var duration: TimeInterval? { TimerDuration.parse(text) }

    var body: some View {
        Group {
            if creating || service.timers.isEmpty { creator } else { list }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var creator: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                TextField("Name (optional)", text: $name)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                if !service.timers.isEmpty {
                    iconButton("list.bullet", String(localized: "Back to the list")) { creating = false }
                }
            }
            TextField("5:00", text: $text)
                .textFieldStyle(.plain).multilineTextAlignment(.center)
                .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(duration == nil ? Color.red : .white)
                .onSubmit(start)
                .help("Type minutes (25), min:s (2:30), h:min:s or 1h30")
            DurationRuler(minutes: Binding(get: { Int((duration ?? 60) / 60) }, set: { text = "\($0):00" }))
                .frame(height: 40)
            HStack(spacing: 8) {
                Button(action: start) {
                    Label("Start", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background(.orange, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(duration == nil || service.isFull)
                .opacity(duration == nil || service.isFull ? 0.4 : 1)
                iconButton("stopwatch", String(localized: "Start a stopwatch")) {
                    if service.startStopwatch(name: name) != nil { done() }
                }
                .disabled(service.isFull)
            }
        }
        .frame(maxWidth: 260)
    }

    private var list: some View {
        VStack(spacing: 5) {
            HStack {
                Text("Timers").font(.system(size: 12, weight: .semibold))
                Spacer()
                iconButton("plus", service.isFull ? String(localized: "Up to \(NotchTimer.limit) fit") : String(localized: "New Timer")) { creating = true }
                    .disabled(service.isFull)
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 5) {
                    ForEach(service.timers) { TimerRow(timer: $0) }
                }
            }
        }
        .frame(maxWidth: 300)
    }

    private func start() {
        guard let duration, service.start(duration, name: name) != nil else { return }
        done()
    }

    private func done() {
        name = ""
        creating = false
    }

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 26).background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

private struct TimerRow: View {
    let timer: NotchTimer

    var body: some View {
        TimelineView(.periodic(from: .now, by: timer.isRunning ? 0.5 : 60)) { _ in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(timer.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Text(timer.isFinished ? String(localized: "Time’s up") : timer.clock(at: Date()))
                        .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(timer.isFinished ? Color.orange : timer.isRunning ? .white : .white.opacity(0.6))
                }
                Spacer(minLength: 0)
                if timer.isFinished {
                    button("arrow.counterclockwise", String(localized: "Repeat"), .orange) { TimerService.shared.restart(timer.id) }
                } else {
                    button(timer.isRunning ? "pause.fill" : "play.fill", timer.isRunning ? String(localized: "Pause") : String(localized: "Resume"), .orange) {
                        TimerService.shared.toggle(timer.id)
                    }
                    button("arrow.counterclockwise", String(localized: "Restart"), .white.opacity(0.14)) { TimerService.shared.restart(timer.id) }
                }
                button("xmark", String(localized: "Cancel"), .white.opacity(0.14)) { TimerService.shared.cancel(timer.id) }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func button(_ symbol: String, _ help: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                .frame(width: 24, height: 24).background(tint, in: Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel("\(help) \(timer.name)")
    }
}
