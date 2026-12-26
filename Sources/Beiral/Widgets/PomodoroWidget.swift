import AppKit
import SwiftUI

/// Pomodoro: focus and break cycles. While running, it appears as a Live Activity in the closed notch.
@MainActor
final class PomodoroService: ObservableObject {
    static let shared = PomodoroService()

    enum Phase: String, Codable {
        case focus, shortBreak, longBreak
        var title: String {
            switch self {
            case .focus: String(localized: "Focus")
            case .shortBreak: String(localized: "Short break")
            case .longBreak: String(localized: "Long break")
            }
        }
        var tint: Color { self == .focus ? .red : .green }
        var symbol: String { self == .focus ? "brain.head.profile" : "cup.and.saucer.fill" }
    }

    @Published private(set) var phase: Phase = .focus
    /// Seconds remaining in the phase (stopped or running).
    @Published private(set) var remaining: TimeInterval
    @Published private(set) var isRunning = false
    /// The phase has started counting down (running or paused).
    @Published private(set) var started = false
    /// Focus sessions completed in the current cycle (4 → long break).
    @Published private(set) var completedFocus = 0

    private var endDate: Date?
    private var ticker: Timer?
    /// The day the focus count belongs to.
    private var countedOn = Date()

    /// What is saved to disk (`pomodoro.json`) on every state change.
    struct Saved: Codable, Equatable {
        var phase: Phase
        var completedFocus: Int
        var countedOn: Date
        var remaining: TimeInterval
        /// Set while running.
        var endDate: Date?
        /// Absent in files from before version 0.44.
        var started: Bool?
    }

    private init() {
        remaining = Self.length(.focus)
        guard let saved: Saved = JSONStore.load("pomodoro") else { return }
        let r = Self.restore(saved, now: Date(), length: Self.length)
        phase = r.saved.phase
        completedFocus = r.saved.completedFocus
        countedOn = r.saved.countedOn
        remaining = r.saved.remaining
        started = r.saved.started ?? (remaining < Self.length(phase))
        resumeOnLaunch = r.resume
    }

    private var resumeOnLaunch = false

    /// On app launch: resume a running Pomodoro that has not finished yet.
    func restoreRunning() {
        if resumeOnLaunch, WidgetKind.pomodoro.isEnabled { start() }
        resumeOnLaunch = false
    }

    /// State to restore. A phase that ended while the app was closed is considered complete (count focus if it was
    /// today), and the next stays stopped; reset counts from another day to zero.
    nonisolated static func restore(_ s: Saved, now: Date, calendar: Calendar = .current, length: (Phase) -> TimeInterval) -> (saved: Saved, resume: Bool) {
        var out = s
        var resume = false
        if !calendar.isDate(s.countedOn, inSameDayAs: now) { out.completedFocus = 0; out.countedOn = now }
        if let end = s.endDate {
            if end > now {
                out.remaining = end.timeIntervalSince(now)
                resume = true
            } else {
                let focus = s.phase == .focus
                if focus && calendar.isDate(end, inSameDayAs: now) { out.completedFocus += 1; out.countedOn = now }
                out.phase = next(after: s.phase, completedFocus: out.completedFocus, completed: focus)
                out.remaining = length(out.phase)
                out.started = false
            }
        }
        out.endDate = resume ? s.endDate : nil
        // Duration reduced in Settings (or file edited): never exceed the full phase duration.
        out.remaining = min(max(out.remaining, 0), length(out.phase))
        if out.remaining <= 0 { out.remaining = length(out.phase) }
        return (out, resume)
    }

    /// Next phase: a long break after every 4 completed focus sessions.
    nonisolated static func next(after phase: Phase, completedFocus: Int, completed: Bool) -> Phase {
        guard phase == .focus else { return .focus }
        return completed && completedFocus > 0 && completedFocus % 4 == 0 ? .longBreak : .shortBreak
    }

    private func save() {
        JSONStore.save(Saved(phase: phase, completedFocus: completedFocus, countedOn: countedOn,
                             remaining: remaining, endDate: endDate,
                             started: started), as: "pomodoro")
    }

    /// The day changed while the app was open: reset the count.
    func refreshDay() {
        guard !Calendar.current.isDateInToday(countedOn) else { return }
        countedOn = Date()
        if completedFocus != 0 { completedFocus = 0; save() }
    }

