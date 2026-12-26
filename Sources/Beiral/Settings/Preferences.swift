import Foundation

enum NotchStyle: String, CaseIterable, Identifiable {
    case classic, glass
    var id: String { rawValue }
    var title: String { self == .classic ? String(localized: "Classic") : String(localized: "Glass") }
}

/// O que aparece no notch fechado (atividades e música): Compacto usa ícone e texto curto; Inline põe nome e valor
/// nas laterais, tudo na altura da câmera.
enum ClosedStyle: String, CaseIterable, Identifiable {
    case compact, inline
    var id: String { rawValue }
    var title: String { self == .compact ? String(localized: "Compact") : String(localized: "Inline") }
}

/// Como os arquivos do Tray aparecem ao lado do notch fechado.
enum TrayBesideStyle: String, CaseIterable, Identifiable {
    case count, thumbnails
    var id: String { rawValue }
    var title: String { self == .count ? String(localized: "Icon and counter") : String(localized: "Thumbnails") }
}

/// Som ao mudar o volume pelas teclas, quando o Beiral substitui o HUD do macOS.
enum VolumeSound: String, CaseIterable, Identifiable {
    case system, always, never
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: String(localized: "Like macOS")
        case .always: String(localized: "Always")
        case .never: String(localized: "Never")
        }
    }

    /// ⇧ inverte a escolha naquele toque, como o macOS faz.
    func plays(systemFeedback: Bool, shift: Bool) -> Bool {
        let base = switch self {
        case .system: systemFeedback
        case .always: true
        case .never: false
        }
        return base != shift
    }
}

/// O que ainda aparece com um app em tela cheia (só vale com "Esconder o notch em tela cheia" ligado).
enum FullscreenItem: String, CaseIterable, Identifiable {
    case hud, timerDone, timer, calendar, music, battery, bluetooth, downloads, messages, agents, approvals, unlock, updates, conversion, trayFiles, recording
    var id: String { rawValue }
    var prefKey: String { "fullscreen." + rawValue }
    /// De fábrica só o que você acabou de pedir: a tecla de volume e o timer que você iniciou.
    var defaultValue: Bool { self == .hud || self == .timerDone || self == .recording }
    var title: String {
        switch self {
        case .hud: String(localized: "Volume, brightness and Caps Lock")
        case .timerDone: String(localized: "Timer ended")
        case .timer: String(localized: "Timer and Pomodoro countdown")
        case .calendar: String(localized: "Upcoming events and meetings")
        case .music: String(localized: "Music playing")
        case .battery: String(localized: "Battery")
        case .bluetooth: String(localized: "Headphones and Bluetooth accessories")
        case .downloads: String(localized: "Downloads")
        case .messages: String(localized: "Messages")
        case .agents: String(localized: "Agents working")
        case .approvals: String(localized: "Agent permission requests")
        case .unlock: String(localized: "Padlock on unlock")
        case .updates: String(localized: "New version notice")
        case .conversion: String(localized: "File conversion")
        case .trayFiles: String(localized: "Shelf files next to the notch")
        case .recording: String(localized: "Screen recording")
        }
    }
    func isOn(_ d: UserDefaults = .standard) -> Bool { d.bool(forKey: prefKey) }
}

/// Forma do notch fechado: o recorte da câmera ou uma ilha flutuante com cantos redondos.
enum IslandMode: String, CaseIterable, Identifiable {
    case auto, always, never
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: String(localized: "Automatic")
        case .always: String(localized: "Always island")
        case .never: String(localized: "Always notch")
        }
    }
}

enum DisplayChoice: String, CaseIterable, Identifiable {
    case notchScreen, mainScreen, allScreens, chosen
    var id: String { rawValue }
    var title: String {
        switch self {
        case .notchScreen: String(localized: "Display with notch")
        case .mainScreen: String(localized: "Main display")
        case .allScreens: String(localized: "All displays")
        case .chosen: String(localized: "Chosen displays")
        }
    }
}

