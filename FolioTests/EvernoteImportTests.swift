import Foundation
import Testing
@testable import Folio

struct EvernoteImportTests {
    private let library: TemporaryLibrary
    private let database: NoteDatabase
    private let source: URL

    init() throws {
        library = try TemporaryLibrary()
        database = try library.database()
        source = library.location.root.appending(path: "evernote.db")
        try EvernoteFixture.write(to: source)
    }

    private func importFixture() throws -> (EvernoteLibrary, ImportSummary) {
        let result = try EvernoteBackupReader(source: source, attachments: library.attachments).read()
        return (result, try database.importLibrary(notebooks: result.notebooks, notes: result.notes))
    }

    @Test func importsNotesWithTheirDetails() throws {
        let (result, summary) = try importFixture()
        #expect(summary == ImportSummary(added: 2, updated: 0, skipped: 0))
        #expect(result.attachmentCount == 1)
        #expect(result.failures.count == 1 && result.failures[0].hasPrefix("Broken: "))

        let row = try #require(try database.summaries(in: .allNotes, search: "", sort: .title).first)
        let note = try #require(try database.note(id: row.id))
        let image = try #require(row.coverAttachment)
        #expect(note.title == "Groceries")
        #expect(note.body == "- [x] Milk\n- [ ] Caña\n![photo.png](attachments/\(image))\n\n#Weekly-list")
        #expect(note.createdAt == Date(timeIntervalSince1970: 1_500_000_000.123))
        #expect(note.updatedAt == Date(timeIntervalSince1970: 1_600_000_000.456))
        #expect(try database.notebooks().map(\.name) == ["Home"])
        #expect(FileManager.default.fileExists(atPath: library.attachments.url(for: image).path))
        #expect(try database.summaries(in: .trash, search: "", sort: .title).map(\.title) == ["Old"])
    }

    @Test func importingAgainKeepsLocalEdits() throws {
        _ = try importFixture()
        let row = try #require(try database.summaries(in: .allNotes, search: "", sort: .title).first)
        try database.saveContent(id: row.id, title: "Mine", body: "edited", updatedAt: .now)
        let (_, summary) = try importFixture()
        #expect(summary == ImportSummary(added: 0, updated: 0, skipped: 2))
        #expect(try database.note(id: row.id)?.body == "edited")
    }

    @Test func rejectsOtherDatabases() throws {
        let reader = EvernoteBackupReader(source: library.location.database, attachments: library.attachments)
        #expect(throws: (any Error).self) { try reader.read() }
    }

    @Test func pickleReaderRefusesCode() {
        // cos\nsystem\n(S'true'\ntR.
        #expect(throws: PickleReader.Failure.self) { try PickleReader.read(Data("cos\nsystem\n(S'true'\ntR.".utf8)) }
        #expect(throws: PickleReader.Failure.self) { try PickleReader.read(Data([0x80, 4, 0x8C, 200, 65])) }
    }
}

/// Runs only when a real backup is provided:
/// `TEST_RUNNER_FOLIO_REAL_BACKUP=/path/to/en_backup.db xcodebuild -scheme Folio test`
struct RealBackupTests {
    private static let path = ProcessInfo.processInfo.environment["FOLIO_REAL_BACKUP"]

    /// Every word of every note must survive the conversion, in order. Only list markers and rules typed by
    /// hand may disappear from the visible text, because they become real lists and rules.
    /// The report has no note content, only counts.
    @Test(.enabled(if: path != nil)) func conversionKeepsAllWords() throws {
        let library = try TemporaryLibrary()
        let result = try EvernoteBackupReader(
            source: URL(filePath: try #require(Self.path)), attachments: library.attachments).read()
        #expect(result.failures.isEmpty, "\(result.failures.count) notes failed")

        var damagedNotes = 0, skippedTables = 0, wordCount = 0, markerCount = 0, unexpectedMarkers = 0
        for note in result.notes {
            let units = Array(note.body.utf16)
            let lines = MarkdownLineParser.parse(units)
            if lines.contains(where: { $0.kind == .tableRow }) {
                skippedTables += 1
                continue
            }
            let visible = lines.map { MarkdownText.visibleText(of: $0, in: units) }
                .joined(separator: "\n").split(whereSeparator: \.isWhitespace)
            var remaining = visible[...]
            for word in Self.words(inENML: note.originalContent) {
                wordCount += 1
                if word == remaining.first {
                    remaining.removeFirst()
                } else {
                    markerCount += 1
                    if !Self.isTypedMarker(word) { unexpectedMarkers += 1 }
                }
            }
            if !remaining.allSatisfy({ $0.hasPrefix("#") }) { damagedNotes += 1 }
        }
        print("REAL BACKUP notes=\(result.notes.count) attachments=\(result.attachmentCount) words=\(wordCount) "
            + "typedMarkers=\(markerCount) unexpected=\(unexpectedMarkers) damaged=\(damagedNotes) tables=\(skippedTables)")
        #expect(damagedNotes == 0)
        #expect(unexpectedMarkers == 0)
    }

    /// Reads the words with plain text replacement, independently from the converter.
    private static func words(inENML enml: String) -> [Substring] {
        enml
            .replacing(/<\?xml[^>]*>|<!DOCTYPE[^>]*>/, with: "")
            .replacing(/<\/?(?:div|p|br|li|ul|ol|hr|h[1-6]|pre|en-todo|en-media|en-note|blockquote)\b[^>]*>/, with: "\n")
            .replacing(/<[^>]*>/, with: "")
            .replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"")
            .replacing("&apos;", with: "'").replacing("&amp;", with: "&").replacing("\u{FEFF}", with: "")
            .split(whereSeparator: \.isWhitespace)
    }

    private static func isTypedMarker(_ word: Substring) -> Bool {
        word.allSatisfy { "-*_".contains($0) } || word == "+" || word.wholeMatch(of: /\d{1,9}[.)]/) != nil
    }
}