    static func minutes(_ key: String, default d: Int) -> Int {
        let v = UserDefaults.standard.integer(forKey: key)
        return v > 0 ? v : d
    }
    static func length(_ p: Phase) -> TimeInterval {
        switch p {
        case .focus: TimeInterval(minutes(Pref.pomoFocus, default: 25) * 60)
        case .shortBreak: TimeInterval(minutes(Pref.pomoShort, default: 5) * 60)
        case .longBreak: TimeInterval(minutes(Pref.pomoLong, default: 15) * 60)
        }
    }
    var total: TimeInterval { Self.length(phase) }
    var progress: Double { total > 0 ? 1 - remaining / total : 0 }

    func toggle() { isRunning ? pause() : start() }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        started = true
        endDate = Date().addingTimeInterval(remaining)
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        // A dismissed activity returns when you resume.
        LiveActivityService.shared.undismiss("pomodoro")
        save()
        tick()
    }

    func pause() {
        guard isRunning else { return }
        if let end = endDate { remaining = max(end.timeIntervalSinceNow, 0) }
        stopTicker()
        // When paused, stay in the notch for one minute with the resume button.
        LiveActivityService.shared.post(LiveActivity(
            id: "pomodoro", kind: .timer, symbol: "pause.fill", tint: phase.tint, title: phase.title,
            detail: TimerService.clock(remaining), progress: progress, priority: 9), duration: NotchTimer.linger)
        save()
    }

    func reset() {
        stopTicker()
        LiveActivityService.shared.remove("pomodoro")
        remaining = total
        started = false
        save()
    }

    /// Skip to the next phase without counting the focus session as complete.
    func skip() {
        let wasRunning = isRunning
        stopTicker()
        advance(completed: false)
        save()
        if wasRunning { start() }
    }

    func select(_ p: Phase) {
        stopTicker()
        LiveActivityService.shared.remove("pomodoro")
        phase = p
        remaining = Self.length(p)
        started = false
        save()
    }

    /// Apply a new phase duration: change the time only if this is the current phase and it is stopped.
    func refreshDurations(_ changed: Phase) {
        guard Self.resets(changed, current: phase, isRunning: isRunning) else { return }
        remaining = total
        started = false
        // The paused activity in the notch would show the old time.
        LiveActivityService.shared.remove("pomodoro")
        save()
    }

    /// Current phase duration, selected on the ruler.
    func setLength(_ minutes: Int) {
        let key = switch phase {
        case .focus: Pref.pomoFocus
        case .shortBreak: Pref.pomoShort
        case .longBreak: Pref.pomoLong
        }
        UserDefaults.standard.set(minutes, forKey: key)
        refreshDurations(phase)
    }

    /// Changing another phase's duration must not reset a paused focus session.
    nonisolated static func resets(_ changed: Phase, current: Phase, isRunning: Bool) -> Bool {
        !isRunning && changed == current
    }

    private func stopTicker() {
        ticker?.invalidate(); ticker = nil
        endDate = nil
        isRunning = false
        updateAmbient()
    }

    /// Rain or noise depending on the phase; also called when the selection changes.
    func updateAmbient() {
        AmbientPlayer.shared.play(.wanted(running: isRunning, focus: phase == .focus))
    }

    private func tick() {
        guard let end = endDate else { return }
        // Widget disabled in Settings: stop Pomodoro (otherwise it would keep running in the notch and playing sound
        // without controls).
        guard WidgetKind.pomodoro.isEnabled else { reset(); return }
        remaining = max(end.timeIntervalSinceNow, 0)
        if remaining <= 0 { finishPhase(); return }
        updateAmbient()
        // Progress rounded to the displayed second: posts within the same second are identical, so the notch does not
        // redraw.
        let shown = ceil(remaining)
        LiveActivityService.shared.post(LiveActivity(
            id: "pomodoro", kind: .timer, symbol: phase.symbol, tint: phase.tint, title: phase.title,
            detail: TimerService.clock(remaining), progress: total > 0 ? 1 - shown / total : progress, priority: 9))
    }

    private func finishPhase() {
        stopTicker()
        let finished = phase
        AlarmSound.current.play(rising: finished == .focus)
        advance(completed: finished == .focus)
        save()
        LiveActivityService.shared.post(LiveActivity(
            id: "pomodoro", kind: .timer, symbol: finished.symbol, tint: finished.tint, title: finished.title,
            detail: Self.finishedDetail(finished), progress: nil, priority: 9), duration: 6)
        if UserDefaults.standard.bool(forKey: Pref.pomoAutoStart) { start() }
    }

    /// What the notch says when a phase ends.
    nonisolated static func finishedDetail(_ finished: Phase) -> String {
        finished == .focus ? String(localized: "Break!") : String(localized: "Focus!")
    }

    private func advance(completed: Bool) {
        refreshDay()
        if completed && phase == .focus { completedFocus += 1 }
        phase = Self.next(after: phase, completedFocus: completedFocus, completed: completed)
        remaining = total
        started = false
        LiveActivityService.shared.remove("pomodoro")
    }
}

