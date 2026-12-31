import Foundation

/// A note read from another app, ready to be inserted.
struct ImportedNote: Sendable {
    var sourceID: String
    var title: String
    var body: String
    var notebookSourceID: String?
    var createdAt: Date
    var updatedAt: Date
    var trashedAt: Date?
    var originalContent: String
    var originalMetadata: String
}

struct ImportedNotebook: Sendable {
    var sourceID: String
    var name: String
}

struct ImportSummary: Equatable, Sendable {
    var added = 0
    var updated = 0
    var skipped = 0
}

/// All reads and writes to `library.sqlite`.
final class NoteDatabase {
    private let connection: SQLiteConnection
    private static let schemaVersion = 2

    init(url: URL) throws {
        connection = try SQLiteConnection(url: url)
        try connection.executeScript("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON;")
        try migrate()
    }

    private func migrate() throws {
        let version = try connection.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version <= Self.schemaVersion else {
            throw SQLiteError(message: "This library was created by a newer version of Folio.")
        }
        if version < 1 { try createTables() }
        if version < 2 { try refreshTableSnippets() }
    }

    /// Previews of notes with tables used to show their pipes and dashes.
    private func refreshTableSnippets() throws {
        try connection.transaction {
            let notes = try connection.query("SELECT id, body FROM notes WHERE body LIKE '%|%'") { ($0.string(0), $0.string(1)) }
            for (id, body) in notes {
                try connection.execute("UPDATE notes SET snippet = ? WHERE id = ?", [NoteDigest(body: body).snippet, id])
            }
            try connection.executeScript("PRAGMA user_version = 2;")
        }
    }

    private func createTables() throws {
        try connection.transaction {
            try connection.executeScript("""
                CREATE TABLE notebooks (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    source_id TEXT UNIQUE
                );
                CREATE TABLE notes (
                    pk INTEGER PRIMARY KEY,
                    id TEXT NOT NULL UNIQUE,
                    notebook_id TEXT REFERENCES notebooks(id) ON DELETE SET NULL,
                    title TEXT NOT NULL,
                    body TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    is_pinned INTEGER NOT NULL DEFAULT 0,
                    trashed_at REAL,
                    snippet TEXT NOT NULL DEFAULT '',
                    open_task_count INTEGER NOT NULL DEFAULT 0,
                    done_task_count INTEGER NOT NULL DEFAULT 0,
                    cover_attachment TEXT,
                    source_id TEXT UNIQUE,
                    source_updated_at REAL
                );
                CREATE INDEX notes_by_notebook ON notes(notebook_id);
                CREATE TABLE note_tags (
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    tag TEXT NOT NULL COLLATE NOCASE,
                    PRIMARY KEY (note_id, tag)
                ) WITHOUT ROWID;
                CREATE INDEX note_tags_by_tag ON note_tags(tag);
                CREATE TABLE note_originals (
                    note_id TEXT PRIMARY KEY NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    format TEXT NOT NULL,
                    content TEXT NOT NULL,
                    metadata TEXT NOT NULL
                );
                CREATE VIRTUAL TABLE notes_search USING fts5(
                    title, body, content='notes', content_rowid='pk',
                    tokenize='unicode61 remove_diacritics 2'
                );
                CREATE TRIGGER notes_search_insert AFTER INSERT ON notes BEGIN
                    INSERT INTO notes_search(rowid, title, body) VALUES (new.pk, new.title, new.body);
                END;
                CREATE TRIGGER notes_search_delete AFTER DELETE ON notes BEGIN
                    INSERT INTO notes_search(notes_search, rowid, title, body)
                    VALUES ('delete', old.pk, old.title, old.body);
                END;
                CREATE TRIGGER notes_search_update AFTER UPDATE OF title, body ON notes BEGIN
                    INSERT INTO notes_search(notes_search, rowid, title, body)
                    VALUES ('delete', old.pk, old.title, old.body);
                    INSERT INTO notes_search(rowid, title, body) VALUES (new.pk, new.title, new.body);
                END;
                PRAGMA user_version = 1;
                """)
        }
    }

