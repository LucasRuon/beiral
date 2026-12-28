import Foundation

/// The image and video edits that quitting would lose.
@MainActor
struct UnsavedWork {
    var images: [ObjectIdentifier: EditorDocument.Contents] = [:]
    var videos: [ObjectIdentifier: VideoEditorModel.Pending] = [:]

    static var current: UnsavedWork {
        UnsavedWork(images: EditorWindowController.unsaved, videos: VideoEditorWindowController.pending)
    }

    var isEmpty: Bool { images.isEmpty && videos.isEmpty }

    /// Nothing here was edited after `accepted`. Work saved, exported or closed since then is no longer at risk.
    func isCovered(by accepted: UnsavedWork) -> Bool {
        images.allSatisfy { accepted.images[$0.key] == $0.value } && videos.allSatisfy { id, now in
            guard let then = accepted.videos[id] else { return false }
            return now.edit == then.edit && (now.exporting == nil || now.exporting == then.exporting)
        }
    }
}
