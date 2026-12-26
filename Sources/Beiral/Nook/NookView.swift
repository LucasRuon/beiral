import SwiftUI

/// Home: a row of widgets side by side. In edit mode, widgets ignore input and can be dragged.
struct NookView: View {
    @EnvironmentObject var model: NotchModel
    @ObservedObject private var store = NookStore.shared

    var body: some View {
        let items = model.nookRow
        // Width comes from the model, not a GeometryReader: it would change every frame during the opening animation.
        let available = model.openWidth(for: .nook) - NookLayout.margins
        if items.isEmpty {
            VStack(spacing: 8) {
                if model.isEditingNook {
                    Text("Drag a widget here.").font(.system(size: 13, weight: .semibold))
                } else {
                    Text("Home is empty.").font(.system(size: 13, weight: .semibold))
                    Button("Edit Workspace") { model.editNook() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if NookLayout.scrolls(items, available: available) {
            ScrollView(.horizontal, showsIndicators: false) { tiles(items, stretch: 1, scrolls: true) }
        } else {
            // When space is narrower than the row, shrink the entire row instead of clipping the last widget.
            let scale = NookLayout.scale(for: items, available: available)
            GeometryReader { g in
                tiles(items, stretch: NookLayout.stretch(for: items, available: available / scale), scrolls: false)
                    .frame(width: available / scale, height: g.size.height / scale)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: available, height: g.size.height, alignment: .topLeading)
            }
            .frame(width: available)
        }
    }

    private func tiles(_ items: [NookItem], stretch: CGFloat, scrolls: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                if index > 0 {
                    Rectangle().fill(.white.opacity(store.dividers ? 0.16 : 0))
                        .frame(width: 1)
                        .padding(.vertical, 14)
                        .frame(width: NookLayout.spacing)
                }
                let width = (item.width * stretch).rounded(.down)
                Group {
                    // Items outside Home are only created on drop: hovering does not activate the camera or location services.
                    if store.visible.contains(item) {
                        NookTile(item: item, width: width, scrolls: scrolls)
                    } else {
                        Color.clear.frame(width: width).frame(maxHeight: .infinity)
                    }
                }
                    .modifier(NookEditTile(item: item, index: index, count: items.count, editing: model.isEditingNook,
                                           dragged: model.nookDrag?.isPlaceholder(item) == true))
            }
        }
        .frame(maxHeight: .infinity)
    }
}

/// A row widget at its own width.
private struct NookTile: View {
    let item: NookItem
    let width: CGFloat
    /// The row scrolls horizontally: swiping over music does not change tracks.
    let scrolls: Bool

    var body: some View {
        content
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .clipped()
    }

    @ViewBuilder private var content: some View {
        switch item {
        case .media: MediaTile(compact: width < 360, swipeToSkip: !scrolls)
        case .calendar: card { CalendarWidget(compact: true) }
        case .notes: card { NotesWidget(compact: true) }
        case .todos: card { TodosWidget() }
        case .pomodoro: card { PomodoroWidget(compact: true) }
        case .timers: card { TimersWidget() }
        case .clipboard: card { ClipboardWidget() }
        case .mirror: MirrorWidget(compact: true)
        case .pulse: PulseWidget(compact: true)
        case .shortcuts: card { ShortcutsWidget(compact: true) }
        case .volume: card { VolumeWidget() }
        case .usage: card { AIUsageWidget() }
        case .weather: card { WeatherWidget(compact: true) }
        case .tray: NookTrayWidget()
        }
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(8)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Player in the Home row or Music area; Up Next, lyrics, and audio output replace it.
struct MediaTile: View {
    let compact: Bool
    let swipeToSkip: Bool
    @State private var panel: PlayerPanel?

    private func close() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { panel = nil }
    }

    var body: some View {
        switch panel {
        case .upcoming: UpcomingView().modifier(BackToPlayer(action: close))
        case .lyrics: LyricsView().modifier(BackToPlayer(action: close))
        case .output:
            OutputList(onClose: close)
                .padding(12)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        case nil:
            MediaPlayerView(panel: $panel, compact: compact, swipeToSkip: swipeToSkip)
                .frame(maxHeight: .infinity)
        }
    }
}

private struct BackToPlayer: ViewModifier {
    let action: () -> Void
    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            Button(action: action) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("Back to the player")
        }
    }
}

extension String {
    /// Capitalize only the first letter ("december 2026" → "December 2026").
    var firstUpper: String { prefix(1).uppercased() + dropFirst() }
}
