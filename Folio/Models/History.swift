import Foundation

/// What the undo history needs to know about an edit made in the editor.
struct TextEdit: Equatable, Sendable {
    /// Selection before the edit. Undoing puts it back.
    var selection: NSRange?
    /// Whether it was a single keystroke.
    var isTyping = false
    /// Whether it follows the previous keystroke, so both are undone together.
    var continuesTyping = false
}

/// What was on screen when something was done, so undoing it can go back there.
struct LibraryPlace: Equatable {
    var sidebar: SidebarItem?
    var search: String
    var selection: Set<String>
}

/// One entry of the undo or redo history.
struct HistoryStep {
    var change: LibraryChange
    /// Shown in the Edit menu, after "Undo" or "Redo".
    var name: String
    var noteIDs: Set<String>
    var place: LibraryPlace
    /// Selection of the editor to bring back, for changes of text.
    var selection: NSRange?
}

/// Tells the editor which part of a note an undo or redo just changed.
struct RestoredEdit: Equatable {
    let id = UUID()
    let noteID: String
    let selection: NSRange
    let changed: NSRange
}