/// Chaves do UserDefaults. As views usam @AppStorage com as mesmas chaves.
enum Pref {
    static let style = "style"
    static let closedStyle = "closedStyle"
    static let openOnHover = "openOnHover"
    static let keepOpenTyping = "keepOpenTyping"
    static let openDelay = "openDelay"
    static let closeDelay = "closeDelay"
    static let displays = "displays"
    static let chosenDisplays = "chosenDisplays"
    /// Antes da fase 34; hoje só serve para migrar para `fullscreenMode`.
    static let hideInFullscreen = "hideInFullscreen"
    static let islandMode = "islandMode"
    static let unlockSound = "unlockSound"
    static let unlockAnimation = "unlockAnimation"
    static let lockWidgets = "lockWidgets"
    static let lockMusic = "lockMusic"
    static let lockBattery = "lockBattery"
    static let lockTimers = "lockTimers"
    static let lockCalendar = "lockCalendar"
    static let lockTodos = "lockTodos"
    static let lockArtwork = "lockArtwork"
    static let lockBackground = "lockBackground"
    static let lockLayout = "lockLayout"
    static let lockLyrics = "lockLyrics"
    static let lockLyricsSize = "lockLyricsSize"
    static let lockPosition = "lockPosition"
    static let lockAgents = "lockAgents"
    static let lockStatusRow = "lockStatusRow"
    static let lockVolumeControl = "lockVolumeControl"
    static let lockBrightnessControl = "lockBrightnessControl"
    static let lockVolumeIndicator = "lockVolumeIndicator"
    static let lockBrightnessIndicator = "lockBrightnessIndicator"
    static let lockAwake = "lockAwake"
    static let lockGlass = "lockGlass"
    static let lockDarker = "lockDarker"
    static let lockSoundName = "lockSoundName"
    static let unlockSoundName = "unlockSoundName"
    static let musicInClosedNotch = "musicInClosedNotch"
    static let realtimeSpectrum = "realtimeSpectrum"
    static let showMenuBarIcon = "showMenuBarIcon"
    static let showWorkspaceNames = "showWorkspaceNames"
    static let workspaceShortcuts = "workspaceShortcuts"
    static let hapticOnOpen = "hapticOnOpen"
    static let matchResolution = "matchDisplayResolution"
    static let hudEnabled = "hudEnabled"
    static let hudStyle = "hudStyle"
    static let hudLabels = "hudLabels"
    static let volumeSound = "volumeSound"
    static let hudVolume = "hudVolume"
    static let hudBrightness = "hudBrightness"
    static let hudCapsLock = "hudCapsLock"
    static let hudReplaceSystem = "hudReplaceSystem"
    static let liveActivities = "liveActivities"
    static let laBattery = "laBattery"
    static let laBluetooth = "laBluetooth"
    static let laDownloads = "laDownloads"
    static let migratedPermissions = "migratedPermissions"
    static let laTimer = "laTimer"
    static let laAgents = "laAgents"
    static let secondBubble = "secondBubble"
    static let downloadStyle = "downloadStyle"
    static let downloadCard = "downloadCard"
    /// Clicar no cartão do download mostra o arquivo no Finder.
    static let downloadReveal = "downloadReveal"
    /// Limite (%) do aviso de bateria fraca.
    static let batteryLow = "batteryLow"
    static let batteryLowWarn = "batteryLowWarn"
    static let batteryPlugged = "batteryPlugged"
    static let batteryUnplugged = "batteryUnplugged"
    static let batteryFull = "batteryFull"
    static let bluetoothCard = "bluetoothCard"
    static let hudAllScreens = "hudAllScreens"
    static let hudColors = "hudColors"
    /// Visualização da música no notch fechado (ver `MusicVisual`).
    static let musicVisual = "musicVisual"
    static let visualColors = "visualColors"
    static let artworkRadius = "artworkRadius"
    static let agents = "agents"
    static let messages = "messages"
    static let laMessages = "laMessages"
    static let messagesHideText = "messagesHideText"
    static let messageStyle = "messageStyle"
    static let messageSeconds = "messageSeconds"
    static let messageQuiet = "messageQuiet"
    static let agentClaude = "agentClaude"
    static let agentCodex = "agentCodex"
    static let agentApprovals = "agentApprovals"
    static let agentCursor = "agentCursor"
    static let agentCopilot = "agentCopilot"
    static let agentAntigravity = "agentAntigravity"
    static let agentGrok = "agentGrok"
    static let agentCopilotApprovals = "agentCopilotApprovals"
    /// Segundos que uma sessão concluída espera pela sua resposta (0 = desligado).
    static let agentReplyWindow = "agentReplyWindow"
    static let agentSound = "agentSound"
    static let agentPrivacy = "agentPrivacy"
    static let agentShowSpeed = "agentShowSpeed"
    static let agentShowTokens = "agentShowTokens"
    static let agentShowDuration = "agentShowDuration"
    static let agentShowModel = "agentShowModel"
    static let agentPrimary = "agentPrimary"
    static let agentLimitRing = "agentLimitRing"
    static let trayPocket = "trayPocket"
    static let trayVideoDownload = "trayVideoDownload"
    static let videoQuality = "videoQuality"
    static let videoFolder = "videoFolder"
    static let videoAutoTrim = "videoAutoTrim"
    static let trayOpenOnDrag = "trayOpenOnDrag"
    static let convertQuality = "convertQuality"
    static let trayMenuBadge = "trayMenuBadge"
    static let trayList = "trayList"
    static let trayBeside = "trayBeside"
    static let trayBesideStyle = "trayBesideStyle"
    static let migratedTrayBeside = "migratedTrayBeside"
    static let pocketInstant = "pocketInstant"
    static let pocketSensitivity = "pocketSensitivity"
    static let pocketAutoHide = "pocketAutoHide"
    static let pocketShortcut = "pocketShortcut"
    static let pocketMultiple = "pocketMultiple"
    static let pocketRestore = "pocketRestore"
    static let pocketSync = "pocketSync"
    static let pocketList = "pocketList"
    static let widgetSelected = "widgetSelected"
    static let widgetsRevision = "widgetsRevision"
    static let clipboardHistory = "clipboardHistory"
    static let clipboardCapture = "clipboardCapture"
    static let clipboardShortcut = "clipboardShortcut"
    /// Salvar o histórico em disco (desligado: só na memória).
    static let clipboardPersist = "clipboardPersist"
    /// Quantos itens não fixados ficam (0 = sem limite).
    static let clipboardLimit = "clipboardLimit"
    static let clipboardKeep = "clipboardKeep"
    static let clipboardClearOnQuit = "clipboardClearOnQuit"
    static let clipboardHideAfterCopy = "clipboardHideAfterCopy"
    static let clipboardFocusSearch = "clipboardFocusSearch"
    static let clipboardCardSize = "clipboardCardSize"
    static let clipboardShowFilters = "clipboardShowFilters"
    static let clipboardShowCategories = "clipboardShowCategories"
    static let clipboardShowIcons = "clipboardShowIcons"
    static let clipboardIgnored = "clipboardIgnored"
    static let clipboardSensitive = "clipboardSensitive"
    static let clipboardSensitiveAction = "clipboardSensitiveAction"
    static let clipboardSensitiveSeconds = "clipboardSensitiveSeconds"
    static let clipboardDetectPasswords = "clipboardDetectPasswords"
    static let clipboardDetectTokens = "clipboardDetectTokens"
    static let clipboardDetectCards = "clipboardDetectCards"
    static let clipboardDetectDocuments = "clipboardDetectDocuments"
    static let clipboardCleanLinks = "clipboardCleanLinks"
    static let clipboardShowInSharing = "clipboardShowInSharing"
    static let clipboardPasteDirect = "clipboardPasteDirect"
    static let clipboardPlainText = "clipboardPlainText"
    static let clipboardOCR = "clipboardOCR"
    static let clipboardLinkPreviews = "clipboardLinkPreviews"
    /// Sem valor de fábrica: a prévia interativa pergunta na primeira vez.
    static let clipboardLinkInteractive = "clipboardLinkInteractive"
    static let clipboardImageQuality = "clipboardImageQuality"
    static let clipboardKeepImages = "clipboardKeepImages"
    static let clipboardSpaceMB = "clipboardSpaceMB"
    static let clipboardStackShortcut = "clipboardStackShortcut"
    static let captureArea = "captureArea"
    static let urlAPI = "urlAPI"
    /// O que havia antes de o Beiral pegar ⇧⌘3, ⇧⌘4 e ⇧⌘5 (sem valor de fábrica).
    static let systemShortcutsBackup = "systemShortcutsBackup"
    static let captureHideIcons = "captureHideIcons"
    static let captureTextLanguage = "captureTextLanguage"
    static let captureTextLineBreaks = "captureTextLineBreaks"
    static let captureShortcuts = "captureShortcuts"
    static let trayModule = "trayModule"
    static let captureModule = "captureModule"
    static let trayDoubleCopy = "trayDoubleCopy"
    static let trayShortcutGestures = "trayShortcutGestures"
    static let traySkipKey = "traySkipKey"
    static let trayIgnoredApps = "trayIgnoredApps"
    static let trayDragFormat = "trayDragFormat"
    static let clipboardSound = "clipboardSound"
    static let captureQuickAccess = "captureQuickAccess"
    static let captureSave = "captureSave"
    static let captureCopy = "captureCopy"
    static let captureCopyFile = "captureCopyFile"
    static let captureToTray = "captureToTray"
    static let captureAnnotate = "captureAnnotate"
    static let captureInverseArrow = "captureInverseArrow"
    static let captureObjectShadow = "captureObjectShadow"
    static let captureExpandCanvas = "captureExpandCanvas"
    static let captureFormat = "captureFormat"
    static let captureFolder = "captureFolder"
    static let captureNamePattern = "captureNamePattern"
    static let captureAskName = "captureAskName"
    static let captureRetinaSuffix = "captureRetinaSuffix"
    static let captureOneX = "captureOneX"
    static let captureSRGB = "captureSRGB"
    static let captureBorder = "captureBorder"
    static let captureFreeze = "captureFreeze"
    static let captureShowCursor = "captureShowCursor"
    static let captureTimerSeconds = "captureTimerSeconds"
    static let captureWindowBackground = "captureWindowBackground"
    static let captureWindowPadding = "captureWindowPadding"
    static let captureWindowShadow = "captureWindowShadow"
    static let captureSound = "captureSound"
    static let captureShutter = "captureShutter"
    static let captureQASide = "captureQASide"
    static let captureQASize = "captureQASize"
    static let captureQATimeout = "captureQATimeout"
    static let captureQASeconds = "captureQASeconds"
    static let captureQACloseAfterDrag = "captureQACloseAfterDrag"
    static let recordPrepBar = "recordPrepBar"
    static let recordCountdown = "recordCountdown"
    static let recordFPS = "recordFPS"
    static let recordResolution = "recordResolution"
    static let recordCursor = "recordCursor"
    static let recordStudio = "recordStudio"
    static let recordClicks = "recordClicks"
    static let recordKeys = "recordKeys"
    static let recordSystemAudio = "recordSystemAudio"
    static let recordMicrophone = "recordMicrophone"
    static let recordMicrophoneID = "recordMicrophoneID"
    static let recordCamera = "recordCamera"
    static let recordCameraID = "recordCameraID"
    static let recordGIFFPS = "recordGIFFPS"
    static let recordGIFWidth = "recordGIFWidth"
    static let recordCopy = "recordCopy"
    static let recordToTray = "recordToTray"
    // O que o app guarda sozinho (sem valor de fábrica).
    static let captureLastDisplay = "captureLastDisplay"
    static let captureLastRect = "captureLastRect"
    static let captureRecent = "captureRecent"
    /// Fim da pausa por tempo, em segundos desde 1970.
    static let clipboardPausedUntil = "clipboardPausedUntil"
    static let migratedClipboard = "migratedClipboard"
    static let pomoFocus = "pomoFocus"
    static let pomoShort = "pomoShort"
    static let pomoLong = "pomoLong"
    static let pomoAutoStart = "pomoAutoStart"
    static let pomoFocusSound = "pomoFocusSound"
    static let pomoBreakSound = "pomoBreakSound"
    static let ambientVolume = "ambientVolume"
    static let timerSound = "timerSound"
    static let terminalTheme = "terminalTheme"
    static let terminalFont = "terminalFont"
    static let terminalFontSize = "terminalFontSize"
    static let prompterLanguage = "prompterLanguage"
    static let prompterCountdown = "prompterCountdown"
    static let prompterShowWords = "prompterShowWords"
    static let terminalDirectory = "terminalDirectory"
    static let terminalCursor = "terminalCursor"
    static let terminalBlink = "terminalBlink"
    static let terminalOptionMeta = "terminalOptionMeta"
    static let terminalKeepOpen = "terminalKeepOpen"
    static let terminalInMenu = "terminalInMenu"
    static let mirrorCamera = "mirrorCamera"
    static let mirrorShape = "mirrorShape"
    static let mirrorAutoStart = "mirrorAutoStart"
    static let weatherSource = "weatherSource"
    static let weatherCity = "weatherCity"
    static let weatherUnit = "weatherUnit"
    static let pulseStyle = "pulseStyle"
    static let pulseInterval = "pulseInterval"
    static let pulseMetrics = "pulseMetrics"
    static let actionColumns = "actionColumns"
    static let lastSeenVersion = "lastSeenVersion"
    static let updateCheck = "updateCheck"
    static let updateLastCheck = "updateLastCheck"
    static let updateAvailable = "updateAvailable"
    static let updateNotified = "updateNotified"
    static let updateSkipped = "updateSkipped"
    static let updateRemindAt = "updateRemindAt"
    static let screenAudioAsked = "screenAudioAsked"
    /// Ordem da fileira do Nook (ver `NookStore`).
    static let nookItems = "nookItems"
    static let nookDividers = "nookDividers"
    static let nookWidth = "nookWidth"
    /// Área mostrada ao abrir o notch: `lastWorkspace` ou o nome de uma `Workspace`.
    static let openWorkspace = "openWorkspace"
    static let lastWorkspace = "last"
    static let openClipboard = "clipboard"
    static let gesturesVertical = "gesturesVertical"
    static let gesturesHorizontal = "gesturesHorizontal"
    static let gesturesInvert = "gesturesInvert"
    static let lockWhileTyping = "lockWhileTyping"
    /// Passar o mouse nas abas do notch fechado mostra informação em vez de abrir.
    static let hoverPeek = "hoverPeek"
    static let songPeek = "songPeek"
    static let autoUnhide = "autoUnhide"
    static let hideMusicWhenFront = "hideMusicWhenFront"
    /// Segundos que a música pausada continua no notch fechado.
    static let inactivityTimeout = "inactivityTimeout"
    /// De onde vem o "Tocando agora" (ver `MediaSource`).
    static let mediaSource = "mediaSource"
    /// Botão extra do player (ver `PlayerAction`).
    static let playerAction = "playerAction"
    static let playerLayout = "playerLayout"
    /// Áreas Música e Calendário no menu.
    static let musicArea = "musicArea"
    static let calendarArea = "calendarArea"
    static let lyrics = "lyrics"
    /// Contagem até o próximo evento no notch fechado.
    static let calendarCountdown = "calendarCountdown"
    /// Minutos antes do evento.
    static let calendarLead = "calendarLead"
    static let calendarOnlyMeetings = "calendarOnlyMeetings"
    static let calendarElapsed = "calendarElapsed"
    /// Calendários desmarcados, por identificador.
    static let calendarHidden = "calendarHidden"
    static let calendarDaysBack = "calendarDaysBack"
    static let calendarDaysAhead = "calendarDaysAhead"
    static let calendarAllDay = "calendarAllDay"
    static let calendarPast = "calendarPast"
    static let calendarMultiDay = "calendarMultiDay"
    /// Volume por app, por identificador (0 a 1; só entra quem não está em 100%).
    static let appVolumes = "appVolumes"
    static let menuStyle = "menuStyle"
    static let showWorkspaceMenu = "showWorkspaceMenu"
    static let roundButtons = "roundButtons"
    static let animationSpeed = "animationSpeed"
    static let emptyNotch = "emptyNotch"
    static let handleTransparent = "handleTransparent"
    static let handleOnHover = "handleOnHover"
    static let fullscreenMode = "fullscreenMode"
    /// ⌃⌘6 abre o histórico no notch em vez da prateleira.
    static let clipboardInNotch = "clipboardInNotch"
    static let migratedAppearance = "migratedAppearance"
    static let migratedNook = "migratedNook"
    static let migratedAgentStyles = "migratedAgentStyles"
    /// Segundos do cartão de conclusão.
    static let agentDoneSeconds = "agentDoneSeconds"
    static let agentThinkingIcon = "agentThinkingIcon"
    static let agentTaskEffect = "agentTaskEffect"
    static let agentChartParticles = "agentChartParticles"
}

