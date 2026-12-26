import SwiftUI
import UniformTypeIdentifiers

/// A bubble: reply target, attachments, text, reactions, and failure notice.
struct Bubble: View {
    let message: ChatMessage
    let group: Bool
    @ObservedObject private var store = MessagesStore.shared

    var body: some View {
        HStack {
            if message.fromMe { Spacer(minLength: 40) }
            VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 2) {
                if group, !message.fromMe, let s = message.sender {
                    Text(store.displayName(handle: s)).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                if let q = message.replyTo { quote(q) }
                ForEach(message.attachments) { AttachmentView(attachment: $0) }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(message.fromMe ? Color.blue : Color.white.opacity(0.16),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                if !message.reactions.isEmpty { reactions }
                if message.failed {
                    Label("Not delivered: check the Messages app", systemImage: "exclamationmark.circle.fill")
                        .font(.system(size: 9)).foregroundStyle(.red)
                }
            }
            if !message.fromMe { Spacer(minLength: 40) }
        }
    }

    private func quote(_ q: ReplyQuote) -> some View {
        let who = q.fromMe ? String(localized: "You") : q.sender.map { store.displayName(handle: $0) } ?? String(localized: "reply.noun", defaultValue: "Reply")
        return HStack(spacing: 4) {
            Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: 8))
            Text("\(who): \(q.text)").lineLimit(1)
        }
        .font(.system(size: 10)).foregroundStyle(.secondary)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
    }

    private var reactions: some View {
        HStack(spacing: 3) {
            ForEach(message.reactions) { r in
                Text(r.count > 1 ? "\(r.emoji) \(r.count)" : r.emoji)
                    .font(.system(size: 10))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(r.mine ? Color.blue.opacity(0.55) : Color.white.opacity(0.14), in: Capsule())
            }
        }
    }
}

/// Photo and video thumbnails, a play button for audio, and a label for everything else.
private struct AttachmentView: View {
    let attachment: MessageAttachment
    @ObservedObject private var playback = AudioPlayback.shared
    @State private var image: NSImage?

    /// A file actually present on disk (an old iCloud attachment may not have been downloaded).
    private var file: URL? { attachment.url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }

    var body: some View {
        content
            .contextMenu {
                if let file {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    if AppModule.tray.isOn() { Button("Keep in Shelf") { TrayStore.shared.add([file]) } }
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch attachment.kind {
        case .image where file != nil, .video where file != nil:
            Button(action: open) { preview }
                .buttonStyle(.plain)
                .task(id: file) { if let file { image = await Thumbnail.load(at: file, maxPixels: 320) } }
        case .audio:
            chip(symbol: playback.playing == file && file != nil ? "stop.fill" : "play.fill",
                 title: file == nil ? String(localized: "Audio not downloaded") : playback.failed == file ? String(localized: "Open audio") : String(localized: "Audio")) {
                guard let file else { return }
                if playback.failed == file { open() } else { playback.toggle(file) }
            }
        default:
            chip(symbol: attachment.kind.symbol, title: file == nil ? String(localized: "\(attachment.name) (not downloaded)") : attachment.name, action: open)
        }
    }

    // Fixed size: a thumbnail arriving later does not shift the conversation.
    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.1))
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: attachment.kind.symbol).font(.system(size: 18)).foregroundStyle(.secondary)
            }
            if attachment.kind == .video { Image(systemName: "play.circle.fill").font(.system(size: 24)).shadow(radius: 3) }
        }
        .frame(width: 130, height: 90)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    private func chip(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11))
                Text(title).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Open only safe file types directly; reveal other received files in Finder.
    private func open() {
        guard let file else { return }
        if attachment.kind != .file, let type = UTType(filenameExtension: file.pathExtension),
           [UTType.image, .movie, .audio, .pdf].contains(where: type.conforms(to:)) {
            NSWorkspace.shared.open(file)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}
