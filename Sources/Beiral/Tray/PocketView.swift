import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Basket's texts: what is in it and how much it takes.
enum PocketText {
    /// "1 image", "3 files"; mixed, "2 items".
    static func label(for paths: [String]) -> String {
        let kinds = Set(paths.map { path -> String in
            let url = URL(fileURLWithPath: path)
            if url.pathExtension.lowercased() == "webloc" { return "link" }
            switch FileConverter.kind(of: url) {
            case .image: return "image"
            case .video: return "video"
            case .pdf: return "pdf"
            default: return "file"
            }
        })
        let count = paths.count
        guard kinds.count == 1, let kind = kinds.first else { return items(count) }
        let one = count == 1
        return switch kind {
        case "link": one ? String(localized: "1 link") : String(localized: "\(count) links")
        case "image": one ? String(localized: "1 image") : String(localized: "\(count) images")
        case "video": one ? String(localized: "1 video") : String(localized: "\(count) videos")
        case "pdf": one ? String(localized: "1 PDF") : String(localized: "\(count) PDFs")
        default: one ? String(localized: "1 file") : String(localized: "\(count) files")
        }
    }

    static func items(_ count: Int) -> String { count == 1 ? String(localized: "1 item") : String(localized: "\(count) items") }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// Total file size, including folder contents.
    nonisolated static func bytes(of paths: [String]) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        func size(_ url: URL) -> Int64 {
            guard let v = try? url.resourceValues(forKeys: keys) else { return 0 }
            guard v.isDirectory == true else { return Int64(v.fileSize ?? 0) }
            guard let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
            var sum: Int64 = 0
            // One at a time: a huge folder is not loaded entirely into memory, and counting stops when the view disappears.
            while !Task.isCancelled, let u = inside.nextObject() as? URL {
                let v = try? u.resourceValues(forKeys: keys)
                if v?.isDirectory != true { sum += Int64(v?.fileSize ?? 0) }
            }
            return sum
        }
        return paths.reduce(0) { $0 + size(URL(fileURLWithPath: $1)) }
    }
}

/// A Basket window: a square (targets, drop area, or thumbnail), the expanded grid or list, and the conversion
/// card.
struct PocketView: View {
    let id: UUID
    @ObservedObject private var store = PocketStore.shared
    @ObservedObject private var controller = PocketController.shared
    @AppStorage(Pref.pocketList) private var list = false
    @State private var hot: String?
    @State private var targeted = false
    @State private var selection: Set<String> = []

    private var paths: [String] { store[id]?.paths ?? [] }
    private var urls: [URL] { paths.map { URL(fileURLWithPath: $0) } }
    private var chosen: [String] { paths.filter(selection.contains) }
    /// Selected items, or all items if there is no selection.
    private var targets: [URL] { (chosen.isEmpty ? paths : chosen).map { URL(fileURLWithPath: $0) } }

    var body: some View {
        Group {
            switch controller.mode(of: id) {
            case .convert(let conversion): ConvertCard(id: id, conversion: conversion, stored: paths)
            case .expanded where !paths.isEmpty: expanded
            default:
                if !paths.isEmpty { stack }
                else if controller.offering.contains(id) { zones }
                else { empty }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(targeted ? 0.6 : 0.1)))
        .foregroundStyle(.white)
        .onHover { PocketController.shared.hover(id, $0) }
        // A file dropped outside the three targets (or in the grid) enters the Basket.
        .onDrop(of: TrayDrop.shelfTypes, isTargeted: $targeted) { providers in
            receive(providers)
            return true
        }
    }

    // MARK: Empty

    private var zones: some View {
        VStack(spacing: 8) {
            zone("tray", String(localized: "Keep"), symbol: "tray.and.arrow.down") { receive($0) }
            zone("airdrop", "AirDrop", symbol: "airplayaudio") { receive($0) { TrayStore.shared.airDrop($0) } }
            zone("convert", String(localized: "Convert"), symbol: "arrow.triangle.2.circlepath") { receiveForConversion($0) }
        }
    }