struct PomodoroWidget: View {
    /// In the Home row: show the minute ruler without the ring.
    var compact = false
    @ObservedObject private var pomo = PomodoroService.shared
    @AppStorage(Pref.pomoFocusSound) private var focusSound = AmbientSound.off.rawValue
    @AppStorage(Pref.pomoBreakSound) private var breakSound = AmbientSound.off.rawValue
    /// Adjusting the phase duration on the ruler.
    @State private var editing = false
    @ObservedObject private var timers = TimerService.shared
    /// The stopwatch started by this button (those from the Timers widget stay there).
    @AppStorage("pomoStopwatch") private var stopwatchID = ""

    var body: some View {
        Group {
            if compact { row }
            // Resumed from the notch with the ruler open: duration cannot change while running.
            else if editing && !pomo.isRunning { editor } else { timer }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { pomo.refreshDay() }
    }

    private var editor: some View {
        VStack(spacing: 8) {
            Text("\(pomo.phase.title): \(Int(pomo.total / 60)) min")
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
            ruler()
            Button(String(localized: "done.ready", defaultValue: "Done")) { editing = false }.controlSize(.small)
        }
        .frame(maxWidth: 300)
    }

    private func ruler(horizontalOnly: Bool = false) -> some View {
        DurationRuler(minutes: Binding(get: { Int(pomo.total / 60) }, set: { pomo.setLength($0) }),
                      range: 1...(pomo.phase == .shortBreak ? 60 : 120), tint: pomo.phase.tint,
                      horizontalOnly: horizontalOnly)
            .frame(height: 46)
    }

    /// Stopped at the start of a phase, the ruler adjusts its duration. Hide it while counting down or paused: an
    /// accidental swipe would reset elapsed time.
    nonisolated static func showsRuler(isRunning: Bool, started: Bool) -> Bool { !isRunning && !started }

    private var row: some View {
        VStack(spacing: 8) {
            let idle = Self.showsRuler(isRunning: pomo.isRunning, started: pomo.started)
            if idle, let watch = Self.stopwatch(stopwatchID, in: timers.timers) {
                stopwatchRow(watch)
            } else if idle {
                HStack(spacing: 4) {
                    chip(String(localized: "Focus"), .focus)
                    chip(String(localized: "Break"), .shortBreak)
                    chip(String(localized: "Long"), .longBreak)
                    Spacer(minLength: 2)
                    Text(TimerService.clock(pomo.remaining))
                        .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(pomo.phase.tint)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                ruler(horizontalOnly: true)
                HStack(spacing: 6) {
                    startButton(String(localized: "Start timer"), height: 30)
                    roundAmbientMenu
                    roundButton("forward.end.fill", help: String(localized: "Skip phase")) { pomo.skip() }
                    roundButton("stopwatch", help: String(localized: "Stopwatch")) {
                        if let id = timers.startStopwatch() { stopwatchID = id.uuidString }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    roundButton(pomo.isRunning ? "pause.fill" : "play.fill", help: pomo.isRunning ? String(localized: "Pause") : String(localized: "Resume")) { pomo.toggle() }
                    roundButton("xmark", help: String(localized: "Restart")) { pomo.reset() }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: -2) {
                        Text(TimerService.clock(pomo.remaining))
                            .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                            .contentTransition(.numericText())
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Text(pomo.phase.title).font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(pomo.phase.tint)
                }
                HStack(spacing: 6) {
                    focusDots
                    Spacer(minLength: 0)
                    roundAmbientMenu
                    roundButton("forward.end.fill", help: String(localized: "Skip phase")) { pomo.skip() }
                }
            }
        }
        .frame(maxWidth: 320)
    }

    nonisolated static func stopwatch(_ id: String, in timers: [NotchTimer]) -> NotchTimer? {
        timers.first { $0.isStopwatch && $0.id.uuidString == id }
    }

    /// Replace the ruler while the stopwatch exists, as in the original: pause, close, and a large time display.
    private func stopwatchRow(_ watch: NotchTimer) -> some View {
        HStack(spacing: 6) {
            roundButton(watch.isRunning ? "pause.fill" : "play.fill", help: watch.isRunning ? String(localized: "Pause") : String(localized: "Resume")) { timers.toggle(watch.id) }
            roundButton("xmark", help: String(localized: "Close the stopwatch")) { timers.cancel(watch.id) }
            Spacer(minLength: 4)
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                VStack(alignment: .trailing, spacing: -2) {
                    Text(watch.clock(at: context.date))
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text("Stopwatch").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.orange)
            }
        }
    }

    private func chip(_ title: String, _ phase: PomodoroService.Phase) -> some View {
        let on = pomo.phase == phase
        return Button { pomo.select(phase) } label: {
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(on ? phase.tint : .secondary)
                .padding(.horizontal, 8).frame(height: 24)
                .background(on ? phase.tint.opacity(0.22) : .white.opacity(0.08), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func startButton(_ title: String, height: CGFloat) -> some View {
        Button { pomo.toggle() } label: {
            Label(title, systemImage: pomo.isRunning ? "pause.fill" : "play.fill")
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: height)
                .background(pomo.phase.tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var focusDots: some View {
        HStack(spacing: 5) {
            ForEach(0..<4) { i in
                Circle().fill(i < pomo.completedFocus % 4 || (pomo.completedFocus > 0 && pomo.completedFocus % 4 == 0 && pomo.phase != .focus) ? Color.red : .white.opacity(0.2))
                    .frame(width: 8, height: 8)
            }
            Text("\(pomo.completedFocus) focus session(s) today").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }

    private var ambient: Binding<String> { pomo.phase == .focus ? $focusSound : $breakSound }

    private var timer: some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().stroke(pomo.phase.tint.opacity(0.22), lineWidth: 7)
                Circle().trim(from: 0, to: max(pomo.progress, 0.003))
                    .stroke(pomo.phase.tint, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.5), value: pomo.progress)
                VStack(spacing: 0) {
                    Text(TimerService.clock(pomo.remaining))
                        .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                    Text(pomo.phase.title).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { if !pomo.isRunning { editing = true } }
                .help(pomo.isRunning ? "Pause to change the duration" : "Change the duration on the ruler")
            }
            .frame(width: 128, height: 128)

            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: Binding(get: { pomo.phase }, set: { pomo.select($0) })) {
                    Text("Focus").tag(PomodoroService.Phase.focus)
                    Text("Break").tag(PomodoroService.Phase.shortBreak)
                    Text("Long").tag(PomodoroService.Phase.longBreak)
                }
                .pickerStyle(.segmented).labelsHidden()
                HStack(spacing: 8) {
                    startButton(pomo.isRunning ? String(localized: "Pause") : String(localized: "Start"), height: 30)
                    roundButton("arrow.counterclockwise", help: String(localized: "Restart")) { pomo.reset() }
                    roundButton("forward.end.fill", help: String(localized: "Skip phase")) { pomo.skip() }
                }
                HStack(spacing: 5) {
                    focusDots
                    Spacer(minLength: 0)
                    ambientMenu
                }
            }
            .frame(maxWidth: 230)
        }
    }

    /// The same menu on the row's circle: the entire circle is clickable.
    private var roundAmbientMenu: some View {
        ambientChoices {
            Image(systemName: ambientSymbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 30).background(.white.opacity(0.12), in: Circle()).contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain)
    }

    private var ambientSymbol: String {
        ambient.wrappedValue == AmbientSound.rain.rawValue ? "cloud.rain.fill"
            : ambient.wrappedValue == AmbientSound.brown.rawValue ? "waveform" : "speaker.slash"
    }

    private func ambientChoices<L: View>(@ViewBuilder label: () -> L) -> some View {
        Menu {
            Picker("Sound for this phase", selection: ambient) {
                ForEach(AmbientSound.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.inline)
        } label: { label() }
        .menuIndicator(.hidden).fixedSize()
        .help("Sound for this phase")
        .onChange(of: ambient.wrappedValue) { _, _ in pomo.updateAmbient() }
    }

    /// Current phase sound: rain during breaks, noise during focus, or none.
    private var ambientMenu: some View {
        ambientChoices { Image(systemName: ambientSymbol).font(.system(size: 11)) }
            .menuStyle(.borderlessButton)
    }

    private func roundButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 30).background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain).help(help)
    }
}
