import AppKit
import ScriptingBridge

/// Where a session runs, as reported by the hook script.
struct TerminalRef: Equatable, Sendable {
    /// "ttys013".
    let tty: String
    /// The agent process in that terminal.
    let pid: Int32
    var program = ""
    var bundleID = ""
    /// Socket path and pane when the session runs inside tmux.
    var tmuxSocket = ""
    var pane = ""

    enum Host: Equatable { case tmux, terminal, iterm, ghostty, other }

    var host: Host {
        if !tmuxSocket.isEmpty, !pane.isEmpty { return .tmux }
        switch program {
        case "Apple_Terminal": return .terminal
        case "iTerm.app": return .iterm
        // A session opened without the terminal environment (`env -i`) has no name: Ghostty finds it by `tty`.
        case "ghostty", "": return .ghostty
        default: return .other
        }
    }

    /// Nil if the terminal or process is missing, or the format is invalid (this is passed to a script).
    init?(headers: [String: String]) {
        let tty = headers["x-meunotch-tty"] ?? ""
        guard tty.range(of: #"^ttys[0-9]{1,4}$"#, options: .regularExpression) != nil,
              let pid = headers["x-meunotch-pid"].flatMap({ Int32($0) }), pid > 1 else { return nil }
        self.tty = tty
        self.pid = pid
        program = headers["x-meunotch-term"] ?? ""
        bundleID = headers["x-meunotch-app"] ?? ""
        let socket = (headers["x-meunotch-tmux"] ?? "").split(separator: ",").first.map(String.init) ?? ""
        let pane = headers["x-meunotch-pane"] ?? ""
        if socket.hasPrefix("/"), pane.range(of: #"^%[0-9]+$"#, options: .regularExpression) != nil {
            tmuxSocket = socket
            self.pane = pane
        }
    }
}

/// Types the reply in the session's own tab. Only where the tab can be identified without guessing: a tmux pane, or
/// a Terminal, iTerm, or Ghostty tab identified by `tty`.
enum TerminalSender {
    enum Outcome: Equatable {
        case typed
        /// The tab was not found, the agent is no longer in the foreground, or the app is not recognized.
        case unavailable
        /// Automation permission to control the terminal app is missing.
        case denied
    }

    /// Serialize sends and "Open Session" off the main thread: simultaneous operations would interleave.
    static let queue = DispatchQueue(label: "Beiral.terminal", qos: .userInitiated)

    /// tmux treats an argument ending in ";" as the end of a command, even with `-l --`.
    static func tmuxLiteral(_ line: String) -> String {
        line.hasSuffix(";") ? line.dropLast() + "\\;" : line
    }

