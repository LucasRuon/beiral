import AppKit

/// The macOS volume change "pop". When keys are intercepted, the system does not play its own.
@MainActor
enum VolumeFeedback {
    /// The macOS sound, read from its original location; nothing is bundled with the app.
    private static let sound: NSSound? = {
        let path = "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff"
        return NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Pop")
    }()

    /// System Settings > Sound > "Play feedback when volume is changed".
    static var systemFeedback: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return (CFPreferencesCopyAppValue("com.apple.sound.beep.feedback" as CFString, kCFPreferencesAnyApplication) as? NSNumber)?.boolValue ?? false
    }

    static func play(shift: Bool) {
        guard Preferences.volumeSound.plays(systemFeedback: systemFeedback, shift: shift) else { return }
        sound?.stop()
        sound?.play()
    }
}
