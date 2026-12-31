import Foundation
import Testing
@testable import Folio

struct NoteDatabaseTests {
    private let library: TemporaryLibrary
    private let database: NoteDatabase

    init() throws {
        library = try TemporaryLibrary()
        database = try library.database()
    }

    private func titles(_ item: SidebarItem = .allNotes, search: String = "") throws -> [String] {
        try database.summaries(in: item, search: search, sort: .title).map(\.title)
    }

    @Test func savesAndReadsBack() throws {
        let note = try database.createNote(title: "A", body: "one", notebookID: nil)
        try database.saveContent(id: note.id, title: "B", body: "- [ ] two #tag", updatedAt: .now)
        let reopened = try library.database()
        let saved = try #require(try reopened.note(id: note.id))
        #expect(saved.title == "B")
        #expect(saved.body == "- [ ] two #tag")
        #expect(try reopened.tags() == [TagNode(name: "tag", path: "tag", noteCount: 1, children: [])])
        #expect(try reopened.counts() == SidebarCounts(allNotes: 1, openTasks: 1, pinned: 0, trash: 0))
    }

    @Test func olderLibrariesGetNewPreviews() throws {
        let id = try database.createNote(title: "T", body: "| A | B |\n|---|---|", notebookID: nil).id
        let note = try database.note(id: id)
        let connection = try SQLiteConnection(url: library.location.database)
        try connection.executeScript("UPDATE notes SET snippet = '| A | B |'; PRAGMA user_version = 1;")
        let reopened = try library.database()
        let summary = try #require(try reopened.summaries(in: .allNotes, search: "", sort: .title).first)
        #expect(summary.snippet == "A · B")
        #expect(try reopened.note(id: id) == note)
    }

    @Test func searchIgnoresAccentsAndMatchesPrefixes() throws {
        let note = try database.createNote(title: "Año nuevo", body: "Reunión en Asunción", notebookID: nil)
        #expect(try titles(search: "ano") == ["Año nuevo"])
        #expect(try titles(search: "reun asunc") == ["Año nuevo"])
        #expect(try titles(search: "missing").isEmpty)
        try database.saveContent(id: note.id, title: "Año nuevo", body: "changed", updatedAt: .now)
        #expect(try titles(search: "reunion").isEmpty)
    }

    @Test(arguments: ["\"", "a\"b", "* OR", "NEAR(", "-", "título:"])
    func searchAcceptsAnyInput(_ text: String) throws {
        _ = try titles(search: text)
    }

    @Test func trashHidesNotesUntilRestored() throws {
        let note = try database.createNote(title: "A", notebookID: nil)
        let restore = try database.apply(
            .setPlacements([NotePlacement(id: note.id, notebookID: nil, isPinned: false, trashedAt: .now)]))
        #expect(try titles().isEmpty)
        #expect(try titles(.trash) == ["A"])
        try database.apply(restore)
        #expect(try titles() == ["A"])
        #expect(try titles(.trash).isEmpty)
    }

    /// Everything stored, in the order SQLite keeps it, except row numbers and the dates of the test.
    private func dump() throws -> [String] {
        let connection = try SQLiteConnection(url: library.location.database)
        return try [
            "SELECT id || name || created_at || ifnull(source_id, '-') FROM notebooks ORDER BY id",
            """
            SELECT id || ifnull(notebook_id, '-') || title || body || created_at || '/' || updated_at || is_pinned
                || ifnull(trashed_at, '-') || snippet || open_task_count || done_task_count || ifnull(cover_attachment, '-')
                || ifnull(source_id, '-') || ifnull(source_updated_at, '-') FROM notes ORDER BY id
            """,
            "SELECT note_id || tag FROM note_tags ORDER BY note_id, tag",
            "SELECT note_id || format || content || metadata FROM note_originals ORDER BY note_id",
        ].flatMap { try connection.query($0) { $0.string(0) } }
    }

    @Test func everyChangeCanBeReversedExactly() throws {
        let summary = try database.importLibrary(
            notebooks: [ImportedNotebook(sourceID: "b", name: "Home")],
            notes: ["1", "2"].map {
                ImportedNote(
                    sourceID: $0, title: "Note \($0)", body: "- [ ] reunión #tag\n![a](attachments/a.png)", notebookSourceID: "b",
                    createdAt: Date(timeIntervalSince1970: 1_400_000_000.123), updatedAt: Date(timeIntervalSince1970: 1_500_000_000.456),
                    trashedAt: $0 == "2" ? .now : nil, originalContent: "<en-note/>", originalMetadata: "{}")
            })
        #expect(summary.added == 2)
        let notebook = try #require(try database.notebooks().first?.id)
        let id = try #require(try database.summaries(in: .allNotes, search: "", sort: .title).first?.id)
        let trashed = try #require(try database.summaries(in: .trash, search: "", sort: .title).first?.id)
        let changes: [LibraryChange] = [
            .setContent(NoteContent(id: id, title: "New", body: "changed #other", updatedAt: .now)),
            .setPlacements([NotePlacement(id: id, notebookID: nil, isPinned: true, trashedAt: .now)]),
            .removeNotes([id, trashed]),
            .renameNotebook(id: notebook, name: "Work"),
            .removeNotebook(id: notebook),
            .insertNotebook(StoredNotebook(id: "new", name: "New", createdAt: .now, sourceID: nil, noteIDs: [])),
        ]
        for change in changes {
            let before = try dump()
            let inverse = try database.apply(change)
            let after = try dump()
            #expect(after != before)
            let redo = try database.apply(inverse)
            #expect(try dump() == before, "Undoing must bring everything back: \(change)")
            let undoAgain = try database.apply(redo)
            #expect(try dump() == after, "Redoing must do the same again: \(change)")
            try database.apply(undoAgain)
        }
        #expect(try titles(search: "reunion") == ["Note 1"], "The search index follows")
    }

