import AppKit
import AVFoundation
import SwiftUI

/// After selecting an area: microphone, audio, camera, clicks, and keys. ↩ records video, ⌥↩ records GIF, Esc
/// cancels.
@MainActor
final class RecordingPrepPanel: CaptureChromePanel {
    private let onCancel: () -> Void

    init(screen: NSScreen, area: CGRect, preferGIF: Bool, start: @escaping (Bool) -> Void, cancel: @escaping () -> Void) {
        onCancel = cancel
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let hosting = FirstMouseHostingView(rootView: PrepBar(preferGIF: preferGIF, start: start, cancel: cancel).padding(10))
        let size = hosting.fittingSize
        let visible = screen.visibleFrame
        // Just below the area; if it does not fit, above it or within the screen. Centered for full-screen recording.
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.minY - size.height - 14)
        if area.width >= screen.frame.width, area.height >= screen.frame.height { origin.y = visible.midY - size.height / 2 }
        if origin.y < visible.minY + 8 { origin.y = area.maxY + 14 }
        if origin.y + size.height > visible.maxY - 8 { origin.y = visible.minY + 24 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        setFrame(CGRect(origin: origin, size: size), display: false)
        contentView = hosting
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }
}

enum CaptureDevices {
    static var microphones: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }
}

private struct PrepBar: View {
    let preferGIF: Bool
    let start: (Bool) -> Void
    let cancel: () -> Void
    @AppStorage(Pref.recordMicrophone) private var microphone = false
    @AppStorage(Pref.recordMicrophoneID) private var microphoneID = ""
    @AppStorage(Pref.recordSystemAudio) private var systemAudio = false
    @AppStorage(Pref.recordCamera) private var camera = false
    @AppStorage(Pref.recordCameraID) private var cameraID = ""
    @AppStorage(Pref.recordClicks) private var clicks = true
    @AppStorage(Pref.recordKeys) private var keys = KeystrokeMode.off.rawValue

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Menu {
                    Button("No microphone") { microphone = false }
                    Divider()
                    Button("System default microphone") { microphone = true; microphoneID = "" }
                    ForEach(CaptureDevices.microphones, id: \.uniqueID) { device in
                        Button(device.localizedName) { microphone = true; microphoneID = device.uniqueID }
                    }
                } label: {
                    glyph(microphone ? "mic.fill" : "mic.slash", on: microphone)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Microphone").accessibilityLabel(microphone ? "Microphone on" : "Microphone off")

                toggle(systemAudio ? "speaker.wave.2.fill" : "speaker.slash", on: systemAudio, String(localized: "System audio")) { systemAudio.toggle() }

                Menu {
                    Button("No camera") { camera = false }
                    Divider()
                    ForEach(MirrorSession.cameras(), id: \.uniqueID) { device in
                        Button(device.localizedName) { camera = true; cameraID = device.uniqueID }
                    }
                } label: {
                    glyph(camera ? "video.fill" : "video.slash", on: camera)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Camera").accessibilityLabel(camera ? "Camera on" : "Camera off")

                toggle("cursorarrow.click.2", on: clicks, String(localized: "Highlight Clicks")) { clicks.toggle() }
                toggle("keyboard", on: keys != KeystrokeMode.off.rawValue, String(localized: "Show typed shortcuts")) {
                    keys = (keys == KeystrokeMode.off.rawValue ? KeystrokeMode.shortcuts : .off).rawValue
                    // Permission is requested only when enabled.
                    if keys != KeystrokeMode.off.rawValue, !CaptureSource.isFake, !KeyTap.hasPermission { CGRequestListenEventAccess() }
                }
            }
            .padding(.horizontal, 10).frame(height: 40)
            .glassEffect(.regular, in: .capsule)

            Button { start(false) } label: { Label("Record Video", systemImage: "record.circle") }
                .buttonStyle(.glassProminent).tint(.red)
                .keyboardShortcut(preferGIF ? KeyboardShortcut(.return, modifiers: .option) : .defaultAction)
            Button("GIF") { start(true) }
                .buttonStyle(.glass)
                .keyboardShortcut(preferGIF ? .defaultAction : KeyboardShortcut(.return, modifiers: .option))
                .help(preferGIF ? "Record GIF (↩)" : "Record GIF (⌥↩)")
            Button(action: cancel) { Image(systemName: "xmark") }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
                .help("Cancel (Esc)")
                .accessibilityLabel("Cancel")
        }
        .controlSize(.large)
        .fixedSize()
    }

    private func glyph(_ symbol: String, on: Bool) -> some View {
        Image(systemName: symbol).opacity(on ? 1 : 0.45).frame(width: 30, height: 30).contentShape(Rectangle())
    }

    private func toggle(_ symbol: String, on: Bool, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { glyph(symbol, on: on) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}
