import SwiftUI

struct LockScreenSettings: View {
    @AppStorage(Pref.lockWidgets) private var enabled = false
    @AppStorage(Pref.lockMusic) private var music = true
    @AppStorage(Pref.lockArtwork) private var artwork = false
    @AppStorage(Pref.lockBackground) private var background = true
    @AppStorage(Pref.lockLayout) private var layout = LockLayout.centered.rawValue
    @AppStorage(Pref.lockLyrics) private var lyrics = false
    @AppStorage(Pref.lockLyricsSize) private var lyricsSize = LockLyricsSize.medium.rawValue
    @AppStorage(Pref.lockPosition) private var position = LockLayoutMath.defaultPosition
    @AppStorage(Pref.lockBattery) private var battery = true
    @AppStorage(Pref.lockTimers) private var timers = true
    @AppStorage(Pref.lockCalendar) private var calendar = false
    @AppStorage(Pref.lockTodos) private var todos = false
    @AppStorage(Pref.lockAgents) private var agents = false
    @AppStorage(Pref.lockStatusRow) private var statusRow = false
    @AppStorage(LockStatus.event.key) private var rowEvent = true
    @AppStorage(Pref.lockVolumeControl) private var volumeControl = false
    @AppStorage(Pref.lockBrightnessControl) private var brightnessControl = false
    @AppStorage(Pref.lockVolumeIndicator) private var volumeIndicator = false
    @AppStorage(Pref.lockBrightnessIndicator) private var brightnessIndicator = false
    @AppStorage(Pref.lockAwake) private var awake = LockAwakeMode.never.rawValue
    @AppStorage(Pref.lockGlass) private var glass = false
    @AppStorage(Pref.lockDarker) private var darker = false
    @AppStorage(Pref.unlockSound) private var sound = true
    @AppStorage(Pref.lockSoundName) private var lockSound = ""
    @AppStorage(Pref.unlockSoundName) private var unlockSound = "Blow"
    @AppStorage(Pref.unlockAnimation) private var unlockAnimation = true
    @ObservedObject private var events = CalendarService.shared
    private let available = LockScreenOverlay.shared.isAvailable
    private let sounds = SystemSounds.names()

