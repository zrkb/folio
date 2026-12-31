import Foundation
import Testing
@testable import Folio

@MainActor
struct UndoTests {
    private let library: TemporaryLibrary
    private let model: LibraryModel
    private let undoManager = UndoManager()

    init() throws {
        library = try TemporaryLibrary()
        let defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        model = try LibraryModel(location: library.location, defaults: defaults)
        // The app also groups what happens during one event. Here every step is on its own.
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    private func addNote(_ title: String, body: String = "text") throws -> String {
        model.createNote()
        model.updateContent(title: title, body: body)
        model.saveNow()
        return try #require(model.currentNote?.id)
    }

    private func startHistory() { undoManager.removeAllActions() }

    private func stored(_ id: String) throws -> Note? { try library.database().note(id: id) }

    private func type(_ text: String, continues: Bool = false) {
        guard let note = model.currentNote else { return }
        let edit = TextEdit(isTyping: true, continuesTyping: continues)
        model.updateContent(title: note.title, body: note.body + text, edit: edit)
    }

    @Test func undoBringsANoteBackFromTheTrash() throws {
        let ids = try ["A", "B", "C"].map { try addNote($0) }
        startHistory()
        model.selectedNoteIDs = [ids[1]]
        model.moveToTrash([ids[1]])
        #expect(model.currentNote?.id == ids[0])
        #expect(undoManager.undoActionName == "Move to Trash")

        undoManager.undo()
        #expect(model.currentNote?.id == ids[1], "The note is open again")
        #expect(model.counts.trash == 0 && model.notes.count == 3)
        #expect(undoManager.redoActionName == "Move to Trash")

        undoManager.redo()
        #expect(model.counts.trash == 1)
        #expect(model.currentNote?.id == ids[0])
        undoManager.undo()
        #expect(model.currentNote?.id == ids[1])
        #expect(!undoManager.canUndo)
    }

    @Test func undoFollowsTheOrderOfEverythingDone() throws {
        let first = try addNote("A"), second = try addNote("B")
        startHistory()
        model.selectedNoteIDs = [first]
        type("1")
        type("2", continues: true)
        model.setPinned(true, ids: [second])
        type("3", continues: true)
        model.selectedNoteIDs = [second]
        type("4")
        model.moveToTrash([first])

        undoManager.undo()
        #expect(model.counts.trash == 0)
        undoManager.undo()
        #expect(model.currentNote?.id == second && model.currentNote?.body == "text")
        undoManager.undo()
        #expect(model.currentNote?.id == first, "Undoing text goes back to its note")
        #expect(model.currentNote?.body == "text12")
        undoManager.undo()
        #expect(model.counts.pinned == 0)
        undoManager.undo()
        #expect(try stored(first)?.body == "text", "Joined keystrokes go together")
        #expect(!undoManager.canUndo)

        while undoManager.canRedo { undoManager.redo() }
        #expect(try stored(first)?.body == "text123")
        #expect(try stored(first)?.trashedAt != nil)
        #expect(try stored(second)?.body == "text4")
        #expect(try stored(second)?.isPinned == true)
    }

    @Test func undoingTextRestoresTheDateAndTheSelection() throws {
        let id = try addNote("A", body: "one two")
        let date = try #require(try stored(id)?.updatedAt)
        startHistory()
        let selection = NSRange(location: 6, length: 3)
        model.updateContent(title: "A", body: "one **two**", edit: TextEdit(selection: selection))
        undoManager.undo()
        #expect(try stored(id)?.updatedAt == date, "The note goes back to its place in the list")
        #expect(model.restoredEdit?.selection == selection)
        undoManager.redo()
        #expect(model.currentNote?.body == "one **two**")
        #expect(model.restoredEdit?.changed == NSRange(location: 6, length: 7))
        type("!")
        #expect(model.restoredEdit == nil)
    }

    @Test func undoReturnsToWhereItHappened() throws {
        model.createNotebook(named: "Home")
        let notebook = try #require(model.notebooks.first?.id)
        let id = try addNote("A")
        startHistory()
        model.move([id], toNotebook: nil)
        model.sidebarSelection = .trash
        model.searchText = "nothing"
        undoManager.undo()
        #expect(model.sidebarSelection == .notebook(notebook) && model.searchText.isEmpty)
        #expect(model.currentNote?.id == id)
        #expect(try stored(id)?.notebookID == notebook)
    }

    @Test func deletedNotesComeBackComplete() throws {
        let ids = try ["A", "B"].map { try addNote($0, body: "- [ ] x #tag") }
        model.moveToTrash(Set(ids))
        startHistory()
        let before = try ids.map { try stored($0) }
        model.deletePermanently([ids[0]])
        model.emptyTrash()
        #expect(model.counts.trash == 0 && model.isLibraryEmpty)
        undoManager.undo()
        undoManager.undo()
        #expect(try ids.map { try stored($0) } == before)
        #expect(model.counts.trash == 2)
    }

    @Test func onlyTrashedNotesCanBeDeleted() throws {
        let id = try addNote("A")
        startHistory()
        model.deletePermanently([id])
        #expect(try stored(id) != nil)
        #expect(!undoManager.canUndo)
    }

    @Test func notebooksCanBeUndone() throws {
        model.createNotebook(named: "Home")
        let notebook = try #require(model.notebooks.first?.id)
        let id = try addNote("A")
        startHistory()
        model.renameNotebook(notebook, to: "Work")
        model.deleteNotebook(notebook)
        #expect(model.notebooks.isEmpty && model.sidebarSelection == .allNotes)
        undoManager.undo()
        #expect(model.notebooks.map(\.name) == ["Work"] && model.notebooks.first?.noteCount == 1)
        #expect(model.sidebarSelection == .notebook(notebook))
        #expect(try stored(id)?.notebookID == notebook)
        undoManager.undo()
        #expect(model.notebooks.map(\.name) == ["Home"])
        model.createNotebook(named: "Other")
        undoManager.undo()
        #expect(model.notebooks.map(\.name) == ["Home"])
        #expect(model.sidebarSelection == .notebook(notebook))
    }

    @Test func undoRemovesANewNote() throws {
        let first = try addNote("A")
        startHistory()
        model.createNote()
        let new = try #require(model.currentNote?.id)
        type("hello")
        undoManager.undo()
        #expect(model.currentNote?.id == new && model.currentNote?.body == "")
        undoManager.undo()
        #expect(model.currentNote?.id == first && model.notes.count == 1)
        undoManager.redo()
        undoManager.redo()
        #expect(model.currentNote?.id == new && model.currentNote?.body == "hello")
        #expect(try stored(new)?.body == "hello")
    }

    @Test func aDiscardedNoteLeavesNoSteps() throws {
        let first = try addNote("A")
        startHistory()
        model.setPinned(true, ids: [first])
        model.createNote()
        type("x")
        undoManager.undo()
        model.selectedNoteIDs = [first]
        #expect(model.notes.map(\.id) == [first])
        #expect(!undoManager.canRedo)
        undoManager.undo()
        #expect(model.counts.pinned == 0, "The first undo already does something")
        #expect(model.errorMessage == nil)
    }

    @Test func actionsThatChangeNothingAreNotSteps() throws {
        let id = try addNote("A")
        startHistory()
        model.setPinned(false, ids: [id])
        model.move([id], toNotebook: nil)
        model.emptyTrash()
        model.updateContent(title: "A", body: "text")
        #expect(!undoManager.canUndo)
    }

    @Test func undoWaitsWhenTheNoteCannotBeSaved() throws {
        let id = try addNote("A")
        startHistory()
        model.setPinned(true, ids: [id])
        let other = try SQLiteConnection(url: library.location.database)
        try other.executeScript("CREATE TRIGGER fail BEFORE UPDATE ON notes BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        type("important")
        undoManager.undo()
        #expect(model.currentNote?.body == "textimportant", "Unsaved text is never lost")
        #expect(model.errorMessage == "disk full")
    }
}