enum Preferences {
    /// Downloads e Bluetooth nascem desligados porque ligar faz o macOS pedir permissão: o aviso só aparece quando
    /// você liga. Quem já usava o app antes disso (há preferências gravadas ou a pasta de dados) continua com os dois ligados.
    static func migrate(_ d: UserDefaults, domain: String, hasData: Bool) {
        guard !d.bool(forKey: Pref.migratedPermissions) else { return }
        let saved = d.persistentDomain(forName: domain) ?? [:]
        if !saved.isEmpty || hasData {
            for key in [Pref.laDownloads, Pref.laBluetooth] where saved[key] == nil { d.set(true, forKey: key) }
        }
        d.set(true, forKey: Pref.migratedPermissions)
    }

    /// Quem já usava o app continua vendo o que via: menu no cabeçalho, notch inteiro nas telas sem recorte,
    /// botões em cápsula e a escolha antiga de tela cheia. Quem chega agora recebe os padrões do original.
    static func migrateAppearance(_ d: UserDefaults, existing: Bool) {
        guard !d.bool(forKey: Pref.migratedAppearance) else { return }
        if existing {
            let hid = d.object(forKey: Pref.hideInFullscreen) as? Bool ?? true
            d.set((hid ? FullscreenMode.never : .all).rawValue, forKey: Pref.fullscreenMode)
            d.set(MenuStyle.notch.rawValue, forKey: Pref.menuStyle)
            d.set(EmptyNotch.full.rawValue, forKey: Pref.emptyNotch)
            d.set(false, forKey: Pref.roundButtons)
        }
        d.set(true, forKey: Pref.migratedAppearance)
    }