    // MARK: Notebooks and tags

    func notebooks() throws -> [Notebook] {
        try connection.query("""
            SELECT notebooks.id, notebooks.name, COUNT(notes.pk)
            FROM notebooks
            LEFT JOIN notes ON notes.notebook_id = notebooks.id AND notes.trashed_at IS NULL
            GROUP BY notebooks.id
            """) { Notebook(id: $0.string(0), name: $0.string(1), noteCount: $0.int(2)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func tags() throws -> [TagNode] {
        let pairs = try connection.query("""
            SELECT note_tags.tag, note_tags.note_id FROM note_tags
            JOIN notes ON notes.id = note_tags.note_id AND notes.trashed_at IS NULL
            ORDER BY note_tags.tag, note_tags.note_id
            """) { (tag: $0.string(0), noteID: $0.string(1)) }
        return TagNode.tree(from: Dictionary(grouping: pairs, by: \.tag).mapValues { Set($0.map(\.noteID)) })
    }

    func counts() throws -> SidebarCounts {
        try connection.query("""
            SELECT COUNT(*) FILTER (WHERE trashed_at IS NULL),
                   COUNT(*) FILTER (WHERE trashed_at IS NULL AND open_task_count > 0),
                   COUNT(*) FILTER (WHERE trashed_at IS NULL AND is_pinned),
                   COUNT(*) FILTER (WHERE trashed_at IS NOT NULL)
            FROM notes
            """) { SidebarCounts(allNotes: $0.int(0), openTasks: $0.int(1), pinned: $0.int(2), trash: $0.int(3)) }
            .first ?? SidebarCounts()
    }

    // MARK: Reading notes

    /// - Parameter keptNoteID: Note that stays in the list even if it stopped matching the filter,
    ///   so finishing the last task does not remove the note being edited.
    func summaries(
        in item: SidebarItem,
        search: String,
        sort: NoteSortOrder,
        keeping keptNoteID: String? = nil
    ) throws -> [NoteSummary] {
        var filter: String
        var bindings: [any SQLiteBindable] = []
        switch item {
        case .allNotes:
            filter = "notes.trashed_at IS NULL"
        case .openTasks:
            filter = "notes.trashed_at IS NULL AND notes.open_task_count > 0"
        case .pinned:
            filter = "notes.trashed_at IS NULL AND notes.is_pinned"
        case .trash:
            filter = "notes.trashed_at IS NOT NULL"
        case .notebook(let id):
            filter = "notes.trashed_at IS NULL AND notes.notebook_id = ?"
            bindings.append(id)
        case .tag(let tag):
            // Includes nested tags. "0" is the character after "/", so this is every tag that starts with "tag/".
            filter = """
                notes.trashed_at IS NULL AND notes.id IN (
                    SELECT note_id FROM note_tags WHERE tag = ? OR (tag > ? AND tag < ?))
                """
            bindings += [tag, tag + "/", tag + "0"]
        }

        var source = "notes"
        var order = switch sort {
        case .updated: "notes.is_pinned DESC, notes.updated_at DESC"
        case .created: "notes.is_pinned DESC, notes.created_at DESC"
        case .title: "notes.is_pinned DESC, notes.title COLLATE NOCASE, notes.updated_at DESC"
        }
        if let match = Self.matchExpression(for: search) {
            source = "notes_search JOIN notes ON notes.pk = notes_search.rowid"
            filter = "(\(filter)) AND notes_search MATCH ?"
            bindings.append(match)
            order = "bm25(notes_search, 8.0, 1.0)"
        } else if let keptNoteID {
            filter = "(\(filter)) OR notes.id = ?"
            bindings.append(keptNoteID)
        }

        return try connection.query("""
            SELECT notes.id, notes.title, notes.snippet, notes.notebook_id, notes.created_at, notes.updated_at,
                   notes.is_pinned, notes.trashed_at IS NOT NULL, notes.open_task_count, notes.done_task_count,
                   notes.cover_attachment
            FROM \(source) WHERE \(filter) ORDER BY \(order)
            """, bindings) { row in
            NoteSummary(
                id: row.string(0),
                title: row.string(1),
                snippet: row.string(2),
                notebookID: row.optionalString(3),
                createdAt: row.date(4),
                updatedAt: row.date(5),
                isPinned: row.bool(6),
                isTrashed: row.bool(7),
                openTaskCount: row.int(8),
                doneTaskCount: row.int(9),
                coverAttachment: row.optionalString(10)
            )
        }
    }

    /// Turns typed text into an FTS5 query where every word must match by prefix.
    static func matchExpression(for search: String) -> String? {
        let terms = searchTerms(in: search)
        return terms.isEmpty ? nil : terms.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    static func searchTerms(in search: String) -> [String] {
        search
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    func note(id: String) throws -> Note? {
        try notes(where: "id = ?", [id]).first
    }

    func allNotes() throws -> [Note] {
        try notes(where: "trashed_at IS NULL", [])
    }

    private func notes(where condition: String, _ bindings: [any SQLiteBindable]) throws -> [Note] {
        try connection.query("""
            SELECT id, title, body, notebook_id, created_at, updated_at, is_pinned, trashed_at
            FROM notes WHERE \(condition)
            """, bindings) { row in
            Note(
                id: row.string(0),
                title: row.string(1),
                body: row.string(2),
                notebookID: row.optionalString(3),
                createdAt: row.date(4),
                updatedAt: row.date(5),
                isPinned: row.bool(6),
                trashedAt: row.isNull(7) ? nil : row.date(7)
            )
        }
    }

    // MARK: Writing notes

    @discardableResult
    func createNote(title: String = "", body: String = "", notebookID: String?, isPinned: Bool = false) throws -> Note {
        let now = Date.now
        let note = Note(
            id: Self.makeID(), title: title, body: body, notebookID: notebookID,
            createdAt: now, updatedAt: now, isPinned: isPinned, trashedAt: nil
        )
        try connection.transaction {
            try insert(note, sourceID: nil, sourceUpdatedAt: nil)
        }
        return note
    }

    func saveContent(id: String, title: String, body: String, updatedAt: Date) throws {
        try connection.transaction {
            try updateContent(id: id, title: title, body: body, updatedAt: updatedAt)
        }
    }

    /// Adds text at the end of a note. Everything before it stays exactly the same, which is how an app that has the note open
    /// can tell what was added.
    func append(_ text: String, toNote id: String) throws {
        try connection.transaction {
            guard let note = try note(id: id) else { throw Self.missingNote }
            let missingBreaks = note.body.isEmpty ? 0 : max(0, 2 - note.body.reversed().prefix { $0 == "\n" }.count)
            let body = note.body + String(repeating: "\n", count: missingBreaks) + text
            try updateContent(id: id, title: note.title, body: body, updatedAt: .now)
        }
    }

    // MARK: Reversible changes

    /// Makes a change in one transaction and returns the change that reverses it.
    @discardableResult
    func apply(_ change: LibraryChange) throws -> LibraryChange {
        try connection.transaction {
            switch change {
            case .setContent(let content):
                guard let current = try note(id: content.id) else { throw Self.missingNote }
                try updateContent(id: content.id, title: content.title, body: content.body, updatedAt: content.updatedAt)
                return .setContent(NoteContent(current))

            case .setPlacements(let placements):
                let current = try self.placements(of: Set(placements.map(\.id)))
                guard current.count == placements.count else { throw Self.missingNote }
                for placement in placements {
                    try connection.execute(
                        "UPDATE notes SET notebook_id = ?, is_pinned = ?, trashed_at = ? WHERE id = ?",
                        [placement.notebookID, placement.isPinned, placement.trashedAt, placement.id])
                }
                return .setPlacements(current)

            case .insertNotes(let notes):
                for stored in notes {
                    try insert(stored.note, sourceID: stored.sourceID, sourceUpdatedAt: stored.sourceUpdatedAt)
                    if let original = stored.original { try setOriginal(original, noteID: stored.note.id) }
                }
                return .removeNotes(Set(notes.map(\.note.id)))

            case .removeNotes(let ids):
                let stored = try ids.compactMap(storedNote)
                for id in ids { try connection.execute("DELETE FROM notes WHERE id = ?", [id]) }
                return .insertNotes(stored)

            case .insertNotebook(let notebook):
                try connection.execute(
                    "INSERT INTO notebooks (id, name, created_at, source_id) VALUES (?, ?, ?, ?)",
                    [notebook.id, notebook.name, notebook.createdAt, notebook.sourceID])
                for id in notebook.noteIDs {
                    try connection.execute("UPDATE notes SET notebook_id = ? WHERE id = ?", [notebook.id, id])
                }
                return .removeNotebook(id: notebook.id)

            case .removeNotebook(let id):
                let stored = try storedNotebook(id)
                try connection.execute("DELETE FROM notebooks WHERE id = ?", [id])
                return .insertNotebook(stored)

            case .renameNotebook(let id, let name):
                let current = try storedNotebook(id)
                try connection.execute("UPDATE notebooks SET name = ? WHERE id = ?", [name, id])
                return .renameNotebook(id: id, name: current.name)
            }
        }
    }

    private static let missingNote = SQLiteError(message: "This note no longer exists.")

    /// Where each note is now, leaving out those that no longer exist.
    func placements(of ids: Set<String>) throws -> [NotePlacement] {
        try ids.compactMap(note).map {
            NotePlacement(id: $0.id, notebookID: $0.notebookID, isPinned: $0.isPinned, trashedAt: $0.trashedAt)
        }
    }

    private func storedNote(_ id: String) throws -> StoredNote? {
        guard let note = try note(id: id) else { return nil }
        let source = try connection.query("SELECT source_id, source_updated_at FROM notes WHERE id = ?", [id]) {
            (id: $0.optionalString(0), updatedAt: $0.isNull(1) ? nil : $0.date(1))
        }.first
        let original = try connection.query("SELECT format, content, metadata FROM note_originals WHERE note_id = ?", [id]) {
            StoredNote.Original(format: $0.string(0), content: $0.string(1), metadata: $0.string(2))
        }.first
        return StoredNote(note: note, sourceID: source?.id, sourceUpdatedAt: source?.updatedAt, original: original)
    }

    private func storedNotebook(_ id: String) throws -> StoredNotebook {
        let noteIDs = try connection.query("SELECT id FROM notes WHERE notebook_id = ?", [id]) { $0.string(0) }
        let stored = try connection.query("SELECT name, created_at, source_id FROM notebooks WHERE id = ?", [id]) {
            StoredNotebook(id: id, name: $0.string(0), createdAt: $0.date(1), sourceID: $0.optionalString(2), noteIDs: noteIDs)
        }.first
        guard let stored else { throw SQLiteError(message: "This notebook no longer exists.") }
        return stored
    }

    private func setOriginal(_ original: StoredNote.Original, noteID: String) throws {
        try connection.execute(
            "INSERT OR REPLACE INTO note_originals (note_id, format, content, metadata) VALUES (?, ?, ?, ?)",
            [noteID, original.format, original.content, original.metadata])
    }

    private func insert(_ note: Note, sourceID: String?, sourceUpdatedAt: Date?) throws {
        let digest = NoteDigest(body: note.body)
        try connection.execute("""
            INSERT INTO notes (id, notebook_id, title, body, created_at, updated_at, is_pinned, trashed_at,
                               snippet, open_task_count, done_task_count, cover_attachment, source_id, source_updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                note.id, note.notebookID, note.title, note.body, note.createdAt, note.updatedAt, note.isPinned,
                note.trashedAt, digest.snippet, digest.openTaskCount, digest.doneTaskCount, digest.coverAttachment,
                sourceID, sourceUpdatedAt,
            ])
        try replaceTags(digest.tags, noteID: note.id)
    }

    private func updateContent(id: String, title: String, body: String, updatedAt: Date) throws {
        let digest = NoteDigest(body: body)
        try connection.execute("""
            UPDATE notes SET title = ?, body = ?, updated_at = ?, snippet = ?, open_task_count = ?,
                             done_task_count = ?, cover_attachment = ?
            WHERE id = ?
            """, [
                title, body, updatedAt, digest.snippet, digest.openTaskCount, digest.doneTaskCount,
                digest.coverAttachment, id,
            ])
        try replaceTags(digest.tags, noteID: id)
    }

    private func replaceTags(_ tags: [String], noteID: String) throws {
        try connection.execute("DELETE FROM note_tags WHERE note_id = ?", [noteID])
        for tag in tags {
            try connection.execute("INSERT OR IGNORE INTO note_tags (note_id, tag) VALUES (?, ?)", [noteID, tag])
        }
    }

    // MARK: Import and backup

    /// Adds notes in one transaction. Running it again adds only what is new, refreshes notes that changed at
    /// the source, and never overwrites a note edited here since it was imported.
    func importLibrary(notebooks: [ImportedNotebook], notes: [ImportedNote]) throws -> ImportSummary {
        try connection.transaction {
            var notebookIDs: [String: String] = [:]
            for notebook in notebooks {
                let existing = try connection.query(
                    "SELECT id FROM notebooks WHERE source_id = ?", [notebook.sourceID]) { $0.string(0) }.first
                if let existing {
                    notebookIDs[notebook.sourceID] = existing
                } else {
                    let id = Self.makeID()
                    try connection.execute(
                        "INSERT INTO notebooks (id, name, created_at, source_id) VALUES (?, ?, ?, ?)",
                        [id, notebook.name, Date.now, notebook.sourceID])
                    notebookIDs[notebook.sourceID] = id
                }
            }

            var summary = ImportSummary()
            for note in notes {
                let existing = try connection.query(
                    "SELECT id, updated_at, source_updated_at FROM notes WHERE source_id = ?", [note.sourceID]
                ) { (id: $0.string(0), updatedAt: $0.double(1), sourceUpdatedAt: $0.double(2)) }.first

                let id: String
                if let existing {
                    let isUntouched = existing.updatedAt == existing.sourceUpdatedAt
                    guard isUntouched, note.updatedAt.timeIntervalSince1970 > existing.sourceUpdatedAt else {
                        summary.skipped += 1
                        continue
                    }
                    id = existing.id
                    try updateContent(id: id, title: note.title, body: note.body, updatedAt: note.updatedAt)
                    try connection.execute("UPDATE notes SET source_updated_at = ? WHERE id = ?", [note.updatedAt, id])
                    summary.updated += 1
                } else {
                    id = Self.makeID()
                    let newNote = Note(
                        id: id, title: note.title, body: note.body,
                        notebookID: note.notebookSourceID.flatMap { notebookIDs[$0] },
                        createdAt: note.createdAt, updatedAt: note.updatedAt, isPinned: false,
                        trashedAt: note.trashedAt
                    )
                    try insert(newNote, sourceID: note.sourceID, sourceUpdatedAt: note.updatedAt)
                    summary.added += 1
                }
                let original = StoredNote.Original(
                    format: "enml", content: note.originalContent, metadata: note.originalMetadata)
                try setOriginal(original, noteID: id)
            }
            return summary
        }
    }

    /// Writes a compact, consistent copy of the database.
    func writeSnapshot(to url: URL) throws {
        try connection.execute("VACUUM INTO ?", [url.path(percentEncoded: false)])
    }

    static func makeID() -> String { UUID().uuidString.lowercased() }
}
