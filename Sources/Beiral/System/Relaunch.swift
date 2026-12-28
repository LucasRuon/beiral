import AppKit

/// Quits and opens the app again, as one instance.
@MainActor
enum Relaunch {
    /// What "Relaunch Now" does, in order: unsaved edits are asked about, the recording in progress is saved,
    /// edits made in the meantime are asked about (before the watcher: it would reopen the app at a later quit), a watcher is left to reopen the app and the app quits. A recording that produced no file keeps the app open:
    /// its notice would close with the app.
    static func now(confirm: @MainActor () -> Bool = { @MainActor in AppDelegate.confirmDiscardingEdits() },
                    saveRecording: @MainActor () async -> Bool = { @MainActor in
                        await RecordingController.shared.finishBeforeQuit()
                    },
                    reopen: @MainActor () throws -> Void = { @MainActor in try reopenAfterExit() },
                    failed: @MainActor (Error) -> Void = { @MainActor in NSAlert(error: $0).runModal() },
                    quit: @MainActor () -> Void = { @MainActor in NSApp.terminate(nil) }) async {
        guard confirm() else { return }
        guard await saveRecording() else { return AppDelegate.keepEdits() }
        guard confirm() else { return }
        reopenAndQuit(reopen: reopen, failed: failed, quit: quit)
    }

    /// Without the watcher the app stays open and says why, and the next quit asks about unsaved edits again.
    static func reopenAndQuit(reopen: @MainActor () throws -> Void = { @MainActor in try reopenAfterExit() },
                              failed: @MainActor (Error) -> Void = { @MainActor in NSAlert(error: $0).runModal() },
                              quit: @MainActor () -> Void = { @MainActor in NSApp.terminate(nil) }) {
        do { try reopen() } catch {
            AppDelegate.keepEdits()
            return failed(error)
        }
        quit()
    }

    /// The watcher waits for this process to leave, so there is never a second instance.
    private static func reopenAfterExit() throws {
        let watcher = Process()
        watcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        watcher.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                             "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try watcher.run()
    }
}