    var body: some View {
        if available {
            Section("Sobre a tela de bloqueio") {
                Toggle("Mostrar música e widgets com o Mac bloqueado", isOn: $enabled)
                Text("Usa uma API privada do macOS, que pode mudar numa atualização: se ela sumir, nada é mostrado. O que estiver ligado abaixo fica visível para quem olhar a tela, e os controles funcionam sem a senha.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Pré-visualizar por 10 segundos") { LockScreenOverlay.shared.preview() }
            }
            Section("Tocando agora") {
                Toggle("Música tocando, com controles", isOn: $music)
                Group {
                    Toggle("Capa em tela cheia", isOn: $artwork)
                    Toggle("Fundo animado", isOn: $background).disabled(!artwork)
                    Toggle("Letra sincronizada", isOn: $lyrics)
                    if lyrics {
                        Text("Para buscar a letra, o título, o artista, o álbum e a duração são enviados ao LRCLIB (lrclib.net).")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Picker("Tamanho da letra", selection: $lyricsSize) {
                        ForEach(LockLyricsSize.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .disabled(!lyrics)
                    Picker("Arranjo em tela cheia", selection: $layout) {
                        ForEach(LockLayout.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .disabled(!artwork || !lyrics)
                }
                .disabled(!music)
                LabeledContent("Posição dos cartões") {
                    HStack {
                        Slider(value: $position, in: LockLayoutMath.positions)
                            .accessibilityLabel("Posição dos cartões")
                        Button("Padrão") { position = LockLayoutMath.defaultPosition }
                            .disabled(position == LockLayoutMath.defaultPosition)
                    }
                }
            }
            Section("Widgets") {
                Toggle("Bateria", isOn: $battery)
                Toggle("Timer e Pomodoro em andamento", isOn: $timers)
                Toggle("Próximo compromisso do Calendário", isOn: $calendar)
                    .onChange(of: calendar) { _, on in askCalendar(on) }
                if calendar { calendarDenied }
                Toggle("To-dos pendentes", isOn: $todos)
                Toggle("Agentes de IA trabalhando", isOn: $agents)
                if agents {
                    Text("Aparecem só o nome do projeto e o estado, nunca pedidos ou comandos. Com o modo privacidade, nem o nome do projeto.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Linha de status") {
                Toggle("Mostrar widgets pequenos numa linha", isOn: $statusRow)
                    .onChange(of: statusRow) { _, on in askCalendar(on && rowEvent) }
                if statusRow {
                    ForEach(LockStatus.allCases) { LockStatusToggle(status: $0, onEnable: $0 == .event ? { askCalendar(true) } : nil) }
                    if rowEvent && !calendar { calendarDenied }
                    Text("Cada um só aparece quando há o que mostrar. Clima, sol e ar pedem o widget Clima ligado; Uso de IA pede os agentes; o compromisso pede o acesso ao Calendário.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Controles nas bordas") {
                Toggle("Controle de volume (borda direita)", isOn: $volumeControl)
                Toggle("Controle de brilho (borda esquerda)", isOn: $brightnessControl)
                Toggle("Indicador quando o volume mudar", isOn: $volumeIndicator)
                Toggle("Indicador quando o brilho mudar", isOn: $brightnessIndicator)
            }
            Section("Comportamento") {
                Picker("Manter a tela ativa", selection: $awake) {
                    ForEach(LockAwakeMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if awake != LockAwakeMode.never.rawValue {
                    Text("A tela não apaga sozinha enquanto a condição valer, o que gasta bateria. Fechar a tampa continua pondo o Mac para dormir.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Cartões de vidro", isOn: $glass)
                Toggle("Fundos mais escuros", isOn: $darker)
            }
        } else {
            Section("Sobre a tela de bloqueio") {
                Label("Este macOS não oferece a API usada para desenhar sobre o bloqueio.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
        Section("Ao bloquear e desbloquear") {
            Toggle(available ? "Mostrar o cadeado no notch" : "Mostrar o cadeado abrindo", isOn: $unlockAnimation)
            if unlockAnimation { ActivitiesOffNotice(what: "o cadeado abrindo não aparece") }
            if available && !enabled {
                Text("Só o cadeado abrindo, ao desbloquear. O fechado, durante o bloqueio, pede a primeira chave desta página.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Toggle("Tocar sons", isOn: $sound)
            soundPicker("Som ao bloquear", $lockSound).disabled(!sound)
            soundPicker("Som ao desbloquear", $unlockSound).disabled(!sound)
        }
    }

    private func askCalendar(_ on: Bool) {
        if on && events.access == .unknown { events.requestAccess() }
    }

    @ViewBuilder private var calendarDenied: some View {
        if events.access == .denied {
            Text("Falta o acesso ao Calendário em Ajustes do Sistema > Privacidade e Segurança > Calendários.")
                .font(.callout).foregroundStyle(.orange)
        }
    }

    private func soundPicker(_ title: String, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            Text("Nenhum").tag("")
            ForEach(sounds, id: \.self) { Text($0).tag($0) }
        }
        .onChange(of: value.wrappedValue) { _, name in NSSound(named: name)?.play() }
    }
}

private struct LockStatusToggle: View {
    let status: LockStatus
    let onEnable: (() -> Void)?
    @AppStorage private var on: Bool

    init(status: LockStatus, onEnable: (() -> Void)? = nil) {
        self.status = status
        self.onEnable = onEnable
        _on = AppStorage(wrappedValue: status.onByDefault, status.key)
    }

    var body: some View {
        Toggle(status.title, isOn: $on).onChange(of: on) { _, on in if on { onEnable?() } }
    }
}
