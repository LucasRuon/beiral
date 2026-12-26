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
                LabeledContent(service.access == .unknown ? "Falta permitir o acesso ao Calendário." : "Sem acesso ao Calendário.") {
                    if service.access == .unknown {
                        Button("Permitir") { service.requestAccess() }
                    } else {
                        Button("Abrir Ajustes do Sistema") { CalendarWidget.openPrivacySettings("Calendars") }
                    }
                }
            }
        }
        AreaSettings(area: .calendar, key: Pref.calendarArea,
                     text: "O mês e a agenda do dia numa área do menu. Desligada, o widget volta à área Widgets se não estiver no Nook.")
        Section("No notch") {
            Toggle("Contagem até o próximo evento", isOn: $countdown)
                .onChange(of: countdown) { _, on in
                    if on && service.access == .unknown { service.requestAccess() }
                }
            Picker("Começar a contagem", selection: $lead) {
                ForEach([1, 5, 10, 15, 30, 60], id: \.self) { Text("\($0) min antes").tag($0) }
            }
            .disabled(!countdown)
            Toggle("Somente reuniões (com link de Meet, Zoom ou Teams)", isOn: $onlyMeetings).disabled(!countdown)
            Toggle("Mostrar o tempo decorrido durante o evento", isOn: $elapsed).disabled(!countdown)
            if !activities {
                Text("As Live Activities estão desligadas: a contagem não aparece.").font(.callout).foregroundStyle(.orange)
            }
            Text("Passe o mouse para ver o título. Quando uma reunião começa, um cartão com Participar fica 5 minutos sob o notch.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("No widget") {
            Picker("Dias anteriores ao escolhido", selection: $daysBack) { ForEach([0, 1, 3, 7], id: \.self) { Text(days($0)).tag($0) } }
            Picker("Dias à frente", selection: $daysAhead) { ForEach([0, 1, 3, 7, 14], id: \.self) { Text(days($0)).tag($0) } }
            Toggle("Eventos de dia inteiro", isOn: $allDay)
            Toggle("Eventos de hoje que já passaram", isOn: $past)
            Toggle("Eventos de vários dias", isOn: $multiDay)
        }
        Section("Calendários a exibir") {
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
                Text(service.access == .granted ? "Nenhum calendário neste Mac." : "A lista aparece com o acesso permitido.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Contas de Internet…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!)
                }
                Button("Abrir o Calendário") { CalendarApp.open() }
            }
        }
        .onAppear { service.reload(); sources = service.sources() }
        .onChange(of: service.access) { _, _ in sources = service.sources() }
    }

    private func days(_ n: Int) -> String { n == 0 ? "Nenhum" : n == 1 ? "1 dia" : "\(n) dias" }

    private func shown(_ id: String) -> Binding<Bool> {
        Binding(get: { !hidden.contains(id) }, set: { on in
            if on { hidden.remove(id) } else { hidden.insert(id) }
            UserDefaults.standard.set(hidden.sorted(), forKey: Pref.calendarHidden)
        })
    }
}