    /// Text on one line, without controls: a newline would send it halfway through; ESC would be a command.
    static func clean(_ text: String) -> String {
        let flat = text.components(separatedBy: .newlines).joined(separator: " ")
        let scalars = flat.unicodeScalars.map { u -> Unicode.Scalar in
            switch u.value {
            case 0x00...0x1F, 0x7F...0x9F: " "
            default: u
            }
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
    }

    /// The agent must still be the foreground process in that terminal. Otherwise, after it exits, the text would reach
    /// the shell and execute.
    static func isForeground(_ ref: TerminalRef, psOutput: String? = nil) -> Bool {
        let out = psOutput ?? run("/bin/ps", ["-o", "stat=,tty=,comm=", "-p", String(ref.pid)]).output
        let parts = out.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 3, parts[0].contains("+"), parts[1] == ref.tty else { return false }
        let name = (parts[2].trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent
        return !["sh", "bash", "zsh", "fish", "dash", "-sh", "-bash", "-zsh", "-fish", "login"].contains(name)
    }

    static func send(_ text: String, to ref: TerminalRef) -> Outcome {
        let line = clean(text)
        guard !line.isEmpty, isForeground(ref) else { return .unavailable }
        switch ref.host {
        case .tmux: return sendTmux(line, ref)
        case .terminal, .iterm:
            guard isRunning(ref.host) else { return .unavailable }
            return apple(script(ref, typing: line))
        case .ghostty: return sendGhostty(line, ref)
        case .other: return .unavailable
        }
    }

    /// Brings the session tab to the front; if it cannot be found, brings up the app (or editor in the project folder).
    /// AppleScript may wait for the macOS Automation prompt: none of this runs on the main thread.
    static func reveal(_ ref: TerminalRef, cwd: String) {
        queue.async {
            switch ref.host {
            case .terminal, .iterm:
                if isRunning(ref.host), apple(script(ref, typing: nil)) == .typed { return }
            case .tmux:
                if let tmux = tmuxPath {
                    _ = run(tmux, ["-S", ref.tmuxSocket, "select-window", "-t", ref.pane])
                    _ = run(tmux, ["-S", ref.tmuxSocket, "select-pane", "-t", ref.pane])
                }
            case .ghostty:
                if let app = focusGhostty(tty: ref.tty) {
                    DispatchQueue.main.async {
                        // With Beiral active (after clicking the notch), macOS only allows another app to take focus if Beiral yields it.
                        if NSApp.isActive { NSApp.yieldActivation(to: app) }
                        if !app.activate(from: .current, options: [.activateAllWindows]) { app.activate(options: [.activateAllWindows]) }
                    }
                    return
                }
            case .other: break
            }
            DispatchQueue.main.async { open(ref, cwd: cwd) }
        }
    }

    private static func open(_ ref: TerminalRef, cwd: String) {
        let ws = NSWorkspace.shared
        guard !ref.bundleID.isEmpty, let app = ws.urlForApplication(withBundleIdentifier: ref.bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        // An editor opens in the project window; a terminal only comes to the front (opening the folder would create a
        // window).
        if isEditor(ref.bundleID), !cwd.isEmpty {
            ws.open([URL(fileURLWithPath: cwd)], withApplicationAt: app, configuration: config)
        } else {
            ws.openApplication(at: app, configuration: config)
        }
    }

    static func isEditor(_ bundleID: String) -> Bool {
        ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
         "com.exafunction.windsurf", "com.google.antigravity"].contains(bundleID)
    }

    // MARK: tmux

    private static var tmuxPath: String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func sendTmux(_ line: String, _ ref: TerminalRef) -> Outcome {
        guard let tmux = tmuxPath else { return .unavailable }
        let base = ["-S", ref.tmuxSocket]
        // The pane still belongs to that terminal and is not in copy mode (where keys are commands).
        let info = run(tmux, base + ["display-message", "-p", "-t", ref.pane, "#{pane_tty} #{pane_in_mode}"])
        guard info.status == 0, info.output.trimmingCharacters(in: .whitespacesAndNewlines) == "/dev/\(ref.tty) 0" else { return .unavailable }
        guard run(tmux, base + ["send-keys", "-t", ref.pane, "-l", "--", tmuxLiteral(line)]).status == 0 else { return .unavailable }
        // Send Enter separately: alongside the text, the agent interface treats it as part of the paste.
        Thread.sleep(forTimeInterval: 0.3)
        return run(tmux, base + ["send-keys", "-t", ref.pane, "Enter"]).status == 0 ? .typed : .unavailable
    }

    // MARK: Ghostty

    private struct GhosttyTerminal {
        let app: NSRunningApplication
        let scripting: SBApplication
        let terminal: SBObject
    }

    /// The terminal for that `tty`. Identify it by process, not name: multiple Ghostty instances can run (`open -na`),
    /// and AppleScript would see only one. `denied` if Automation permission is missing.
    private static func ghosttyTerminal(tty: String) -> (found: GhosttyTerminal?, denied: Bool) {
        var denied = false
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.mitchellh.ghostty") {
            guard let scripting = SBApplication(processIdentifier: app.processIdentifier) else { continue }
            scripting.timeout = 600   // 10 s, in sixtieths of a second
            // Ghostty without scripting has no `terminals`; requesting the key would throw an exception and terminate the app.
            guard scripting.responds(to: NSSelectorFromString("terminals")) else { continue }
            guard let terminals = scripting.value(forKey: "terminals") as? SBElementArray,
                  // Without `tty` on terminals, requesting their list would throw an exception and terminate the app.
                  (terminals.firstObject as? NSObject)?.responds(to: NSSelectorFromString("tty")) == true,
                  let i = terminals.array(byApplying: NSSelectorFromString("tty"))
                    .firstIndex(where: { $0 as? String == "/dev/" + tty }),
                  let terminal = terminals.object(at: i) as? SBObject else {
                if (scripting.lastError() as NSError?)?.code == -1743 { denied = true }
                continue
            }
            return (GhosttyTerminal(app: app, scripting: scripting, terminal: terminal), false)
        }
        return (nil, denied)
    }

    private static func focusGhostty(tty: String) -> NSRunningApplication? {
        let focus = NSSelectorFromString("focus")
        // Older Ghostty versions have neither `tty` nor `focus`.
        guard let g = ghosttyTerminal(tty: tty).found, g.terminal.responds(to: focus) else { return nil }
        g.terminal.perform(focus)
        return g.terminal.lastError() == nil ? g.app : nil
    }

    private static func sendGhostty(_ line: String, _ ref: TerminalRef) -> Outcome {
        let (found, denied) = ghosttyTerminal(tty: ref.tty)
        let input = NSSelectorFromString("inputText:to:"), action = NSSelectorFromString("performAction:on:")
        guard let g = found else { return denied ? .denied : .unavailable }
        guard g.scripting.responds(to: input), g.scripting.responds(to: action) else { return .unavailable }
        g.scripting.perform(input, with: line, with: g.terminal)
        guard g.scripting.lastError() == nil else { return .unavailable }
        // Send Enter separately, as with tmux. Use the return byte: `send key` cannot be called here.
        Thread.sleep(forTimeInterval: 0.3)
        g.scripting.perform(action, with: "text:\\r", with: g.terminal)
        return g.scripting.lastError() == nil ? .typed : .unavailable
    }

    // MARK: Terminal and iTerm

    private static func isRunning(_ host: TerminalRef.Host) -> Bool {
        let id = host == .terminal ? "com.apple.Terminal" : "com.googlecode.iterm2"
        return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    /// With `typing`, types and sends; otherwise, just selects the tab. Returns "ok" or "missing".
    static func script(_ ref: TerminalRef, typing: String?) -> String {
        let device = "/dev/\(ref.tty)"
        let text = typing.map { $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        if ref.host == .iterm {
            let action = text.map { """
                            tell s to write text "\($0)" newline NO
                            delay 0.3
                            tell s to write text ""
            """ } ?? """
                            select s
                            select t
                            select w
                            activate
            """
            return """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "\(device)" then
            \(action)
                                return "ok"
                            end if
                        end repeat
                    end repeat
                end repeat
                return "missing"
            end tell
            """
        }
        let action = text.map { """
                        do script "\($0)" in t
                        delay 0.3
                        do script "" in t
        """ } ?? """
                        set selected of t to true
                        set index of w to 1
                        activate
        """
        return """
        tell application id "com.apple.Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(device)" then
        \(action)
                        return "ok"
                    end if
                end repeat
            end repeat
            return "missing"
        end tell
        """
    }

    /// Use `osascript`: NSAppleScript is not thread-safe, and media already uses its own thread. Automation permission
    /// still belongs to Beiral, which is responsible for the process.
    private static func apple(_ source: String) -> Outcome {
        let r = run("/usr/bin/osascript", ["-e", source], captureErrors: true)
        // -1743: the user has not granted Automation permission.
        if r.status != 0 { return r.output.contains("-1743") ? .denied : .unavailable }
        return r.output.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" ? .typed : .unavailable
    }

    private static func run(_ path: String, _ args: [String], captureErrors: Bool = false) -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = captureErrors ? pipe : FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