    /// O Nook de fábrica mudou: quem já usava sem ter mexido na fileira fica com a ordem antiga, agora gravada.
    /// A marca sobrevive a "Redefinir todos os ajustes", para a redefinição levar ao Nook de fábrica atual.
    static func migrateNook(_ d: UserDefaults, existing: Bool) {
        guard !d.bool(forKey: Pref.migratedNook) else { return }
        if existing && d.object(forKey: Pref.nookItems) == nil {
            d.set(NookLayout.previousDefaults.map(\.rawValue), forKey: Pref.nookItems)
        }
        d.set(true, forKey: Pref.migratedNook)
    }

    /// O cartão de conclusão durava 6 s e o ícone era o arco: quem já usava continua assim.
    static func migrateAgentStyles(_ d: UserDefaults, existing: Bool) {
        guard !d.bool(forKey: Pref.migratedAgentStyles) else { return }
        if existing {
            d.set(DoneCardTime.medium.rawValue, forKey: Pref.agentDoneSeconds)
            d.set(ThinkingIcon.ring.rawValue, forKey: Pref.agentThinkingIcon)
        }
        d.set(true, forKey: Pref.migratedAgentStyles)
    }

    /// Ao lado do notch passou a valer o ícone com a contagem: quem já tinha ligado fica com as miniaturas.
    static func migrateTrayBeside(_ d: UserDefaults) {
        guard !d.bool(forKey: Pref.migratedTrayBeside) else { return }
        if d.bool(forKey: Pref.trayBeside) && d.object(forKey: Pref.trayBesideStyle) == nil {
            d.set(TrayBesideStyle.thumbnails.rawValue, forKey: Pref.trayBesideStyle)
        }
        d.set(true, forKey: Pref.migratedTrayBeside)
    }

    /// Gerenciadores de senha que nascem na lista de apps ignorados.
    static let defaultClipboardIgnored = [
        "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal",
        "me.proton.pass.electron",
    ]

    /// Antes, desligar o widget Clipboard também parava o histórico. Agora ele tem chave própria: quem tinha
    /// desligado continua sem histórico.
    static func migrateClipboard(_ d: UserDefaults) {
        guard !d.bool(forKey: Pref.migratedClipboard) else { return }
        if d.object(forKey: WidgetKind.clipboard.prefKey) as? Bool == false { d.set(false, forKey: Pref.clipboardHistory) }
        d.set(true, forKey: Pref.migratedClipboard)
    }

