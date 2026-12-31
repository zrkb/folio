import Foundation

/// A change to the library that can be taken back: applying one returns the change that reverses it.
enum LibraryChange: Equatable, Sendable {
    case setContent(NoteContent)
    case setPlacements([NotePlacement])
    case insertNotes([StoredNote])
    case removeNotes(Set<String>)
    case insertNotebook(StoredNotebook)
    /// Removes the notebook. Its notes stay in the library without a notebook.
    case removeNotebook(id: String)
    case renameNotebook(id: String, name: String)
}

/// What the user writes in a note.
struct NoteContent: Equatable, Sendable {
    let id: String
    var title: String
    var body: String
    var updatedAt: Date
}

extension NoteContent {
    init(_ note: Note) {
        self.init(id: note.id, title: note.title, body: note.body, updatedAt: note.updatedAt)
    }

    /// The text as the editor shows it, in UTF-16 units.
    var document: [UInt16] { Array(MarkdownTextView.document(title: title, body: body).utf16) }
}

/// Where a note is: its notebook, the pinned notes or the trash.
struct NotePlacement: Equatable, Sendable {
    let id: String
    var notebookID: String?
    var isPinned: Bool
    var trashedAt: Date?
}

/// Everything stored about a note, enough to bring it back after it was deleted.
struct StoredNote: Equatable, Sendable {
    struct Original: Equatable, Sendable {
        var format: String
        var content: String
        var metadata: String
    }

    var note: Note
    var sourceID: String?
    var sourceUpdatedAt: Date?
    var original: Original?
}

struct StoredNotebook: Equatable, Sendable {
    let id: String
    var name: String
    var createdAt: Date
    var sourceID: String?
    var noteIDs: [String]
}
