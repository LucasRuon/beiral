import AppKit

/// Quits and opens the app again, as one instance.
@MainActor
enum Relaunch {
    /// What "Relaunch Now" does, in order: unsaved edits are asked about, the recording in progress is saved,
    /// a watcher is left to reopen the app and the app quits. Without the watcher the app stays open and says why.
    static func now(confirm: @MainActor () -> Bool = { @MainActor in AppDelegate.confirmDiscardingEdits() },
                    saveRecording: @MainActor () async -> Void = { @MainActor in
                        await RecordingController.shared.finishBeforeQuit()
                    },
                    reopen: @MainActor () throws -> Void = { @MainActor in try reopenAfterExit() },
                    failed: @MainActor (Error) -> Void = { @MainActor in NSAlert(error: $0).runModal() },
                    quit: @MainActor () -> Void = { @MainActor in NSApp.terminate(nil) }) async {
        guard confirm() else { return }
        await saveRecording()
        do { try reopen() } catch { return failed(error) }
        quit()
    }

    /// The watcher waits for this process to leave, so there is never a second instance.
    static func reopenAfterExit() throws {
        let watcher = Process()
        watcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        watcher.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                             "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try watcher.run()
    }
}