    private func zone(_ zone: String, _ title: String, symbol: String, drop: @escaping ([NSItemProvider]) -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 17)).frame(width: 24)
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(hot == zone ? 0.24 : 0.08), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .scaleEffect(hot == zone ? 1.03 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hot)
        .onDrop(of: TrayDrop.shelfTypes, isTargeted: Binding(get: { hot == zone }, set: { hot = $0 ? zone : (hot == zone ? nil : hot) })) { providers in
            drop(providers)
            return true
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            compactHeader
            VStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down").font(.system(size: 26))
                Text("Drop files here").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.55))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(targeted ? 0.6 : 0.22), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])))
            .padding(.horizontal, 12).padding(.bottom, 4)
        }
    }

    // MARK: Square

    private var compactHeader: some View {
        HStack(spacing: 0) {
            circle("xmark", String(localized: "Close the Basket (the files outside stay where they are)")) { store.close(id) }
            ZStack {
                WindowDragHandle()
                Capsule().fill(Color(red: 0.65, green: 0.52, blue: 0.25)).frame(width: 36, height: 5).allowsHitTesting(false)
            }
            // Nothing to minimize when empty.
            circle("chevron.down", String(localized: "Minimize")) { store.setMinimized(true, id) }
                .disabled(paths.isEmpty).opacity(paths.isEmpty ? 0.35 : 1)
        }
        .frame(height: 32)
    }

    private var stack: some View {
        VStack(spacing: 6) {
            compactHeader
            ZStack {
                ForEach(Array(paths.prefix(3).enumerated().reversed()), id: \.element) { i, path in
                    PocketThumb(path: path, side: 82, bordered: true)
                        .rotationEffect(.degrees(Double(i) * (i.isMultiple(of: 2) ? -7 : 7)))
                }
                DragAllHandle(urls: urls, click: { expand() }, menu: { menu() })
                    .help("Drag to take them all; click to view")
                    .accessibilityLabel(PocketText.label(for: paths))
            }
            .frame(maxHeight: .infinity)
            Button(action: expand) {
                HStack(spacing: 4) {
                    Text(PocketText.label(for: paths))
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 14).frame(height: 28)
                .background(Color(red: 0.65, green: 0.52, blue: 0.25).opacity(0.3), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 2)
        }
    }

    private func expand() { controller.setMode(.expanded, id) }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(MenuAction(String(localized: "View Items")) { expand() })
        menu.addItem(MenuAction(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        menu.addItem(.separator())
        menu.addItem(MenuAction(String(localized: "To the Shelf")) { keep(urls) })
        menu.addItem(MenuAction("AirDrop") { TrayStore.shared.airDrop(urls) })
        menu.addItem(MenuAction(String(localized: "Convert…")) { controller.offerConversion(urls, in: id) })
        menu.addItem(.separator())
        menu.addItem(MenuAction(String(localized: "Minimize")) { store.setMinimized(true, id) })
        return menu
    }

    // MARK: Expanded

    private var expanded: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                circle("chevron.left", String(localized: "Collapse")) { controller.setMode(.compact, id) }
                ZStack(alignment: .leading) {
                    WindowDragHandle()
                    PocketSummary(paths: paths, title: chosen.isEmpty ? PocketText.items(paths.count) : String(localized: "\(chosen.count) of \(paths.count)"))
                        .allowsHitTesting(false)
                }
                circle("square.grid.2x2.fill", String(localized: "Grid"), on: !list) { list = false }
                circle("list.bullet", String(localized: "List"), on: list) { list = true }
                circle("chevron.down", String(localized: "Minimize")) { store.setMinimized(true, id) }
            }
            .frame(height: 32)
            ScrollView {
                if list {
                    LazyVStack(spacing: 2) { ForEach(paths, id: \.self) { tile($0) } }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 8) {
                        ForEach(paths, id: \.self) { tile($0) }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            HStack {
                HStack(spacing: 2) {
                    tool(chosen.count == paths.count ? "checkmark.circle.fill" : "checkmark.circle",
                         chosen.count == paths.count ? String(localized: "Clear Selection") : String(localized: "Select All")) {
                        selection = chosen.count == paths.count ? [] : Set(paths)
                    }
                    tool("trash", String(localized: "Remove the selected from the Basket")) { store.remove(chosen, from: id) }
                        .disabled(chosen.isEmpty).opacity(chosen.isEmpty ? 0.35 : 1)
                }
                .padding(.horizontal, 4).background(.white.opacity(0.08), in: Capsule())
                Spacer()
                HStack(spacing: 2) {
                    ZStack {
                        Image(systemName: "square.stack.3d.up.fill").font(.system(size: 12))
                        DragAllHandle(urls: targets)
                    }
                    .frame(width: 30, height: 28)
                    .help(chosen.isEmpty ? String(localized: "Drag from here to take them all")
                        : String(localized: "Drag from here to take the selected ones"))
                    tool("tray.and.arrow.down", String(localized: "To the Shelf")) { keep(targets) }
                    tool("airplayaudio", "AirDrop") { TrayStore.shared.airDrop(targets) }
                    tool("arrow.triangle.2.circlepath", String(localized: "Convert")) { controller.offerConversion(targets, in: id) }
                }
                .padding(.horizontal, 4).background(.white.opacity(0.08), in: Capsule())
            }
        }
        .onChange(of: paths) { selection.formIntersection($1) }
    }

    private func tile(_ path: String) -> some View {
        PocketTile(path: path, row: list, selected: selection.contains(path),
                   toggle: { if selection.remove(path) == nil { selection.insert(path) } },
                   remove: { store.remove([path], from: id) })
    }

    private func tool(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 30, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func circle(_ symbol: String, _ label: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        PocketCircle(symbol: symbol, label: label, on: on, action: action)
    }

    // MARK: Dropping

    /// Items from the same drag arrive one at a time: `then` runs once with all of them.
    private func receive(_ providers: [NSItemProvider], then: @escaping @MainActor ([URL]) -> Void = { _ in }) {
        let batch = Batch()
        PocketController.shared.expect(id)
        TrayDrop.receive(providers, into: PocketStore.shared.folder(of: id)) { url, _ in
            PocketController.shared.add([url], to: id)
            PocketController.shared.received(id)
            batch.add(url, then: then)
        }
    }

    /// Items dropped on "Convert" go to the card rather than into the Basket; the Basket receives the result.
    private func receiveForConversion(_ providers: [NSItemProvider]) {
        let batch = Batch()
        PocketController.shared.expect(id)
        TrayDrop.receive(providers, into: PocketStore.shared.folder(of: id)) { url, _ in
            guard let file = PocketStore.shared.keep(url, in: id) else { return }
            batch.add(file) {
                PocketController.shared.received(id)
                PocketController.shared.offerConversion($0, in: id)
            }
        }
    }

    @MainActor private final class Batch {
        private var urls: [URL] = []
        private var work: DispatchWorkItem?
        func add(_ url: URL, then: @escaping @MainActor ([URL]) -> Void) {
            urls.append(url)
            work?.cancel()
            let w = DispatchWorkItem { MainActor.assumeIsolated { then(self.urls) } }
            work = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
        }
    }

    /// Copies to the Shelf and removes only fully copied items from the Basket.
    private func keep(_ urls: [URL]) {
        TrayStore.shared.add(urls) { n in
            guard n == urls.count else { return }
            PocketStore.shared.remove(urls.map(\.path), from: id)
            NotificationCenter.default.post(name: .beiralShowTray, object: nil)
        }
    }
}

// MARK: - Conversion card

private struct ConvertCard: View {
    let id: UUID
    let conversion: PocketConversion
    /// Items already in the Basket, excluding files awaiting a format.
    let stored: [String]

    private var urls: [URL] { conversion.paths.map { URL(fileURLWithPath: $0) } }
    private var controller: PocketController { .shared }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                PocketCircle(symbol: "chevron.left", label: String(localized: "Back and keep in the Basket")) { controller.leaveConversion(id, keep: true) }
                    .disabled(conversion.working)
                ZStack(alignment: .leading) {
                    WindowDragHandle()
                    PocketSummary(paths: stored, title: PocketText.items(stored.count)).allowsHitTesting(false)
                }
                // A long video need not stay in front: the card returns when conversion finishes.
                if conversion.working || !stored.isEmpty {
                    PocketCircle(symbol: "chevron.down", label: String(localized: "Hide")) { PocketStore.shared.setMinimized(true, id) }
                }
            }
            .frame(height: 32)
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    if let first = conversion.paths.first { PocketThumb(path: first, side: 44) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(urls.count == 1 ? urls[0].lastPathComponent : PocketText.label(for: conversion.paths))
                            .font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        if let error = conversion.error {
                            Text(error).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2).help(error)
                        } else {
                            PocketSize(paths: conversion.paths)
                        }
                    }
                    Spacer(minLength: 8)
                    if !conversion.working {
                        if FileConverter.canMerge(urls) {
                            PocketCircle(symbol: "doc.on.doc", label: String(localized: "Merge into one PDF")) {
                                controller.convert(id) { ConversionCenter.shared.merge(urls, finished: $0) }
                            }
                        }
                        PocketCircle(symbol: "doc.zipper", label: String(localized: "Compress to ZIP")) {
                            controller.convert(id) { ConversionCenter.shared.compress(urls, finished: $0) }
                        }
                        PocketCircle(symbol: "xmark", label: String(localized: "Cancel (the originals stay where they are)")) {
                            controller.leaveConversion(id, keep: false)
                        }
                    }
                }
                if conversion.working {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Converting…").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 60)
                } else {
                    let choices = FileConverter.choices(for: urls, quality: .saved)
                    HStack(spacing: 8) {
                        ForEach(choices) { FormatButton(id: id, urls: urls, choice: $0) }
                        if choices.isEmpty {
                            Text("No format in common. You can compress to ZIP with the button above.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 60)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct FormatButton: View {
    let id: UUID
    let urls: [URL]
    let choice: FileConverter.External
    @State private var hovering = false

    private var name: String { choice.target.rawValue.uppercased() }
    private var symbol: String {
        switch choice.target {
        case .png, .jpeg, .heic, .tiff: "photo"
        case .webp: "photo.on.rectangle"
        case .gif: "photo.stack"
        case .pdf: "doc.richtext"
        case .mp4, .mov: "film"
        case .m4a, .wav: "waveform"
        case .docx, .rtf, .txt: "doc.text"
        }
    }

    var body: some View {
        Button {
            PocketController.shared.convert(id) { ConversionCenter.shared.convert(urls, to: choice.target, finished: $0) }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 16))
                Text(name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(hovering ? 0.18 : 0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(choice.missing != nil)
        .opacity(choice.missing == nil ? 1 : 0.35)
        .onHover { hovering = $0 }
        .help(choice.missing.map { "\(name): \($0)" } ?? "Convert to \(name)")
        .accessibilityLabel("Convert to \(name)")
    }
}

// MARK: - Components

/// Count and size at the top of the Basket.
private struct PocketSummary: View {
    let paths: [String]
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 13, weight: .bold))
            PocketSize(paths: paths)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PocketSize: View {
    let paths: [String]
    @State private var bytes: Int64?

    var body: some View {
        Text(bytes.map(PocketText.size) ?? " ")
            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            .task(id: paths) {
                let paths = paths
                let sum = Task.detached { PocketText.bytes(of: paths) }
                let total = await withTaskCancellationHandler { await sum.value } onCancel: { sum.cancel() }
                if !Task.isCancelled { bytes = total }
            }
    }
}

private struct PocketCircle: View {
    let symbol: String
    let label: String
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                .frame(width: 30, height: 30).background(.white.opacity(on ? 0.3 : 0.12), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

private struct PocketThumb: View {
    let path: String
    let side: CGFloat
    var bordered = false
    @State private var icon: NSImage?

    var body: some View {
        Image(nsImage: icon ?? NSWorkspace.shared.icon(forFile: path))
            .resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: side / 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: side / 8, style: .continuous)
                .strokeBorder(.white.opacity(bordered && icon != nil ? 0.9 : 0), lineWidth: 2))
            .frame(width: side, height: side)
            .task(id: path) {
                if let img = await Thumbnail.load(at: URL(fileURLWithPath: path)) { icon = img }
            }
    }
}

/// An item in the grid or list.
private struct PocketTile: View {
    let path: String
    let row: Bool
    let selected: Bool
    let toggle: () -> Void
    let remove: () -> Void
    @State private var hovering = false
    private var url: URL { URL(fileURLWithPath: path) }

    var body: some View {
        Group {
            if row {
                HStack(spacing: 8) {
                    PocketThumb(path: path, side: 26)
                    Text(url.lastPathComponent).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    PocketSize(paths: [path])
                }
                .padding(.horizontal, 8).frame(height: 34)
            } else {
                VStack(spacing: 4) {
                    PocketThumb(path: path, side: 44)
                    Text(url.lastPathComponent).font(.system(size: 11)).lineLimit(2).truncationMode(.middle)
                        .multilineTextAlignment(.center).frame(height: 28, alignment: .top)
                }
                .padding(.vertical, 5).frame(maxWidth: .infinity)
            }
        }
        .background(selected ? Color.accentColor.opacity(0.5) : .white.opacity(hovering ? 0.12 : 0),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: toggle)
        .onDrag {
            PocketController.draggingFromPocket = true
            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
        }
        .help(url.lastPathComponent)
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button("Remove from Basket", action: remove)
        }
    }
}

/// Drag the window by its header (the rest of the Basket drags files).
private struct WindowDragHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

/// Drags multiple files at once (SwiftUI's `onDrag` carries only one); optional click and right-click actions.
private struct DragAllHandle: NSViewRepresentable {
    let urls: [URL]
    var click: (@MainActor () -> Void)?
    var menu: (@MainActor () -> NSMenu)?
    final class Handle: NSView, NSDraggingSource {
        var urls: [URL] = []
        var click: (@MainActor () -> Void)?
        var makeMenu: (@MainActor () -> NSMenu)?
        private var dragged = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { dragged = false }
        override func mouseUp(with event: NSEvent) { if !dragged { click?() } }
        override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
        override func mouseDragged(with event: NSEvent) {
            guard !urls.isEmpty, !dragged else { return }
            dragged = true
            let at = convert(event.locationInWindow, from: nil)
            let items = urls.enumerated().map { i, url in
                let item = NSDraggingItem(pasteboardWriter: DragFormat.saved.writer(for: .file(url)))
                let offset = CGFloat(min(i, 4)) * 4
                item.setDraggingFrame(NSRect(x: at.x - 16 + offset, y: at.y - 16 - offset, width: 32, height: 32),
                                      contents: NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            PocketController.draggingFromPocket = true
            beginDraggingSession(with: items, event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            [.copy, .move, .link, .generic]
        }
        func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
            PocketController.dragEnded()
            PocketController.shared.mouseReleased(afterDrag: true)
        }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.urls = urls
        view.click = click
        view.makeMenu = menu
    }
}

/// A menu item that runs a block.
final class MenuAction: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(pick), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func pick() { MainActor.assumeIsolated { run() } }
}
