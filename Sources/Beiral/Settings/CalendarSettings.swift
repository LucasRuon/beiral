import SwiftUI

/// Ajustes > Calendário: a contagem no notch e o que o widget mostra.
struct CalendarSettings: View {
    @AppStorage(Pref.calendarCountdown) private var countdown = false
    @AppStorage(Pref.calendarLead) private var lead = 15
    @AppStorage(Pref.calendarOnlyMeetings) private var onlyMeetings = false
    @AppStorage(Pref.calendarElapsed) private var elapsed = false
    @AppStorage(Pref.liveActivities) private var activities = true
    @AppStorage(Pref.calendarDaysBack) private var daysBack = 0
    @AppStorage(Pref.calendarDaysAhead) private var daysAhead = 0
    @AppStorage(Pref.calendarAllDay) private var allDay = true
    @AppStorage(Pref.calendarPast) private var past = true
    @AppStorage(Pref.calendarMultiDay) private var multiDay = true
    @ObservedObject private var service = CalendarService.shared
    @State private var sources: [CalendarSource] = []
    @State private var hidden = Set(UserDefaults.standard.stringArray(forKey: Pref.calendarHidden) ?? [])

    var body: some View {
        if service.access != .granted {
            Section {
                LabeledContent(service.access == .unknown ? "Calendar access still needs to be allowed." : "No access to Calendar.") {
                    if service.access == .unknown {
                        Button("Allow") { service.requestAccess() }
                    } else {
                        Button("Open System Settings") { CalendarWidget.openPrivacySettings("Calendars") }
                    }
                }
            }
        }
        AreaSettings(area: .calendar, key: Pref.calendarArea,
                     text: String(localized: "The month and the day’s agenda in a menu area. When off, the widget goes back to the Widgets area if it isn’t in Home."))
        Section("In the notch") {
            Toggle("Countdown to the Next Event", isOn: $countdown)
                .onChange(of: countdown) { _, on in
                    if on && service.access == .unknown { service.requestAccess() }
                }
            Picker("Start the countdown", selection: $lead) {
                ForEach([1, 5, 10, 15, 30, 60], id: \.self) { Text("\($0) min before").tag($0) }
            }
            .disabled(!countdown)
            Toggle("Meetings only (with a Meet, Zoom or Teams link)", isOn: $onlyMeetings).disabled(!countdown)
            Toggle("Show elapsed time during the event", isOn: $elapsed).disabled(!countdown)
            if !activities {
                Text("Live Activities are off: the countdown doesn’t appear.").font(.callout).foregroundStyle(.orange)
            }
            Text("Hover to see the title. When a meeting starts, a card with Join stays under the notch for 5 minutes.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("In the Widget") {
            Picker("Days before the selected one", selection: $daysBack) { ForEach([0, 1, 3, 7], id: \.self) { Text(days($0)).tag($0) } }
            Picker("Days ahead", selection: $daysAhead) { ForEach([0, 1, 3, 7, 14], id: \.self) { Text(days($0)).tag($0) } }
            Toggle("All-day events", isOn: $allDay)
            Toggle("Today’s past events", isOn: $past)
            Toggle("Multi-day events", isOn: $multiDay)
        }
        Section("Calendars to show") {
            ForEach(sources) { source in
                Toggle(isOn: shown(source.id)) {
                    HStack(spacing: 6) {
                        Circle().fill(source.color.map(Color.init(cgColor:)) ?? .accentColor).frame(width: 9, height: 9)
                        Text(source.title)
                        Text(source.account).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if sources.isEmpty {
                Text(service.access == .granted ? "No calendars on this Mac." : "The list appears once access is allowed.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Internet Accounts…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!)
                }
                Button("Open Calendar") { CalendarApp.open() }
            }
        }
        .onAppear { service.reload(); sources = service.sources() }
        .onChange(of: service.access) { _, _ in sources = service.sources() }
    }

    private func days(_ n: Int) -> String { n == 0 ? String(localized: "None") : n == 1 ? String(localized: "1 day") : String(localized: "\(n) days") }

    private func shown(_ id: String) -> Binding<Bool> {
        Binding(get: { !hidden.contains(id) }, set: { on in
            if on { hidden.remove(id) } else { hidden.insert(id) }
            UserDefaults.standard.set(hidden.sorted(), forKey: Pref.calendarHidden)
        })
    }
}
