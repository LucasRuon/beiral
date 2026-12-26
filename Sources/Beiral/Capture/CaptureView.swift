import SwiftUI

/// The notch's Capture area: actions and recent captures.
struct CaptureView: View {
    @ObservedObject private var capture = CaptureCoordinator.shared
    @ObservedObject private var recording = RecordingController.shared
    @ObservedObject private var pins = PinWindow.board

    var body: some View {
        let _ = capture.revision
        let recents = Array(CaptureRecents.list().prefix(capture.lastLink == nil ? 4 : 2))
        VStack(alignment: .leading, spacing: 10) {
            if recording.isActive || recording.phase == .saving { RecordingControlsRow() } else {
            HStack(spacing: 8) {
                ForEach(CaptureAction.allCases.filter(\.isShot)) { action in
                    Button { capture.perform(action) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: action.symbol).font(.system(size: 18))
                            Text(action.title).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(ShortcutAction.capture(action)?.label ?? action.title)
                }
            }
            }
            HStack(spacing: 8) {
                if recents.isEmpty {
                    Text("Captures show up here.").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    ForEach(recents, id: \.path) { url in
                        RecentThumbnail(url: url, revision: capture.revision)
                    }
                }
                Spacer(minLength: 8)
                if let link = capture.lastLink {
                    Button { NSWorkspace.shared.open(link) } label: {
                        Label(link.host() ?? String(localized: "Open Link"), systemImage: "link")
                            .font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(.blue.opacity(0.35), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: 170)
                    .help(String(localized: "open.url", defaultValue: "Open \(link.absoluteString)"))
                }
                iconChip(.history)
                pinsChip
                iconChip(.editor)
                iconsChip
                chip(.restore)
                chip(.clipboardImage)
            }
            .frame(height: 44)
            if let note = Self.note() {
                Text(note).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func iconChip(_ action: CaptureAction) -> some View {
        Button { capture.perform(action) } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 30, height: 26)
                .background(.white.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(action.title)
        .accessibilityLabel(action.title)
    }

    /// With no pinned images, pins an area; otherwise, shows a menu.
    private var pinsChip: some View {
        Menu {
            Button("Pin Area…") { capture.perform(.pinArea) }
            Button("Pin Image…") { capture.perform(.pinImage) }
            Button("Pin Copied Image") { capture.perform(.pinClipboard) }
            if pins.count > 0 {
                Divider()
                Button(pins.hidden ? "Show Pinned" : "Hide Pinned") { capture.perform(.togglePins) }
                if pins.locked { Button("Unlock Pinned") { PinWindow.unlockAll() } }
                Button("Close Pinned") { PinWindow.closeAll() }
            }
        } label: {
            Image(systemName: pins.locked ? "lock.fill" : pins.count > 0 ? "pin.fill" : "pin")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 30, height: 26)
                .background(.white.opacity(pins.count > 0 ? 0.28 : 0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Pin to Screen")
        .accessibilityLabel("Pin to Screen")
    }

    private var iconsChip: some View {
        let hidden = DesktopIcons.shared.isHidden
        return Button { capture.perform(.desktopIcons) } label: {
            Image(systemName: hidden ? "eye" : "eye.slash")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 30, height: 26)
                .background(.white.opacity(hidden ? 0.28 : 0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(hidden ? "Show Desktop Icons" : "Hide the Desktop Icons")
        .accessibilityLabel(hidden ? "Show Desktop Icons" : "Hide the Desktop Icons")
    }

    private func chip(_ action: CaptureAction) -> some View {
        Button { capture.perform(action) } label: {
            Label(action.title, systemImage: action.symbol)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).frame(height: 26)
                .background(.white.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    static func note() -> String? {
        if !CGPreflightScreenCaptureAccess() { return String(localized: "Capture needs the Screen Recording permission, requested the first time.") }
        if UserDefaults.standard.bool(forKey: Pref.captureShortcuts), Rival.printou.isRunning {
            return String(localized: "Printou is open: the capture shortcuts stay with it until you close it.")
        }
        return nil
    }
}

private struct RecentThumbnail: View {
    let url: URL
    let revision: Int
    @State private var image: NSImage?

    var body: some View {
        Button { CaptureCoordinator.shared.open(url, external: false) } label: {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .frame(width: 58, height: 40)
            .background(.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(url.lastPathComponent)
        .contextMenu {
            if CaptureItem.Kind(url) == .image { Button("Pin to Screen") { CaptureCoordinator.shared.pin(url) } }
            if CaptureItem.Kind(url) != .gif {
                Button(CaptureItem.Kind(url) == .image ? "Annotate" : "Edit Video") {
                    CaptureCoordinator.shared.edit(url, external: false)
                }
            }
        }
        .accessibilityLabel(url.lastPathComponent)
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .task(id: "\(url.path) \(revision)") { image = await Thumbnail.load(at: url, maxPixels: 120) }
    }
}
