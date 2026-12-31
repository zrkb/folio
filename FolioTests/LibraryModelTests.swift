import Foundation
import Testing
@testable import Folio

@MainActor
struct LibraryModelTests {
    private let library: TemporaryLibrary
    private let model: LibraryModel

    init() throws {
        library = try TemporaryLibrary()
        // Its own defaults, so running the tests never changes the preferences of the real app.
        let defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        model = try LibraryModel(location: library.location, defaults: defaults)
    }

    private func addNote(_ title: String, body: String = "text") throws -> String {
        model.createNote()
        model.updateContent(title: title, body: body)
        model.saveNow()
        return try #require(model.currentNote?.id)
    }

    private func updateBody(_ body: String) {
        model.updateContent(title: model.currentNote?.title ?? "", body: body)
    }

    private func storedBody(_ id: String) throws -> String? {
        try library.database().note(id: id)?.body
    }

    @Test func typingIsSavedAfterAPause() async throws {
        let id = try addNote("A")
        updateBody("changed")
        #expect(try storedBody(id) == "text")
        for _ in 0..<50 where try storedBody(id) != "changed" { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try storedBody(id) == "changed")
    }

    @Test func switchingNotesSavesFirst() throws {
        let first = try addNote("A"), second = try addNote("B")
        model.selectedNoteIDs = [first]
        updateBody("changed")
        model.selectedNoteIDs = [second]
        #expect(try storedBody(first) == "changed")
        #expect(model.currentNote?.title == "B")
    }

    @Test func failedSaveKeepsTheNoteOpen() throws {
        let first = try addNote("A"), second = try addNote("B")
        let other = try SQLiteConnection(url: library.location.database)
        try other.executeScript("CREATE TRIGGER fail BEFORE UPDATE ON notes BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        updateBody("important")
        model.selectedNoteIDs = [first]
        #expect(model.selectedNoteIDs == [second])
        #expect(model.currentNote?.body == "important")
        #expect(model.errorMessage == "disk full")

        try other.executeScript("DROP TRIGGER fail")
        model.selectedNoteIDs = [first]
        #expect(try storedBody(second) == "important")
        #expect(model.currentNote?.id == first)
    }

    @Test func dailyBackupIsMadeWhileTheAppStaysOpen() throws {
        _ = try addNote("A")
        #expect(model.latestBackup == nil)
        model.backUpIfNeeded()
        model.backUpIfNeeded()
        #expect(model.backups.snapshots().count == 1)
        #expect(model.latestBackup != nil)
    }

    @Test func untouchedNoteIsDiscarded() throws {
        let kept = try addNote("A")
        model.createNote()
        #expect(model.notes.count == 2)
        model.selectedNoteIDs = [kept]
        #expect(model.notes.map(\.id) == [kept])
        #expect(model.currentNote?.id == kept)
    }

    @Test func finishingTheLastTaskKeepsTheNoteOpen() throws {
        let id = try addNote("A", body: "- [ ] one")
        model.sidebarSelection = .openTasks
        model.selectedNoteIDs = [id]
        updateBody("- [x] one")
        model.saveNow()
        #expect(model.counts.openTasks == 0)
        #expect(model.notes.map(\.id) == [id])
        model.sidebarSelection = .allNotes
        model.sidebarSelection = .openTasks
        #expect(model.notes.isEmpty)
    }

    @Test func searchFiltersTheList() throws {
        _ = try addNote("Reunión")
        _ = try addNote("Other")
        model.searchText = "reunion"
        #expect(model.notes.map(\.title) == ["Reunión"])
        model.searchText = ""
        #expect(model.notes.count == 2)
    }

    @Test func trashingSelectsTheNextNote() throws {
        let ids = try ["A", "B", "C"].map { try addNote($0) }
        model.selectedNoteIDs = [ids[1]]
        model.moveToTrash([ids[1]])
        #expect(model.currentNote?.id == ids[0])
        model.sidebarSelection = .trash
        model.selectedNoteIDs = [ids[1]]
        model.restore([ids[1]])
        #expect(model.counts == SidebarCounts(allNotes: 3, openTasks: 0, pinned: 0, trash: 0))
    }

    @Test func importsThroughTheModel() async throws {
        let source = library.location.root.appending(path: "evernote.db")
        try EvernoteFixture.write(to: source)
        await model.importEvernoteBackup(from: source)
        guard case .finished(let report) = model.importPhase else {
            Issue.record("The import did not finish: \(model.errorMessage ?? "")")
            return
        }
        #expect(report.summary.added == 2)
        #expect(model.notebooks.map(\.name) == ["Home"])
        #expect(model.latestBackup != nil)
    }
}
