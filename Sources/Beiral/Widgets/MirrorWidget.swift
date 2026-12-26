import AVFoundation
import AppKit
import SwiftUI

/// Mirror image shape.
enum MirrorShape: String, CaseIterable, Identifiable {
    case wide, square, circle
    var id: String { rawValue }
    var title: String {
        switch self {
        case .wide: String(localized: "Fill")
        case .square: String(localized: "Square")
        case .circle: String(localized: "Circle")
        }
    }
    /// Width ÷ height; `nil` fills all available space.
    var ratio: CGFloat? { self == .wide ? nil : 1 }
    var clip: AnyShape {
        self == .circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Camera as a mirror. The session runs only while the widget is onscreen.
@MainActor
final class MirrorSession: ObservableObject {
    static let shared = MirrorSession()

    enum State { case idle, running, denied, noCamera }
    @Published private(set) var state: State = .idle
    let session = AVCaptureSession()
    /// Changes when the camera switches so the preview is rebuilt.
    @Published private(set) var preview = UUID()
    /// The camera in the session (or being added to it).
    private var device: AVCaptureDevice?
    private var watching = false
    /// Number of onscreen Mirror views (one per display). Keep the camera on only if at least one is visible.
    private var users = 0
    /// Serial queue: start and stop never overtake each other (on a concurrent queue, stop could precede start).
    private let sessionQueue = DispatchQueue(label: "beiral.mirror.session", qos: .userInitiated)

    /// Cameras connected to the Mac: built-in, external, iPhone, and virtual.
    static func cameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
                                         mediaType: .video, position: .unspecified).devices
    }

    /// The selected camera, if connected; otherwise the system default (`nil`: any camera).
    nonisolated static func pick(chosen: String, available: [String], standard: String?) -> String? {
        if available.contains(chosen) { return chosen }
        return standard ?? available.first
    }

    func start() {
        if !watching {
            watching = true
            // Camera changes in Settings take effect immediately. The session lasts while the app runs: nothing to remove.
            NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, self.state == .running { self.run() } }
            }
        }
        users += 1
        guard users == 1 else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                // The dialog may take a while and the widget may leave the screen: start only if it still has a user.
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard self.users > 0 else { return }
                    if ok { self.run() } else { self.state = .denied }
                } }
            }
        default: state = .denied
        }
    }

    private func run() {
        let cameras = Self.cameras()
        let chosen = UserDefaults.standard.string(forKey: Pref.mirrorCamera) ?? ""
        let id = Self.pick(chosen: chosen, available: cameras.map(\.uniqueID),
                           standard: AVCaptureDevice.default(for: .video)?.uniqueID)
        state = .running
        let s = session
        // Nothing changed: leave the session alone. If the selection changes or the camera disconnects (webcam, iPhone),
        // replace the input.
        if device?.uniqueID == id && device?.isConnected == true {
            sessionQueue.async { if !s.isRunning { s.startRunning() } }
            return
        }
        guard let new = cameras.first(where: { $0.uniqueID == id }),
              let input = try? AVCaptureDeviceInput(device: new) else { device = nil; state = .noCamera; return }
        device = new
        // Configure and start on the same queue: calling `startRunning` during configuration crashes the app.
        sessionQueue.async {
            s.beginConfiguration()
            s.inputs.forEach(s.removeInput)
            s.sessionPreset = .medium
            if s.canAddInput(input) { s.addInput(input) }
            s.commitConfiguration()
            if !s.isRunning { s.startRunning() }
            // The new input has a new video connection: rebuild the preview and apply mirroring again.
            DispatchQueue.main.async { MainActor.assumeIsolated { self.preview = UUID() } }
        }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        turnOff()
    }

    /// Shut down even if a view disappeared without notifying us.
    func releaseAll() {
        users = 0
        turnOff()
    }

    private func turnOff() {
        let s = session
        sessionQueue.async { if s.isRunning { s.stopRunning() } }
        if state == .running { state = .idle }
    }
}

private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        // Mirrored, like a real mirror.
        layer.connection?.automaticallyAdjustsVideoMirroring = false
        layer.connection?.isVideoMirrored = true
        v.layer = layer
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct MirrorWidget: View {
    var compact = false
    @ObservedObject private var mirror = MirrorSession.shared
    /// The camera starts only on click: hovering over the notch with Mirror selected does not turn on the green light.
    @State private var active = false
    @AppStorage(Pref.mirrorShape) private var shapeRaw = MirrorShape.wide.rawValue
    @AppStorage(Pref.mirrorAutoStart) private var autoStart = false
    private var shape: MirrorShape { MirrorShape(rawValue: shapeRaw) ?? .wide }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.07))
            switch active ? mirror.state : .idle {
            case .idle where !active:
                Button { active = true; mirror.start() } label: {
                    if compact {
                        VStack(spacing: 6) {
                            Image(systemName: "camera.fill").font(.system(size: 20))
                                .frame(width: 52, height: 52).background(.white.opacity(0.12), in: Circle())
                            Text("Mirror").font(.system(size: 11, weight: .semibold))
                        }
                        .contentShape(Rectangle())
                    } else {
                        Label("Turn On Mirror", systemImage: "camera.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(.white.opacity(0.12), in: Capsule())
                            .contentShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
            case .running:
                CameraPreview(session: mirror.session)
                    .id(mirror.preview)
                    .aspectRatio(shape.ratio, contentMode: .fit)
                    .clipShape(shape.clip)
            case .idle:
                VStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(compact ? "Starting…" : "Starting the camera… if macOS asks for permission, accept it.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            case .denied:
                message("camera.fill", String(localized: "No camera permission."), String(localized: "Allow Beiral in System Settings > Privacy & Security > Camera.")) {
                    Button(compact ? "Settings…" : "Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                    }
                }
            case .noCamera:
                message("video.slash.fill", String(localized: "No camera found."), String(localized: "Connect a camera and open the widget again.")) { EmptyView() }
            }
        }
        .onAppear {
            // Automatic startup does not request permission: only a click does.
            if autoStart && !active && AVCaptureDevice.authorizationStatus(for: .video) == .authorized { active = true; mirror.start() }
        }
        .onDisappear { if active { mirror.stop(); active = false } }
    }

    @ViewBuilder private func message<A: View>(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder action: () -> A) -> some View {
        if compact {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 20))
                Text(title).font(.system(size: 10)).multilineTextAlignment(.center)
                action().controlSize(.small)
            }
            .padding(6)
            .help(detail)
        } else {
            full(symbol, title, detail, action: action)
        }
    }

    private func full<A: View>(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder action: () -> A) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 24))
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
            action()
        }
    }
}
