import AppKit

/// Quits and opens the app again, as one instance.
@MainActor
enum Relaunch {
    /// What "Relaunch Now" does, in order: unsaved edits are asked about, the recording in progress is saved,
    /// a watcher is left to reopen the app and the app quits.
    static func now(confirm: @MainActor () -> Bool = { @MainActor in AppDelegate.confirmDiscardingEdits() },
                    saveRecording: @MainActor () async -> Void = { @MainActor in
                        await RecordingController.shared.finishBeforeQuit()
                    },
                    reopen: @MainActor () -> Void = { @MainActor in reopenAfterExit() },
                    quit: @MainActor () -> Void = { @MainActor in NSApp.terminate(nil) }) async {
        guard confirm() else { return }
        await saveRecording()
        reopen()
        quit()
    }

    /// The watcher waits for this process to leave, so there is never a second instance.
    static func reopenAfterExit() {
        let watcher = Process()
        watcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        watcher.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                             "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try? watcher.run()
    }
}