    @Test func changesToMissingItemsFailWithoutSideEffects() throws {
        let note = try database.createNote(title: "A", notebookID: nil)
        let before = try dump()
        #expect(throws: SQLiteError.self) {
            try database.apply(.setPlacements([note.id, "missing"].map {
                NotePlacement(id: $0, notebookID: nil, isPinned: true, trashedAt: nil)
            }))
        }
        #expect(throws: SQLiteError.self) { try database.apply(.removeNotebook(id: "missing")) }
        #expect(try dump() == before)
    }

    @Test func nestedTagsFormATree() throws {
        try database.createNote(title: "A", body: "#work/meetings #Work", notebookID: nil)
        try database.createNote(title: "B", body: "#work/meetings/weekly", notebookID: nil)
        try database.createNote(title: "C", body: "#workshop", notebookID: nil)
        let tags = try database.tags()
        #expect(tags.map(\.path) == ["Work", "workshop"])
        #expect(tags[0].noteCount == 2)
        #expect(tags[0].children.map(\.path) == ["Work/meetings"])
        #expect(tags[0].children[0].children.map(\.path) == ["Work/meetings/weekly"])
        #expect(try titles(.tag("Work")) == ["A", "B"])
        #expect(try titles(.tag("Work/meetings/weekly")) == ["B"])
    }

    @Test func pinnedNotesHaveTheirOwnList() throws {
        try database.createNote(title: "Old", notebookID: nil, isPinned: true)
        try database.createNote(title: "New", notebookID: nil)
        #expect(try titles(.pinned) == ["Old"])
    }

    private func createNotebook(_ name: String) throws -> String {
        let id = NoteDatabase.makeID()
        try database.apply(
            .insertNotebook(StoredNotebook(id: id, name: name, createdAt: .now, sourceID: nil, noteIDs: [])))
        return id
    }

    @Test func deletingNotebookKeepsItsNotes() throws {
        let notebook = try createNotebook("N")
        try database.createNote(title: "A", notebookID: notebook)
        #expect(try titles(.notebook(notebook)) == ["A"])
        try database.apply(.removeNotebook(id: notebook))
        #expect(try titles() == ["A"])
    }

    @Test func snapshotIsACompleteCopy() throws {
        try database.createNote(title: "A", body: "text", notebookID: nil)
        let backups = BackupManager(folder: library.location.backups)
        try backups.createDailySnapshotIfNeeded(of: database)
        try backups.createDailySnapshotIfNeeded(of: database)
        #expect(backups.snapshots().count == 1)
        let copy = try NoteDatabase(url: try #require(backups.snapshots().first))
        #expect(try copy.summaries(in: .allNotes, search: "text", sort: .title).map(\.title) == ["A"])
    }

    @Test func oldSnapshotsAreRemoved() throws {
        let backups = BackupManager(folder: library.location.backups)
        for day in 0..<(BackupManager.retainedCount + 3) {
            try backups.createSnapshot(of: database, now: Date(timeIntervalSince1970: Double(day) * 86_400))
        }
        #expect(backups.snapshots().count == BackupManager.retainedCount)
        #expect(backups.snapshots().last?.lastPathComponent.contains("1970-01-0") == true)
    }

    @Test func exportsMarkdownFiles() throws {
        let notebook = try createNotebook("Home/Work")
        let image = try library.attachments.save(Data([1, 2, 3]), fileExtension: "png")
        for _ in 0..<2 {
            try database.createNote(title: "A: b", body: "![x](attachments/\(image))", notebookID: notebook)
        }
        let destination = library.location.root.appending(path: "export")
        try MarkdownExporter(attachments: library.attachments)
            .export(notes: database.allNotes(), notebooks: database.notebooks(), to: destination)
        let first = try String(contentsOf: destination.appending(path: "Home-Work/A- b.md"), encoding: .utf8)
        #expect(first.contains("title: \"A: b\""))
        #expect(first.contains("![x](../attachments/\(image))"))
        #expect(FileManager.default.fileExists(atPath: destination.appending(path: "Home-Work/A- b 2.md").path))
        #expect(try Data(contentsOf: destination.appending(path: "attachments/\(image)")) == Data([1, 2, 3]))
    }
}
