import AppKit

/// Items added to the Shelf without dragging: the Services menu and Shortcuts app.
@MainActor
enum TrayIntake {
    /// Files, a link, or text from a pasteboard. `false` when there is nothing to save
    /// (items marked as concealed, such as passwords, are excluded).
    @discardableResult
    static func add(from pasteboard: NSPasteboard, to store: TrayStore? = nil,
                    completion: ((Bool) -> Void)? = nil) -> Bool {
        let tray = store ?? .shared
        guard !ClipPasteboard.isHidden(pasteboard) else { return false }
        let files = TrayDrop.files(on: pasteboard)
        if !files.isEmpty {
            tray.add(files, stack: files.count > 1) { completion?($0 > 0) }
            return true
        }
        // A standalone link arrives as a URL; text containing a URL remains text.
        let string = pasteboard.string(forType: .string) ?? (NSURL(from: pasteboard) as URL?)?.absoluteString
        guard let string, accepts(string) else { return false }
        Task { @MainActor in
            let done = await add(text: string, to: tray)
            completion?(done)
        }
        return true
    }

    static func accepts(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= ClipPasteboard.maxTextBytes
    }

    /// Text consisting solely of a web address becomes a link. Saving waits for the Shelf's copy queue
    /// (which may contain a large video), so it runs off the main thread.
    @discardableResult
    static func add(text: String, to store: TrayStore? = nil) async -> Bool {
        let tray = store ?? .shared
        guard accepts(text) else { return false }
        let directory = tray.directory
        guard await Task.detached(operation: { TrayDrop.write(text: text, into: directory) }).value != nil else { return false }
        tray.reload()
        return true
    }
}

/// macOS Services menu (app → Services). Names and messages are in `NSServices` in Info.plist.
final class ServicesProvider: NSObject {
    static let shared = ServicesProvider()

    /// Save selected text to history without going through the clipboard.
    @objc func saveToHistory(_ pasteboard: NSPasteboard, userData: String?,
                             error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        MainActor.assumeIsolated {
            guard !ClipPasteboard.isHidden(pasteboard), let text = pasteboard.string(forType: .string),
                  ClipboardHistory.shared.addText(text) != nil else {
                error.pointee = (ClipboardHistory.shared.enabled ? String(localized: "There’s no text to save.")
                                 : String(localized: "The Beiral clipboard history is off.")) as NSString
                return
            }
        }
    }

    @objc func addToTray(_ pasteboard: NSPasteboard, userData: String?,
                         error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        MainActor.assumeIsolated {
            guard AppModule.tray.isOn() else {
                error.pointee = String(localized: "The Beiral Shelf is off.") as NSString
                return
            }
            let shown: (Bool) -> Void = { if $0 { NotificationCenter.default.post(name: .beiralShowTray, object: nil) } }
            if !TrayIntake.add(from: pasteboard, completion: shown) {
                error.pointee = String(localized: "There’s nothing to keep in the Shelf.") as NSString
            }
        }
    }
}
