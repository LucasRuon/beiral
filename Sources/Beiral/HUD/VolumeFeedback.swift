import AppKit

/// O "pop" do macOS ao mudar o volume. Com as teclas interceptadas o sistema não toca o dele.
@MainActor
enum VolumeFeedback {
    /// Som do próprio macOS, lido de onde ele fica; nada vai embutido no app.
    private static let sound: NSSound? = {
        let path = "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff"
        return NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Pop")
    }()

    /// Ajustes do Sistema > Som > "Reproduzir som quando o volume é alterado".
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