    /// Nunca usado neste Mac: sem preferências gravadas e sem a pasta de dados. Só vale antes de `registerDefaults`.
    static func isFirstRun(_ d: UserDefaults, domain: String, hasData: Bool) -> Bool {
        !hasData && (d.persistentDomain(forName: domain) ?? [:]).isEmpty
    }

    /// Os tempos do original.
    static let defaultOpenDelay = 0.0
    static let defaultCloseDelay = 0.18

    static func registerDefaults() {
        if let id = Bundle.main.bundleIdentifier {
            let hasData = FileManager.default.fileExists(atPath: AgentPaths.support)
            // Antes das outras migrações, que já gravam chaves.
            let existing = !isFirstRun(.standard, domain: id, hasData: hasData)
            migrateAppearance(.standard, existing: existing)
            migrateNook(.standard, existing: existing)
            migrateAgentStyles(.standard, existing: existing)
            migrate(.standard, domain: id, hasData: hasData)
        }
        migrateClipboard(.standard)
        // Antes do registro dos padrões: só enxerga o que foi gravado.
        migrateTrayBeside(.standard)
        UserDefaults.standard.register(defaults: factory)
    }

    /// Os valores de fábrica de todos os ajustes.
    static var factory: [String: Any] {
        var all: [String: Any] = [
            Pref.style: NotchStyle.classic.rawValue,
            Pref.closedStyle: ClosedStyle.compact.rawValue,
            Pref.openOnHover: true,
            Pref.keepOpenTyping: true,
            Pref.openDelay: defaultOpenDelay,
            Pref.closeDelay: defaultCloseDelay,
            Pref.displays: DisplayChoice.allScreens.rawValue,
            Pref.fullscreenMode: FullscreenMode.notch.rawValue,
            Pref.menuStyle: MenuStyle.compact.rawValue,
            Pref.showWorkspaceMenu: true,
            Pref.roundButtons: true,
            Pref.animationSpeed: AnimationSpeed.normal.rawValue,
            Pref.emptyNotch: EmptyNotch.handle.rawValue,
            Pref.handleTransparent: false,
            Pref.handleOnHover: false,
            Pref.clipboardInNotch: false,
            Pref.islandMode: IslandMode.auto.rawValue,
            Pref.unlockSound: true,
            Pref.unlockAnimation: true,
            // Desligado de fábrica: usa API privada e mostra coisas com o Mac bloqueado.
            Pref.lockWidgets: false,
            Pref.lockMusic: true,
            Pref.lockBattery: true,
            Pref.lockTimers: true,
            Pref.lockCalendar: false,
            Pref.lockTodos: false,
            Pref.lockArtwork: false,
            Pref.lockBackground: true,
            Pref.lockLayout: LockLayout.centered.rawValue,
            Pref.lockLyrics: false,
            Pref.lockLyricsSize: LockLyricsSize.medium.rawValue,
            Pref.lockPosition: LockLayoutMath.defaultPosition,
            Pref.lockAgents: false,
            Pref.lockStatusRow: false,
            Pref.lockVolumeControl: false,
            Pref.lockBrightnessControl: false,
            Pref.lockVolumeIndicator: false,
            Pref.lockBrightnessIndicator: false,
            Pref.lockAwake: LockAwakeMode.never.rawValue,
            Pref.lockGlass: false,
            Pref.lockDarker: false,
            Pref.lockSoundName: "",
            Pref.unlockSoundName: "Blow",
            Pref.musicInClosedNotch: true,
            Pref.realtimeSpectrum: false,
            Pref.showMenuBarIcon: true,
            Pref.showWorkspaceNames: false,
            Pref.workspaceShortcuts: true,
            Pref.hapticOnOpen: true,
            Pref.matchResolution: true,
            Pref.hudEnabled: true,
            Pref.hudStyle: HUDStyle.classic.rawValue,
            Pref.hudLabels: true,
            Pref.volumeSound: VolumeSound.system.rawValue,
            Pref.hudVolume: true,
            Pref.hudBrightness: true,
            Pref.hudCapsLock: true,
            Pref.hudReplaceSystem: false,
            Pref.liveActivities: true,
            Pref.laBattery: true,
            Pref.laBluetooth: false,
            Pref.laDownloads: false,
            Pref.laTimer: true,
            Pref.laAgents: true,
            Pref.agents: true,
            Pref.messages: true,
            Pref.laMessages: true,
            Pref.messagesHideText: false,
            Pref.messageStyle: MessageStyle.card.rawValue,
            Pref.messageSeconds: 10,
            Pref.messageQuiet: true,
            Pref.agentClaude: true,
            Pref.agentCodex: true,
            Pref.agentApprovals: true,
            Pref.agentCursor: true,
            Pref.agentCopilot: true,
            Pref.agentAntigravity: true,
            Pref.agentGrok: true,
            Pref.agentCopilotApprovals: false,
            Pref.agentReplyWindow: 0,
            Pref.agentSound: false,
            Pref.agentPrivacy: false,
            Pref.agentShowSpeed: true,
            Pref.agentShowTokens: true,
            Pref.agentShowDuration: true,
            Pref.agentShowModel: true,
            Pref.agentPrimary: AgentKind.claude.rawValue,
            Pref.agentLimitRing: false,
            Pref.agentDoneSeconds: DoneCardTime.short.rawValue,
            Pref.agentThinkingIcon: ThinkingIcon.orbits.rawValue,
            Pref.agentTaskEffect: TaskEffect.dots.rawValue,
            Pref.agentChartParticles: false,
            Pref.secondBubble: true,
            Pref.downloadStyle: DownloadStyle.ring.rawValue,
            Pref.downloadCard: true,
            Pref.downloadReveal: true,
            Pref.batteryLow: 20,
            Pref.batteryLowWarn: true,
            Pref.batteryPlugged: true,
            Pref.batteryUnplugged: true,
            Pref.batteryFull: true,
            Pref.bluetoothCard: true,
            // Como no original: o HUD segue as telas do notch, com cores.
            Pref.hudAllScreens: false,
            Pref.hudColors: true,
            Pref.musicVisual: MusicVisual.bars.rawValue,
            Pref.visualColors: true,
            Pref.artworkRadius: 5.0,
            Pref.trayPocket: true,
            Pref.trayVideoDownload: true,
            Pref.videoQuality: VideoQuality.auto.rawValue,
            Pref.videoAutoTrim: false,
            Pref.trayOpenOnDrag: true,
            Pref.convertQuality: FileConverter.Quality.high.rawValue,
            Pref.trayMenuBadge: true,
            Pref.trayList: false,
            // Padrões do original.
            Pref.trayBeside: false,
            Pref.trayBesideStyle: TrayBesideStyle.count.rawValue,
            Pref.pocketInstant: false,
            Pref.pocketSensitivity: ShakeSensitivity.normal.rawValue,
            Pref.pocketAutoHide: false,
            Pref.pocketShortcut: true,
            Pref.pocketMultiple: false,
            Pref.pocketRestore: true,
            Pref.pocketSync: false,
            Pref.pocketList: false,
            Pref.widgetSelected: WidgetKind.calendar.rawValue,
            Pref.widgetsRevision: 0,
            Pref.clipboardHistory: true,
            Pref.clipboardCapture: true,
            Pref.clipboardShortcut: true,
            // Desligado de fábrica: o que se copia costuma ser sensível.
            Pref.clipboardPersist: false,
            Pref.clipboardLimit: 100,
            Pref.clipboardKeep: ClipRetention.forever.rawValue,
            Pref.clipboardClearOnQuit: false,
            Pref.clipboardHideAfterCopy: true,
            Pref.clipboardFocusSearch: false,
            Pref.clipboardCardSize: ClipCardSize.medium.rawValue,
            Pref.clipboardShowFilters: true,
            Pref.clipboardShowCategories: true,
            Pref.clipboardShowIcons: true,
            Pref.clipboardIgnored: defaultClipboardIgnored,
            Pref.clipboardSensitive: true,
            Pref.clipboardSensitiveAction: SensitiveAction.expire.rawValue,
            Pref.clipboardSensitiveSeconds: SensitiveAction.defaultSeconds,
            Pref.clipboardDetectPasswords: true,
            Pref.clipboardDetectTokens: true,
            Pref.clipboardDetectCards: true,
            Pref.clipboardDetectDocuments: true,
            Pref.clipboardCleanLinks: false,
            Pref.clipboardShowInSharing: false,
            Pref.clipboardPasteDirect: true,
            Pref.clipboardPlainText: false,
            Pref.clipboardOCR: true,
            Pref.clipboardLinkPreviews: false,
            Pref.clipboardImageQuality: ClipImageQuality.high.rawValue,
            Pref.clipboardKeepImages: ClipImageRetention.history.rawValue,
            Pref.clipboardSpaceMB: ClipSpace.defaultMB,
            Pref.clipboardStackShortcut: true,
            Pref.captureArea: true,
            // Desligada de fábrica: qualquer app ou página pode abrir um link.
            Pref.urlAPI: false,
            Pref.captureShortcuts: true,
            Pref.trayModule: true,
            Pref.captureModule: true,
            Pref.trayDoubleCopy: false,
            Pref.trayShortcutGestures: true,
            Pref.traySkipKey: DragSkipKey.function.rawValue,
            Pref.trayIgnoredApps: [String](),
            Pref.trayDragFormat: DragFormat.none.rawValue,
            Pref.clipboardSound: false,
            Pref.captureQuickAccess: true,
            Pref.captureSave: true,
            Pref.captureCopy: false,
            Pref.captureCopyFile: false,
            Pref.captureToTray: true,
            Pref.captureAnnotate: false,
            Pref.captureInverseArrow: false,
            Pref.captureObjectShadow: true,
            Pref.captureExpandCanvas: false,
            Pref.captureFormat: CaptureFormat.png.rawValue,
            Pref.captureFolder: "",
            Pref.captureNamePattern: CaptureOutput.defaultPattern(),
            Pref.captureAskName: false,
            Pref.captureRetinaSuffix: false,
            Pref.captureOneX: false,
            Pref.captureSRGB: true,
            Pref.captureBorder: false,
            Pref.captureFreeze: true,
            Pref.captureShowCursor: false,
            Pref.captureTimerSeconds: 5,
            Pref.captureWindowBackground: WindowBackground.transparent.rawValue,
            Pref.captureWindowPadding: 48.0,
            Pref.captureWindowShadow: true,
            Pref.captureHideIcons: false,
            Pref.captureTextLanguage: CaptureTextLanguage.auto.rawValue,
            Pref.captureTextLineBreaks: true,
            Pref.captureSound: true,
            Pref.captureShutter: CaptureShutter.system.rawValue,
            Pref.captureQASide: QuickAccessSide.left.rawValue,
            Pref.captureQASize: 1.0,
            Pref.captureQATimeout: QuickAccessTimeout.never.rawValue,
            Pref.captureQASeconds: 30.0,
            Pref.captureQACloseAfterDrag: true,
            Pref.recordPrepBar: true,
            Pref.recordCountdown: true,
            Pref.recordFPS: 30,
            Pref.recordResolution: RecordingResolution.original.rawValue,
            Pref.recordCursor: true,
            Pref.recordStudio: true,
            Pref.recordClicks: true,
            Pref.recordKeys: KeystrokeMode.off.rawValue,
            Pref.recordSystemAudio: false,
            // Microfone e câmera desligados de fábrica.
            Pref.recordMicrophone: false,
            Pref.recordMicrophoneID: "",
            Pref.recordCamera: false,
            Pref.recordCameraID: "",
            Pref.recordGIFFPS: 15,
            Pref.recordGIFWidth: 800,
            Pref.recordCopy: false,
            Pref.recordToTray: false,
            Pref.pomoFocus: 25,
            Pref.pomoShort: 5,
            Pref.pomoLong: 15,
            Pref.pomoAutoStart: false,
            // Som contínuo só quando você escolhe: ninguém espera o Mac começar a chover sozinho.
            Pref.pomoFocusSound: AmbientSound.off.rawValue,
            Pref.pomoBreakSound: AmbientSound.off.rawValue,
            Pref.ambientVolume: 0.5,
            Pref.timerSound: AlarmSound.bell.rawValue,
            Pref.terminalTheme: "dark",
            Pref.terminalFont: "",
            Pref.terminalFontSize: 11,
            Pref.prompterCountdown: true,
            Pref.prompterShowWords: false,
            Pref.terminalDirectory: "",
            Pref.terminalCursor: TerminalCursor.block.rawValue,
            Pref.terminalBlink: true,
            Pref.terminalOptionMeta: true,
            Pref.terminalKeepOpen: true,
            Pref.terminalInMenu: false,
            Pref.mirrorCamera: "",
            Pref.mirrorShape: MirrorShape.wide.rawValue,
            // Desligado de fábrica: ninguém espera a câmera acender só por abrir o notch.
            Pref.mirrorAutoStart: false,
            Pref.pulseStyle: PulseStyle.cards.rawValue,
            Pref.pulseInterval: 1,
            Pref.pulseMetrics: PulseMetric.defaults.map(\.rawValue),
            Pref.actionColumns: 0,
            Pref.weatherSource: WeatherSource.none.rawValue,
            Pref.weatherUnit: TemperatureUnit.celsius.rawValue,
            Pref.updateCheck: true,
            Pref.openWorkspace: Workspace.nook.rawValue,
            Pref.gesturesVertical: true,
            Pref.gesturesHorizontal: true,
            Pref.gesturesInvert: false,
            Pref.lockWhileTyping: false,
            Pref.hoverPeek: true,
            Pref.songPeek: true,
            Pref.autoUnhide: true,
            Pref.hideMusicWhenFront: false,
            Pref.inactivityTimeout: 10,
            Pref.mediaSource: MediaSource.system.rawValue,
            Pref.playerAction: PlayerAction.shuffle.rawValue,
            Pref.playerLayout: PlayerLayout.expanded.rawValue,
            Pref.musicArea: true,
            Pref.calendarArea: true,
            // Desligado de fábrica: manda título e artista para um serviço de fora.
            Pref.lyrics: false,
            // Como no original: a contagem começa desligada.
            Pref.calendarCountdown: false,
            Pref.calendarLead: 15,
            Pref.calendarOnlyMeetings: false,
            Pref.calendarElapsed: false,
            Pref.calendarDaysBack: 0,
            Pref.calendarDaysAhead: 0,
            Pref.calendarAllDay: true,
            Pref.calendarPast: true,
            Pref.calendarMultiDay: true,
        ]
        for i in FullscreenItem.allCases { all[i.prefKey] = i.defaultValue }
        // O Clima nasce desligado: ele usa a internet e, se você quiser, a localização.
        for k in WidgetKind.allCases { all[k.prefKey] = k != .weather }
        for t in Tunable.all { all[t.key] = t.standard }
        for a in ShortcutAction.allCases { all[a.prefKey] = a.standard.stored }
        for status in LockStatus.allCases { all[status.key] = status.onByDefault }
        return all
    }

