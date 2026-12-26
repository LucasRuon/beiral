import AppKit
import SwiftUI
import Combine

/// "Show on all displays": also show the HUD on displays without Beiral's notch, in a separate click-through window
/// that exists only while the HUD is visible.
@MainActor
final class HUDMirror {
    static let shared = HUDMirror()

    private var panels: [CGDirectDisplayID: NSPanel] = [:]
    private var observer: AnyCancellable?
    private var closing: DispatchWorkItem?

    func start() {
        guard observer == nil else { return }
        observer = HUDService.shared.$event.sink { [weak self] event in
            MainActor.assumeIsolated { self?.changed(showing: event != nil) }
        }
    }

    /// Displays needing a copy: those without Beiral's notch, excluding fullscreen displays where the HUD is not
    /// allowed.
    nonisolated static func targets<ID: Hashable>(all: [ID], withNotch: Set<ID>, blocked: Set<ID>) -> [ID] {
        all.filter { !withNotch.contains($0) && !blocked.contains($0) }
    }

    private func changed(showing: Bool) {
        closing?.cancel(); closing = nil
        guard showing, Preferences.hudEnabled, Preferences.hudAllScreens else { return close(after: showing ? 0 : 0.45) }
        let screens = NSScreen.screens
        let covered = Set(NotchManager.current?.controllers.compactMap { $0.model.geometry.screen.displayID } ?? [])
        let blocked = FullscreenItem.hud.isOn() ? [] : Set(screens.filter { FullscreenMonitor.shared.isFullscreen($0) }.compactMap(\.displayID))
        let targets = Set(Self.targets(all: screens.compactMap(\.displayID), withNotch: covered, blocked: blocked))
        for (id, panel) in panels where !targets.contains(id) { panel.close(); panels[id] = nil }
        for screen in screens {
            guard let id = screen.displayID, targets.contains(id) else { continue }
            let geometry = NotchGeometry(screen: screen)
            let size = CGSize(width: (geometry.notchSize.width + 2 * HUDLayout.labeledWing + 24) * geometry.scale,
                              height: (geometry.notchSize.height + HUDLayout.classicExtraHeight + 24) * geometry.scale)
            let f = screen.frame
            let frame = NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height, width: size.width, height: size.height)
            if let panel = panels[id] {
                if panel.frame != frame { panel.setFrame(frame, display: true) }
                continue
            }
            let panel = NotchPanel(frame: frame)
            let host = NSHostingView(rootView: HUDMirrorView(geometry: geometry))
            host.sizingOptions = []
            panel.contentView = host
            panel.orderFrontRegardless()
            panels[id] = panel
        }
    }

    /// Let the HUD collapse before removing the windows.
    private func close(after delay: TimeInterval) {
        guard !panels.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for p in self.panels.values { p.close() }
            self.panels = [:]
        }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

private struct HUDMirrorView: View {
    let geometry: NotchGeometry
    @ObservedObject private var hud = HUDService.shared
    /// Last event, so the view does not go blank while collapsing.
    @State private var last: HUDEvent?

    var body: some View {
        let style = Preferences.hudStyle
        let open = hud.event != nil
        let full = HUDLayout.size(notch: geometry.notchSize, style: style, labels: Preferences.hudLabels)
        let size = open ? full : geometry.notchSize
        let shape: AnyShape = geometry.isIsland
            ? AnyShape(RoundedRectangle(cornerRadius: min(size.height / 2, 22), style: .continuous))
            : AnyShape(NotchShape(topRadius: NotchShape.closedTopRadius, bottomRadius: 12))
        ZStack(alignment: .top) {
            Color.black
            if let event = hud.event ?? last {
                HUDView(event: event, notchSize: geometry.notchSize, style: style, labels: Preferences.hudLabels)
                    .frame(width: full.width, height: full.height)
                    .opacity(open ? 1 : 0)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .opacity(open ? 1 : 0)
        .padding(.top, geometry.topGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: open)
        .onAppear { last = hud.event }
        .onChange(of: hud.event) { _, new in if let new { last = new } }
        .modifier(NotchScaled(scale: geometry.scale))
    }
}
