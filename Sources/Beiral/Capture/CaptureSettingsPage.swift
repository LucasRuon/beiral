import AVFoundation
import SwiftUI

/// Settings > Capture.
struct CaptureSettingsPage: View {
    @AppStorage(Pref.captureArea) private var area = true
    @AppStorage(Pref.captureQuickAccess) private var quickAccess = true
    @AppStorage(Pref.captureSave) private var save = true
    @AppStorage(Pref.captureCopy) private var copy = false
    @AppStorage(Pref.captureCopyFile) private var copyFile = false
    @AppStorage(Pref.captureToTray) private var toTray = true
    @AppStorage(Pref.captureAnnotate) private var annotate = false
    @AppStorage(Pref.captureInverseArrow) private var inverseArrow = false
    @AppStorage(Pref.captureObjectShadow) private var objectShadow = true
    @AppStorage(Pref.captureExpandCanvas) private var expandCanvas = false
    @AppStorage(Pref.captureFormat) private var format = CaptureFormat.png.rawValue
    @AppStorage(Pref.captureFolder) private var folder = ""
    @AppStorage(Pref.captureNamePattern) private var pattern = CaptureOutput.defaultPattern()
    @AppStorage(Pref.captureAskName) private var askName = false
    @AppStorage(Pref.captureRetinaSuffix) private var suffix = false
    @AppStorage(Pref.captureOneX) private var oneX = false
    @AppStorage(Pref.captureSRGB) private var sRGB = true
    @AppStorage(Pref.captureBorder) private var border = false
    @AppStorage(Pref.captureFreeze) private var freeze = true
    @AppStorage(Pref.captureShowCursor) private var cursor = false
    @AppStorage(Pref.captureTimerSeconds) private var timer = 5
    @AppStorage(Pref.captureWindowBackground) private var background = WindowBackground.transparent.rawValue
    @AppStorage(Pref.captureWindowPadding) private var padding = 48.0
    @AppStorage(Pref.captureWindowShadow) private var shadow = true
    @AppStorage(Pref.captureHideIcons) private var hideIcons = false
    @AppStorage(Pref.captureTextLanguage) private var language = CaptureTextLanguage.auto.rawValue
    @AppStorage(Pref.captureTextLineBreaks) private var lineBreaks = true
    @AppStorage(Pref.captureSound) private var sound = true
    @AppStorage(Pref.captureShutter) private var shutter = CaptureShutter.system.rawValue
    @AppStorage(Pref.captureQASide) private var side = QuickAccessSide.left.rawValue
    @AppStorage(Pref.captureQASize) private var size = 1.0
    @AppStorage(Pref.captureQATimeout) private var timeout = QuickAccessTimeout.never.rawValue
    @AppStorage(Pref.captureQASeconds) private var seconds = 30.0
    @AppStorage(Pref.captureQACloseAfterDrag) private var closeAfterDrag = true
    @AppStorage(Pref.recordPrepBar) private var prepBar = true
    @AppStorage(Pref.recordCountdown) private var countdown = true
    @AppStorage(Pref.recordFPS) private var fps = 30
    @AppStorage(Pref.recordResolution) private var resolution = RecordingResolution.original.rawValue
    @AppStorage(Pref.recordCursor) private var recordCursor = true
    @AppStorage(Pref.recordClicks) private var clicks = true
    @AppStorage(Pref.recordStudio) private var studio = true
    @AppStorage(Pref.recordKeys) private var keys = KeystrokeMode.off.rawValue
    @AppStorage(Pref.recordSystemAudio) private var systemAudio = false
    @AppStorage(Pref.recordMicrophone) private var microphone = false
    @AppStorage(Pref.recordMicrophoneID) private var microphoneID = ""
    @AppStorage(Pref.recordCamera) private var camera = false
    @AppStorage(Pref.recordCameraID) private var cameraID = ""
    @AppStorage(Pref.recordGIFFPS) private var gifFPS = 15
    @AppStorage(Pref.recordGIFWidth) private var gifWidth = 800
    @AppStorage(Pref.recordCopy) private var recordCopy = false
    @AppStorage(Pref.recordToTray) private var recordToTray = false

