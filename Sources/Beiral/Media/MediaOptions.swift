import Foundation

/// De onde vem o "Tocando agora".
enum MediaSource: String, CaseIterable, Identifiable {
    case system, spotify, music
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: String(localized: "System (any player)")
        case .spotify: String(localized: "Spotify")
        case .music: String(localized: "Apple Music")
        }
    }
    /// O app que o player parado oferece abrir.
    var inviteApp: NowPlayingService.Source { self == .spotify ? .spotify : .music }
    /// O YouTube no navegador só aparece no player quando a fonte é o sistema.
    var invitesYouTube: Bool { self == .system }
    /// Os apps consultados por Apple Events. No modo Sistema só valem quando a ponte do MediaRemote falha.
    var candidates: [NowPlayingService.Source] {
        switch self {
        case .system: [.spotify, .music]
        case .spotify: [.spotify]
        case .music: [.music]
        }
    }
}

/// Quanto o player mostra: o "Padrão" do original é só música e controles; o "Expandido" (o de sempre aqui)
/// acrescenta o app que toca e o andamento da faixa.
enum PlayerLayout: String, CaseIterable, Identifiable {
    case expanded, standard
    var id: String { rawValue }
    var title: String { self == .standard ? String(localized: "Standard (music and controls)") : String(localized: "Expanded (app and progress)") }
}

/// Estado do botão extra. `unknown`: a Automação ainda não foi pedida; o clique pede.
enum PlayerActionState: String, Equatable {
    case off, on, one, unknown

    /// O que o AppleScript devolve: "true"/"false" (Spotify, aleatório, curtida) ou "off"/"one"/"all" (repetição).
    init?(script: String) {
        switch script {
        case "true", "all": self = .on
        case "false", "off": self = .off
        case "one": self = .one
        default: return nil
        }
    }
}

/// Botão extra do player. Só aparece onde o dicionário de AppleScript do player permite.
enum PlayerAction: String, CaseIterable, Identifiable {
    case none, shuffle, repeatMode, favorite
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: String(localized: "None")
        case .shuffle: String(localized: "Shuffle")
        case .repeatMode: String(localized: "Repeat")
        case .favorite: String(localized: "Like")
        }
    }

    func symbol(for state: PlayerActionState) -> String {
        switch self {
        case .none: "circle"
        case .shuffle: "shuffle"
        case .repeatMode: state == .one ? "repeat.1" : "repeat"
        case .favorite: state == .on ? "heart.fill" : "heart"
        }
    }

    /// O Spotify não deixa curtir por AppleScript; outros players não informam nenhum dos três.
    func supports(_ s: NowPlayingService.Source) -> Bool { stateScript(for: s) != nil }

    func stateScript(for s: NowPlayingService.Source) -> String? {
        let body: String? = switch (self, s) {
        case (.shuffle, .music): "shuffle enabled"
        case (.shuffle, .spotify): "shuffling"
        case (.repeatMode, .music): "song repeat"
        case (.repeatMode, .spotify): "repeating"
        case (.favorite, .music): "favorited of current track"
        default: nil
        }
        return body.map { "tell application \"\(s.appName)\" to return (\($0)) as text" }
    }

    func toggleScript(for s: NowPlayingService.Source) -> String? {
        let body: String? = switch (self, s) {
        case (.shuffle, .music): "set shuffle enabled to not shuffle enabled"
        case (.shuffle, .spotify): "set shuffling to not shuffling"
        // O Music tem três modos: desligado → tudo → uma faixa → desligado.
        case (.repeatMode, .music): """
            if song repeat is off then
                set song repeat to all
            else if song repeat is all then
                set song repeat to one
            else
                set song repeat to off
            end if
            """
        case (.repeatMode, .spotify): "set repeating to not repeating"
        case (.favorite, .music): "set favorited of current track to not (favorited of current track)"
        default: nil
        }
        return body.map { "tell application \"\(s.appName)\"\n\($0)\nend tell" }
    }
}
