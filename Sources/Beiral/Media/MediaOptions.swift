import Foundation

/// Source of "Now Playing".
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
    /// The app the idle player offers to open.
    var inviteApp: NowPlayingService.Source { self == .spotify ? .spotify : .music }
    /// YouTube in the browser only appears in the player when the source is System.
    var invitesYouTube: Bool { self == .system }
    /// Apps queried via Apple Events. In System mode, these are used only if the MediaRemote bridge fails.
    var candidates: [NowPlayingService.Source] {
        switch self {
        case .system: [.spotify, .music]
        case .spotify: [.spotify]
        case .music: [.music]
        }
    }
}

/// How much the player shows: "Standard" shows only music and controls; "Expanded" also adds the playing app and
/// track progress.
enum PlayerLayout: String, CaseIterable, Identifiable {
    case expanded, standard
    var id: String { rawValue }
    var title: String { self == .standard ? String(localized: "Standard (music and controls)") : String(localized: "Expanded (app and progress)") }
}

/// Extra button state. `unknown`: Automation has not been requested yet; clicking requests it.
enum PlayerActionState: String, Equatable {
    case off, on, one, unknown

    /// AppleScript return values: "true"/"false" (Spotify, shuffle, like) or "off"/"one"/"all" (repeat).
    init?(script: String) {
        switch script {
        case "true", "all": self = .on
        case "false", "off": self = .off
        case "one": self = .one
        default: return nil
        }
    }
}

/// Extra player button. Only shown where the player's AppleScript dictionary supports it.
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

    /// Spotify does not allow liking via AppleScript; other players report none of the three.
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
        // Music has three modes: off → all → one track → off.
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
