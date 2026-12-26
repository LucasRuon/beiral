import AppKit
import AVFoundation
import Contacts
import CoreBluetooth
import CoreLocation
import EventKit
import Speech

/// Situação de uma permissão do macOS. `off` e `on` são para as que o sistema não deixa consultar:
/// ali só dá para dizer se o recurso está ligado no Beiral.
enum PermissionState: Equatable {
    case granted, denied, notAsked, on, off, unknown

    var title: String {
        switch self {
        case .granted: "Concedida"
        case .denied: "Negada"
        case .notAsked: "Não concedida"
        case .on: "Recurso ligado"
        case .off: "Recurso desligado"
        case .unknown: "O macOS pergunta no primeiro uso"
        }
    }
}

/// O que o botão da linha faz.
enum PermissionAction: Equatable {
    case request(String), openSettings, none
}

/// As permissões que o Beiral usa. Nada aqui é pedido sozinho: só quando você clica.
enum AppPermission: String, CaseIterable, Identifiable {
    case accessibility, fullDisk, screenAudio, calendar, reminders, contacts
    case bluetooth, location, downloads, camera, microphone, speech, automation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: "Acessibilidade"
        case .fullDisk: "Acesso total ao disco"
        case .screenAudio: "Gravação de Tela e Áudio do Sistema"
        case .calendar: "Calendário"
        case .reminders: "Lembretes"
        case .contacts: "Contatos"
        case .bluetooth: "Bluetooth"
        case .location: "Localização"
        case .downloads: "Pasta Downloads"
        case .camera: "Câmera"
        case .microphone: "Microfone"
        case .speech: "Reconhecimento de Fala"
        case .automation: "Automação"
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .fullDisk: "internaldrive"
        case .screenAudio: "waveform"
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.circle"
        case .bluetooth: "headphones"
        case .location: "location"
        case .downloads: "arrow.down.circle"
        case .camera: "camera"
        case .microphone: "mic"
        case .speech: "text.bubble"
        case .automation: "gearshape.2"
        }
    }

    var why: String {
        switch self {
        case .accessibility: "HUD: usar as teclas de volume e brilho sem o HUD do macOS. Área de transferência: colar direto no app."
        case .fullDisk: "Mensagens: ler o banco do app Mensagens, somente leitura."
        case .screenAudio: "Captura de tela e de janela. Música: barras que seguem o som de verdade, e o volume por app."
        case .calendar: "Calendário: mostrar e criar eventos."
        case .reminders: "Calendário: mostrar, criar e concluir lembretes."
        case .contacts: "Mensagens: nomes no lugar de números."
        case .bluetooth: "Live Activities: avisar quando fones e AirPods conectam."
        case .location: "Clima: a previsão de onde você está, com posição aproximada."
        case .downloads: "Live Activities: andamento dos downloads."
        case .camera: "Mirror (espelho, sem gravar) e a câmera na gravação de tela."
        case .microphone: "Prompter por voz, notas de voz e gravação de tela."
        case .speech: "Prompter por voz, reconhecida no próprio Mac."
        case .automation: "Controlar Music e Spotify e enviar pelo Mensagens."
        }
    }

    func title(for state: PermissionState) -> String {
        // Só fica sem resposta quando não existe banco do Mensagens para tentar abrir.
        if self == .fullDisk && state == .unknown { return "Não foi possível verificar" }
        if self == .screenAudio && state == .denied { return "Não concedida" }
        return state.title
    }

    var settingsPane: String {
        switch self {
        case .accessibility: "Privacy_Accessibility"
        case .fullDisk: "Privacy_AllFiles"
        case .screenAudio: "Privacy_ScreenCapture"
        case .calendar: "Privacy_Calendars"
        case .reminders: "Privacy_Reminders"
        case .contacts: "Privacy_Contacts"
        case .bluetooth: "Privacy_Bluetooth"
        case .location: "Privacy_LocationServices"
        case .downloads: "Privacy_FilesAndFolders"
        case .camera: "Privacy_Camera"
        case .microphone: "Privacy_Microphone"
        case .speech: "Privacy_SpeechRecognition"
        case .automation: "Privacy_Automation"
        }
    }

    var settingsURL: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsPane)")! }

    /// Permissão pedida e negada o macOS não pergunta de novo: só resta abrir os Ajustes do Sistema.
    func action(for state: PermissionState) -> PermissionAction {
        switch state {
        case .granted: .none
        case .denied: .openSettings
        case .unknown: .openSettings
        case .on: .openSettings
        case .off: .request("Ligar")
        case .notAsked:
            switch self {
            // Estas duas o usuário concede na lista dos Ajustes do Sistema.
            case .accessibility, .screenAudio: .request("Conceder")
            case .fullDisk: .openSettings
            default: .request("Permitir")
            }
        }
    }

    // MARK: Estado (consultar nunca faz o macOS perguntar nada)

    @MainActor func state(_ d: UserDefaults = .standard) -> PermissionState {
        switch self {
        case .accessibility:
            HUDService.hasAccessibility
                ? Self.feature(on: (d.bool(forKey: Pref.hudEnabled) && d.bool(forKey: Pref.hudReplaceSystem))
                               || (d.bool(forKey: Pref.clipboardHistory) && d.bool(forKey: Pref.clipboardPasteDirect))) : .notAsked
        case .fullDisk: Self.diskState(path: NSString(string: "~/Library/Messages/chat.db").expandingTildeInPath)
        case .screenAudio:
            // O macOS só responde sim ou não e só pergunta uma vez: depois do primeiro pedido, restam os Ajustes.
            SpectrumAnalyzer.hasPermission ? .granted
                : d.bool(forKey: Pref.screenAudioAsked) ? .denied : .notAsked
        case .calendar: Self.eventState(.event)
        case .reminders: Self.eventState(.reminder)
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized, .limited: .granted
            case .notDetermined: .notAsked
            default: .denied
            }
        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: d.bool(forKey: Pref.laBluetooth) ? .granted : .off
            case .notDetermined: .notAsked
            default: .denied
            }
        case .location:
            switch LocationProvider.shared.authorization {
            case .notDetermined: .notAsked
            case .denied, .restricted: .denied
            // Com uma cidade escolhida o recurso está em uso: a linha não oferece trocá-la pela posição.
            default: Self.feature(on: d.bool(forKey: WidgetKind.weather.prefKey) && !(d.string(forKey: Pref.weatherSource) ?? "").isEmpty)
            }
        // Ler a pasta para descobrir já faria o macOS perguntar.
        case .downloads: d.bool(forKey: Pref.laDownloads) && d.bool(forKey: Pref.liveActivities) ? .on : .off
        case .camera: Self.captureState(.video)
        case .microphone: Self.captureState(.audio)
        case .speech:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: .granted
            case .notDetermined: .notAsked
            default: .denied
            }
        case .automation: .unknown
        }
    }

    /// Permissão dada com o recurso desligado não serve para nada: a linha oferece ligar.
    static func feature(on: Bool) -> PermissionState { on ? .granted : .off }

    /// `open` de um arquivo protegido falha sem perguntar nada; sem o arquivo não há como saber.
    static func diskState(path: String) -> PermissionState {
        let fd = open(path, O_RDONLY | O_NONBLOCK)
        if fd >= 0 { close(fd); return .granted }
        return errno == EPERM || errno == EACCES ? .notAsked : .unknown
    }

    private static func eventState(_ type: EKEntityType) -> PermissionState {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    private static func captureState(_ type: AVMediaType) -> PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    // MARK: Pedido

    @MainActor func request() {
        switch self {
        // O botão promete o recurso, não só a permissão: liga a opção que a usa.
        case .accessibility:
            UserDefaults.standard.set(true, forKey: Pref.hudEnabled)
            UserDefaults.standard.set(true, forKey: Pref.hudReplaceSystem)
            if !HUDService.hasAccessibility { HUDService.requestAccessibility() }
        case .screenAudio:
            // Só a permissão: a captura também a usa, e o espectro tem a chave dele em Ajustes > Música.
            if !SpectrumAnalyzer.hasPermission {
                UserDefaults.standard.set(true, forKey: Pref.screenAudioAsked)
                SpectrumAnalyzer.requestPermission()
            }
        case .calendar: CalendarService.shared.requestAccess()
        case .reminders: CalendarService.shared.requestReminderAccess()
        case .contacts: ContactNames.shared.request()
        case .bluetooth:
            // Ligar o aviso é o que pede a permissão.
            UserDefaults.standard.set(true, forKey: Pref.liveActivities)
            UserDefaults.standard.set(true, forKey: Pref.laBluetooth)
            BluetoothMonitor.shared.start()
        case .location:
            UserDefaults.standard.set(true, forKey: WidgetKind.weather.prefKey)
            LocationProvider.shared.requestAuthorization()
            if WeatherService.shared.source == .none { WeatherService.shared.use(.current) }
        case .downloads:
            UserDefaults.standard.set(true, forKey: Pref.liveActivities)
            UserDefaults.standard.set(true, forKey: Pref.laDownloads)
        case .camera: Self.requestCapture(.video)
        case .microphone: Self.requestCapture(.audio)
        case .speech: Self.requestSpeech()
        case .fullDisk, .automation: NSWorkspace.shared.open(settingsURL)
        }
    }

    // Fora da MainActor: os blocos de resposta chegam em outra fila.
    private nonisolated static func requestCapture(_ type: AVMediaType) {
        AVCaptureDevice.requestAccess(for: type) { _ in }
    }

    private nonisolated static func requestSpeech() {
        SFSpeechRecognizer.requestAuthorization { _ in }
    }
}