    /// O que "Redefinir todos os ajustes" não toca: desfazer estas escolhas apagaria histórico ou voltaria a
    /// ler o que você mandou o app não ler.
    static let keptOnReset: Set<String> = [
        Pref.clipboardHistory, Pref.clipboardCapture, Pref.clipboardPersist, Pref.clipboardLimit, Pref.clipboardKeep,
        Pref.clipboardClearOnQuit, Pref.clipboardIgnored, Pref.clipboardSensitive, Pref.clipboardSensitiveAction,
        Pref.clipboardSensitiveSeconds, Pref.clipboardDetectPasswords, Pref.clipboardDetectTokens,
        Pref.clipboardDetectCards, Pref.clipboardDetectDocuments, Pref.messages, Pref.messagesHideText, Pref.agents,
        Pref.agentClaude, Pref.agentCodex, Pref.agentCursor, Pref.agentCopilot, Pref.agentAntigravity, Pref.agentGrok,
        Pref.agentPrivacy, Pref.agentApprovals, Pref.agentCopilotApprovals, Pref.laMessages, Pref.trayVideoDownload,
        Pref.updateCheck, Pref.clipboardPausedUntil, Pref.trayModule, Pref.captureModule,
        // Voltar ao padrão apagaria imagens acima de 1 GB e religaria a leitura do texto delas.
        Pref.clipboardSpaceMB, Pref.clipboardKeepImages, Pref.clipboardImageQuality, Pref.clipboardOCR,
    ]

