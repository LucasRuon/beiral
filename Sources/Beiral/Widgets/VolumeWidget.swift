import AppKit
import SwiftUI

/// System volume, audio output, and volume for each app playing audio.
struct VolumeWidget: View {
    @ObservedObject private var service = AppVolumeService.shared
    @ObservedObject private var outputs = AudioOutputs.shared
    @StateObject private var system = SystemVolume()
    @State private var pickingOutput = false

    var body: some View {
        // A fixed container: in a `Group`, `onAppear` would run again on every switch between the list and mixer.
        ZStack {
            if pickingOutput {
                OutputList { pickingOutput = false }
            } else {
                mixer
            }
        }
        .onAppear { service.appear(); outputs.appear(); system.start() }
        .onDisappear { service.disappear(); outputs.disappear(); system.stop() }
    }

    private var mixer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { system.toggleMute() } label: {
                    Image(systemName: Self.speaker(system.muted ? 0 : system.volume))
                        .font(.system(size: 12, weight: .semibold)).frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(system.muted ? "Unmute" : "Mute")
                LevelBar(value: system.muted ? 0 : system.volume) { system.set($0) }
                    .disabled(!system.available).opacity(system.available ? 1 : 0.4)
                Button { pickingOutput = true } label: {
                    Image(systemName: outputs.devices.first { $0.id == outputs.current }?.symbol ?? "hifispeaker")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 26, height: 22).background(.white.opacity(0.1), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).help("Audio output")
            }
            Divider().overlay(.white.opacity(0.12))
            apps
            if let note {
                HStack(spacing: 4) {
                    Text(note).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(2)
                    if service.permission == .denied {
                        Button("Settings…") { NSWorkspace.shared.open(AppPermission.screenAudio.settingsURL) }
                            .font(.system(size: 10))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var note: String? {
        guard !service.volumes.isEmpty else { return nil }
        if service.permission == .denied { return String(localized: "No System Audio Recording permission.") }
        if service.permission == .notAsked { return String(localized: "Allow System Audio Recording for the adjustment to take effect.") }
        if service.permission == .unavailable { return String(localized: "Per-app volume isn’t available on this macOS.") }
        if !service.failed.isEmpty { return String(localized: "One of the apps couldn’t be adjusted.") }
        return nil
    }

    @ViewBuilder private var apps: some View {
        let list = service.visible
        if list.isEmpty {
            Text("No app is playing right now.").font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 5) {
                    ForEach(list) { app in row(app) }
                }
            }
        }
    }

    private func row(_ app: AudioApp) -> some View {
        let volume = service.volume(of: app.id)
        return HStack(spacing: 6) {
            Group {
                if let icon = Self.icon(of: app.id) { Image(nsImage: icon).resizable() }
                else { Image(systemName: "app.fill") }
            }
            .frame(width: 18, height: 18)
            .help(app.name)
            VStack(alignment: .leading, spacing: 0) {
                Text(app.name).font(.system(size: 10)).lineLimit(1).foregroundStyle(app.playing ? .primary : .secondary)
                LevelBar(value: volume) { service.setVolume($0, for: app.id) }
            }
            Button { service.setVolume(volume < 1 ? 1 : 0, for: app.id) } label: {
                Text("\(Int((volume * 100).rounded()))%").font(.system(size: 10).monospacedDigit())
                    .frame(width: 32, height: 20, alignment: .trailing).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(volume < 1 ? Color.accentColor : .secondary)
            .help(volume < 1 ? "Back to 100%" : "Mute this app")
        }
    }

    static func speaker(_ volume: Double) -> String {
        volume <= 0 ? "speaker.slash.fill" : volume < 0.34 ? "speaker.wave.1.fill"
            : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private static func icon(of bundleID: String) -> NSImage? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.icon
    }
}

/// Level bar adjustable by clicking or dragging.
struct LevelBar: View {
    let value: Double
    let onChange: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(.white).frame(width: geo.size.width * min(max(value, 0), 1))
            }
            .frame(height: 5)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                guard geo.size.width > 0 else { return }
                onChange(min(max(v.location.x / geo.size.width, 0), 1))
            })
        }
        .frame(height: 12)
    }
}

/// Default output volume and mute state, monitored while the widget is visible.
@MainActor
final class SystemVolume: ObservableObject {
    @Published private(set) var volume = 0.0
    @Published private(set) var muted = false
    @Published private(set) var available = true
    private var observer: SystemAudio.Observer?

    func start() {
        stop()   // `Observer` retains itself: without stopping the previous one, it would stay alive
        let update: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.read() } }
        observer = SystemAudio.observe(onChange: update, onDeviceChange: update)
        read()
    }

    func stop() {
        observer?.stop()
        observer = nil
    }

    private func read() {
        let v = SystemAudio.volume()
        available = v != nil
        volume = Double(v ?? 0)
        muted = SystemAudio.isMuted() ?? false
    }

    func set(_ value: Double) {
        if muted { SystemAudio.setMuted(false) }
        SystemAudio.setVolume(Float(value))
        read()
    }

    func toggleMute() {
        SystemAudio.setMuted(!muted)
        read()
    }
}

/// Lists audio outputs; selecting one makes it the Mac's default output.
struct OutputList: View {
    var onClose: () -> Void
    @ObservedObject private var outputs = AudioOutputs.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Audio output").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Close")
            }
            ScrollView(showsIndicators: false) {
                VStack(spacing: 2) {
                    ForEach(outputs.devices) { device in
                        Button { outputs.select(device); onClose() } label: {
                            HStack(spacing: 8) {
                                Image(systemName: device.symbol).font(.system(size: 12)).frame(width: 20)
                                Text(device.name).font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 4)
                                if device.id == outputs.current { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                            }
                            .padding(.horizontal, 8).frame(height: 24)
                            .background(.white.opacity(device.id == outputs.current ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { outputs.appear() }
        .onDisappear { outputs.disappear() }
    }
}
