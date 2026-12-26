import Foundation

/// Busca nos Ajustes: o que cada página tem, com as palavras que a pessoa procuraria.
enum SettingsIndex {
    struct Match: Identifiable, Equatable {
        let page: SettingsPage
        /// Opções da página que batem com a busca (vazio: só o título da página bateu).
        let hits: [String]
        var id: SettingsPage { page }
    }

    /// The options of a page in the interface language, or in `table` (tests read the Portuguese one).
    static func entries(_ page: SettingsPage, table: [String: String]? = nil) -> [String] {
        resources(page).map { table?[$0.key] ?? String(localized: $0) }
    }

    /// Literal resources, so that every entry is a translation key and the type checker stays fast.
    private static func resources(_ page: SettingsPage) -> [LocalizedStringResource] {
        switch page {
        case .general: [LocalizedStringResource("settings.search.login", defaultValue: "Launch at Login"), "Language", "Show icon in the menu bar", "Reset All Settings", "Quit Beiral"]
        case .modules: ["Modules: turn on and off", "Shelf", "Clipboard", "Capture and recording", "Messages", "AI Agents", "Prancheta, Printou, Ledge and Entalhe"]
        case .appearance: ["Open notch style: Classic and Glass", "Glass level", "Closed notch style: Compact and Inline",
                           "Animation speed", "Areas menu", "Names in the menu", "Home width", "Open notch width and height",
                           "Closed notch size: sides, middle and height", "Fit to screen resolution", "Round buttons", "Content margin", "Restore defaults"]
        case .behavior: ["Open on hover", "Delay before opening", "Stays open after leaving", "Haptic feedback",
                         "Two-finger gestures", "Area on open", "Summary when hovering the sides",
                         "Don’t close while I’m typing", "Lock the notch while I’m typing"]
        case .shortcuts: ["URL API (beiral://)", "macOS ⇧⌘3, ⇧⌘4 and ⇧⌘5", "Keyboard shortcuts", "Area shortcuts", "Clipboard shortcut", "Basket shortcut", "Capture shortcuts"]
        case .displays: ["Displays with a notch", "All displays", "Full screen", "Camera island", "Handle on displays without a notch", "External monitor"]
        case .music: ["Music area in the menu", "Open the notch on Music", "Music on the closed notch", "Media source: Spotify and Apple Music", "Shuffle, repeat and like", "Player layout", "Synced lyrics",
                      "Visualizer: bars, waves, circle, GIF", "Artwork corners", "Real-time audio spectrum"]
        case .hud: ["Volume, brightness and Caps Lock", "Replace the macOS HUD", "Sound when changing the volume", "Colors in the volume bar"]
        case .activities: ["Live Activities", "Second bubble", "Low battery and charger", "Headphones and Bluetooth AirPods", "Downloads", "Timers and stopwatch"]
        case .lock: ["Music and widgets on the lock screen", "Full-screen artwork and animated background", "Synced lyrics on the lock screen",
                     "Card position", "Status line: weather, battery, AI usage", "Agents on the lock screen",
                     "Volume and brightness controls on the edges", "Keep the screen awake", "Glass cards and dark backgrounds",
                     "Lock and unlock sounds", "Padlock in the notch"]
        case .tray: ["Shelf", "Shelf width", "List or grid", "Files next to the notch", "Convert files: quality", "Basket: shake to open",
                     "Shake sensitivity", "Keyboard in the Shelf", "⌘C twice", "Double-tap the shortcut", "Apps ignored while dragging", "Key to not open", "PNG or JPEG when dragging", "Share", "Import from iPhone", "Print PDF menu", "Open With", "Several Baskets", "Download video from copied link", "Video quality", "Videos folder", "Trim video", "Video history"]
        case .capture: ["Capture area in the menu", "Screen capture", "Screenshot", "Quick access thumbnail", "Captures folder", "Format: PNG, JPEG, HEIC", "File name", "Shutter sound", "Window background and shadow", "Timer", "Freeze the screen", "Pin image on screen", "Capture history"]
        case .clipboard: ["Clipboard history", "Sound when copying", "Clipboard panel or notch", "Paste directly into the app", "Paste without formatting", "Stack", "Open the notch on the clipboard", "Save the history", "Encrypted history", "Sensitive data: passwords, keys, cards, CPF", "Clean tracking links", "Screen sharing", "Ignored apps", "Card size"]
        case .calendar: ["Calendar area in the menu", "Open the notch on Calendar", "Countdown to the next event", "Meetings only", "Calendars to show", "All-day events"]
        case .widgets: ["Home Row", "Widgets On", "Pomodoro: focus and breaks", "Rain and end sounds", "Terminal: theme and font",
                       "Terminal: start folder, cursor, Option as Meta, keep open, menu", "Prompter: scripts, language, countdown, shortcuts",
                       "Mirror: camera, format, turn on when opened", "Pulse: GPU, battery, rings, list, interval", "Shortcuts and scripts: columns, edit, reorder",
                       "Weather: location or city, unit, air quality"]
        case .messages: ["iMessage", "Card or compact", "Hide the text in the notice", "Full Disk Access", "Contacts"]
        case .agents: ["Claude Code, Codex, Cursor, Copilot, Antigravity, Grok", "Hooks", "Approve requests in the notch", "Claude Limits",
                       "Privacy mode", "Sound when an agent needs you", "Remaining-limit ring on the closed notch",
                       "What the session shows: speed, tokens, duration, model", "Main agent: agent order",
                       "Completion card: 3, 6 or 10 s", "Thinking icon", "Task effect", "Particles in the chart"]
        case .permissions: ["macOS permissions", "Accessibility", "Camera", "Screen recording", "Welcome tour"]
        case .about: ["Version", "What’s New", "License", "Website", "Source Code on GitHub", "Updates", "Privacy"]
        }
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
    }

    /// Todas as palavras da busca precisam aparecer na mesma opção (ou no título da página).
    static func search(_ query: String, table: [String: String]? = nil) -> [Match] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return SettingsPage.allCases.map { Match(page: $0, hits: []) } }
        func has(_ text: String) -> Bool {
            let t = fold(text)
            return words.allSatisfy(t.contains)
        }
        return SettingsPage.allCases.compactMap { page in
            let hits = entries(page, table: table).filter(has)
            return hits.isEmpty && !has(table?[page.title] ?? page.title) ? nil : Match(page: page, hits: hits)
        }
    }
}