    /// Ajustes sem valor de fábrica registrado: o padrão é não haver nada gravado.
    private static let unregistered = [
        Pref.nookItems, Pref.nookDividers, Pref.nookWidth, Pref.chosenDisplays, Pref.calendarHidden, Pref.appVolumes, Pref.hideInFullscreen,
        Pref.weatherCity, Pref.videoFolder,
        // Without a choice it follows the interface language (PrompterLanguages.chosen).
        Pref.prompterLanguage,
    ]

    /// Só preferências: notas, tarefas, roteiros, atalhos escolhidos e arquivos não passam por aqui.
    static func resetAll(_ d: UserDefaults = .standard) {
        for key in Set(factory.keys).union(unregistered).subtracting(keptOnReset) { d.removeObject(forKey: key) }
    }
    private static var d: UserDefaults { .standard }
    static var style: NotchStyle { NotchStyle(rawValue: d.string(forKey: Pref.style) ?? "") ?? .classic }
    static var trayBesideStyle: TrayBesideStyle { TrayBesideStyle(rawValue: d.string(forKey: Pref.trayBesideStyle) ?? "") ?? .count }
    static var closedStyle: ClosedStyle { ClosedStyle(rawValue: d.string(forKey: Pref.closedStyle) ?? "") ?? .compact }
    static var keepOpenTyping: Bool { d.bool(forKey: Pref.keepOpenTyping) }
    static var hudLabels: Bool { d.bool(forKey: Pref.hudLabels) }
    static var volumeSound: VolumeSound { VolumeSound(rawValue: d.string(forKey: Pref.volumeSound) ?? "") ?? .system }
    static var openOnHover: Bool { d.bool(forKey: Pref.openOnHover) }
    static var openDelay: TimeInterval { d.double(forKey: Pref.openDelay) }
    static var closeDelay: TimeInterval { d.double(forKey: Pref.closeDelay) }
    static var displays: DisplayChoice { DisplayChoice(rawValue: d.string(forKey: Pref.displays) ?? "") ?? .allScreens }
    static var chosenDisplays: Set<String> { Set(d.stringArray(forKey: Pref.chosenDisplays) ?? []) }
    static var fullscreenMode: FullscreenMode { FullscreenMode(rawValue: d.string(forKey: Pref.fullscreenMode) ?? "") ?? .notch }
    static var menuStyle: MenuStyle { MenuStyle(rawValue: d.string(forKey: Pref.menuStyle) ?? "") ?? .notch }
    static var showWorkspaceMenu: Bool { d.object(forKey: Pref.showWorkspaceMenu) as? Bool ?? true }
    static var animationSpeed: AnimationSpeed { AnimationSpeed(rawValue: d.string(forKey: Pref.animationSpeed) ?? "") ?? .normal }
    static var emptyNotch: EmptyNotch { EmptyNotch(rawValue: d.string(forKey: Pref.emptyNotch) ?? "") ?? .full }
    static var islandMode: IslandMode { IslandMode(rawValue: d.string(forKey: Pref.islandMode) ?? "") ?? .auto }
    static var unlockSound: Bool { d.bool(forKey: Pref.unlockSound) }
    static var unlockAnimation: Bool { d.bool(forKey: Pref.unlockAnimation) }
    static var lockWidgets: Bool { d.bool(forKey: Pref.lockWidgets) }
    static var lockLayout: LockLayout { LockLayout(rawValue: d.string(forKey: Pref.lockLayout) ?? "") ?? .centered }
    static var lockAwake: LockAwakeMode { LockAwakeMode(rawValue: d.string(forKey: Pref.lockAwake) ?? "") ?? .never }
    static var lockSoundName: String { d.string(forKey: Pref.lockSoundName) ?? "" }
    static var unlockSoundName: String { d.string(forKey: Pref.unlockSoundName) ?? "" }
    static var showMenuBarIcon: Bool { d.bool(forKey: Pref.showMenuBarIcon) }
    static var hapticOnOpen: Bool { d.bool(forKey: Pref.hapticOnOpen) }
    static var matchResolution: Bool { d.bool(forKey: Pref.matchResolution) }
    static var hudEnabled: Bool { d.bool(forKey: Pref.hudEnabled) }
    static var hudStyle: HUDStyle { HUDStyle(rawValue: d.string(forKey: Pref.hudStyle) ?? "") ?? .classic }
    static var hudVolume: Bool { d.bool(forKey: Pref.hudVolume) }
    static var hudBrightness: Bool { d.bool(forKey: Pref.hudBrightness) }
    static var hudCapsLock: Bool { d.bool(forKey: Pref.hudCapsLock) }
    static var hudReplaceSystem: Bool { d.bool(forKey: Pref.hudReplaceSystem) }
    static var liveActivitiesEnabled: Bool { d.bool(forKey: Pref.liveActivities) }
    static var messagesEnabled: Bool { d.bool(forKey: Pref.messages) }
    static var messageStyle: MessageStyle { MessageStyle(rawValue: d.string(forKey: Pref.messageStyle) ?? "") ?? .card }
    static var agentsEnabled: Bool { d.bool(forKey: Pref.agents) }
    static var agentApprovals: Bool { d.bool(forKey: Pref.agentApprovals) }
    static var agentSound: Bool { d.bool(forKey: Pref.agentSound) }
    static var agentPrivacy: Bool { d.bool(forKey: Pref.agentPrivacy) }
    static func agentKey(_ k: AgentKind) -> String {
        switch k {
        case .claude: Pref.agentClaude
        case .codex: Pref.agentCodex
        case .cursor: Pref.agentCursor
        case .copilot: Pref.agentCopilot
        case .antigravity: Pref.agentAntigravity
        case .grok: Pref.agentGrok
        }
    }
    static func agentEnabled(_ k: AgentKind) -> Bool { d.bool(forKey: agentKey(k)) }
    static var agentCopilotApprovals: Bool { d.bool(forKey: Pref.agentCopilotApprovals) }
    static var agentReplyWindow: Int { d.integer(forKey: Pref.agentReplyWindow) }
    /// `nil`: abre na última área usada.
    static var openWorkspace: Workspace? { Workspace(rawValue: d.string(forKey: Pref.openWorkspace) ?? "") }