    var body: some View {
        Section("Notch Area") {
            Toggle("Capture area in the menu", isOn: $area)
            SettingsText(String(localized: "Shortcuts are in Settings > Shortcuts. The Screen Recording permission is requested on the first capture."))
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("After Capturing") {
            Toggle("Show the quick access thumbnail", isOn: $quickAccess)
            Toggle("Save to the captures folder", isOn: $save)
            Toggle("Copy the image", isOn: $copy)
            Toggle("When copying a saved capture, take the file too", isOn: $copyFile)
            Toggle("Keep in the Shelf", isOn: $toTray)
            Toggle("Open in the editor, instead of the thumbnail", isOn: $annotate)
        }
        Section("Image Editor") {
            Toggle("Arrow points to where the drag started (⌥ inverts)", isOn: $inverseArrow)
            Toggle("Shadow on objects", isOn: $objectShadow)
            Toggle("The canvas grows to fit what goes past the edge", isOn: $expandCanvas)
        }
        Section("File") {
            LabeledContent("Folder") {
                HStack {
                    Text((folder.isEmpty ? CaptureFolders.standard.path : folder) as String)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Choose…", action: choose)
                    if !folder.isEmpty { Button("Default") { folder = "" } }
                }
            }
            options(String(localized: "Format"), CaptureFormat.self, $format)
            TextField("Name", text: $pattern)
            Text("{date}, {time} and {app} are replaced. Example: \(CaptureOutput.baseName(pattern: pattern, app: "Safari"))")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Ask for the name when saving", isOn: $askName)
            Toggle("End the name with @2x on Retina displays", isOn: $suffix)
            Toggle("Scale Retina displays down to 1x", isOn: $oneX)
            Toggle("Convert colors to sRGB", isOn: $sRGB)
            Toggle("Thin outline on the image", isOn: $border)
        }
        Section("When Capturing") {
            Toggle("Freeze the screen while I choose", isOn: $freeze)
            Toggle("Include the pointer (full screen)", isOn: $cursor)
            Toggle("Hide desktop icons", isOn: $hideIcons)
            Stepper("Timer: \(timer) s", value: $timer, in: 1...60)
            Toggle("Sound", isOn: $sound)
            options(String(localized: "Which sound"), CaptureShutter.self, $shutter)
                .disabled(!sound)
                .onChange(of: shutter) { _, raw in CaptureShutter(rawValue: raw)?.play() }
        }
        Section("Screen Recording") {
            Toggle("Show the options bar before recording", isOn: $prepBar)
            Toggle("3-second countdown", isOn: $countdown)
            Picker("Frames per second", selection: $fps) {
                Text("30").tag(30)
                Text("60").tag(60)
            }
            options(String(localized: "Resolution"), RecordingResolution.self, $resolution)
            Toggle("Show the pointer", isOn: $recordCursor)
            Toggle("Highlight clicks", isOn: $clicks)
            options(String(localized: "Keys in the video"), KeystrokeMode.self, $keys)
                .onChange(of: keys) { _, raw in
                    // Requested only when enabled.
                    if raw != KeystrokeMode.off.rawValue, !CaptureSource.isFake, !KeyTap.hasPermission { CGRequestListenEventAccess() }
                }
            Text("Showing keys requires the Input Monitoring permission. What appears is recorded into the video.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Record clicks for automatic zoom", isOn: $studio)
            Text("Keeps, only on this Mac, where the pointer was and when there were clicks and keys (never which keys), so the video editor can zoom in by itself.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Recording Sound and Camera") {
            Toggle("System audio", isOn: $systemAudio)
            Toggle("Microphone", isOn: $microphone)
            if microphone { devices(String(localized: "Which microphone"), CaptureDevices.microphones, $microphoneID) }
            Toggle("Camera", isOn: $camera)
            if camera { devices(String(localized: "Which camera"), MirrorSession.cameras(), $cameraID) }
            Text("GIF has no sound.").font(.callout).foregroundStyle(.secondary)
        }
        Section("After Recording") {
            Text("The recording is always saved in the captures folder.").font(.callout).foregroundStyle(.secondary)
            Toggle("Copy the file", isOn: $recordCopy)
            Toggle("Keep a copy in the Shelf", isOn: $recordToTray)
            Picker("GIF frames per second", selection: $gifFPS) {
                ForEach([10, 15, 20, 30], id: \.self) { Text("\($0)").tag($0) }
            }
            Picker("Maximum GIF width", selection: $gifWidth) {
                ForEach([480, 640, 800, 960, 1280], id: \.self) { Text("\($0) px").tag($0) }
            }
        }
        Section("Text and QR Code") {
            options(String(localized: "Language"), CaptureTextLanguage.self, $language)
            Toggle("Keep line breaks", isOn: $lineBreaks)
            Text("Reading happens on this Mac; the result goes to the clipboard.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Window Capture") {
            options(String(localized: "Background"), WindowBackground.self, $background)
            LabeledContent("Margin") {
                Slider(value: $padding, in: 0...120, step: 4) { Text("Margin") }.labelsHidden()
            }
            .disabled(background == WindowBackground.transparent.rawValue)
            Toggle("Window shadow", isOn: $shadow)
            Text("⇧ while clicking the window captures without the background.").font(.callout).foregroundStyle(.secondary)
        }
        Section("Quick Access Thumbnail") {
            options(String(localized: "Side"), QuickAccessSide.self, $side)
            LabeledContent("Size") {
                Slider(value: $size, in: 0.6...1.6, step: 0.1) { Text("Size") }.labelsHidden()
            }
            options(String(localized: "When unused"), QuickAccessTimeout.self, $timeout)
            if timeout != QuickAccessTimeout.never.rawValue {
                Stepper("After \(Int(seconds)) s", value: $seconds, in: 5...300, step: 5)
            }
            Toggle("Close after dragging out (⌥ keeps it)", isOn: $closeAfterDrag)
        }
    }

    private func options<T: CaptureOption>(_ title: String, _: T.Type, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            ForEach(T.allCases) { Text($0.title).tag($0.rawValue) }
        }
    }

    private func devices(_ title: String, _ list: [AVCaptureDevice], _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            Text("System default").tag("")
            ForEach(list, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Use This Folder")
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
}