    /// "Abrir o notch em Área de transferência": o histórico é um widget, então a área é a que o mostra.
    /// Deixa o widget escolhido na área Widgets; `nil` quando a opção não vale.
    static func clipboardStart(_ d: UserDefaults = .standard, inRow: Bool) -> Workspace? {
        guard d.string(forKey: Pref.openWorkspace) == Pref.openClipboard,
              d.bool(forKey: Pref.clipboardHistory) else { return nil }
        if inRow { return .nook }
        guard d.bool(forKey: WidgetKind.clipboard.prefKey) else { return nil }
        d.set(WidgetKind.clipboard.rawValue, forKey: Pref.widgetSelected)
        return .widgets
    }
    static var batteryLow: Int { d.integer(forKey: Pref.batteryLow) }
    static var hudAllScreens: Bool { d.bool(forKey: Pref.hudAllScreens) }
    static var secondBubble: Bool { d.bool(forKey: Pref.secondBubble) }
    static var gesturesVertical: Bool { d.bool(forKey: Pref.gesturesVertical) }
    static var gesturesHorizontal: Bool { d.bool(forKey: Pref.gesturesHorizontal) }
    static var gesturesInvert: Bool { d.bool(forKey: Pref.gesturesInvert) }
    static var lockWhileTyping: Bool { d.bool(forKey: Pref.lockWhileTyping) }
    static var hoverPeek: Bool { d.bool(forKey: Pref.hoverPeek) }
    static var songPeek: Bool { d.bool(forKey: Pref.songPeek) }
    static var autoUnhide: Bool { d.bool(forKey: Pref.autoUnhide) }
    static var hideMusicWhenFront: Bool { d.bool(forKey: Pref.hideMusicWhenFront) }
    static var mediaSource: MediaSource { MediaSource(rawValue: d.string(forKey: Pref.mediaSource) ?? "") ?? .system }
    static var playerAction: PlayerAction { PlayerAction(rawValue: d.string(forKey: Pref.playerAction) ?? "") ?? .shuffle }
    static var lyrics: Bool { d.bool(forKey: Pref.lyrics) }
    static var inactivityTimeout: TimeInterval { d.double(forKey: Pref.inactivityTimeout) }
}
