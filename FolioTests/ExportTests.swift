import AppKit
import PDFKit
import Testing
@testable import Folio

@MainActor
struct ExportTests {
    private let library: TemporaryLibrary
    private let exporter: NoteExporter
    private let folder: URL
    private let image: String

    init() throws {
        library = try TemporaryLibrary()
        exporter = NoteExporter(images: ImageCache(store: library.attachments))
        folder = library.location.root.appending(path: "exported", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        image = try library.attachments.save(Self.picture(width: 400, height: 160), fileExtension: "png")
    }

    private static func picture(width: Int, height: Int) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGradient(starting: .systemOrange, ending: .systemPink)?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 30)
        NSGraphicsContext.restoreGraphicsState()
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private func note(_ title: String, _ body: String, notebookID: String? = nil) -> Note {
        Note(id: UUID().uuidString, title: title, body: body, notebookID: notebookID, createdAt: .now, updatedAt: .now, isPinned: false)
    }

    /// A note with everything Markdown has in Folio.
    private var sample: Note {
        note("Sample & <friends>", """
            A paragraph with **bold**, *italic*, ~~old~~, ==marked==, `code()` and a [link](https://example.com/?a=1&b=2).
            Second line of it, about #travel.

            ## Lists

            - One
              - Nested
            - Two

            3. Third
            4. Fourth

            - [ ] Open task
            - [x] Done task

            > A quote
            > in two lines

            ```swift
            let answer = 42
            \tprint("a < b")
            ```

            | Item | Price | Notes |
            |---|--:|:-:|
            | Hotel \\| spa | 240 | **quiet**<br>room |
            | Train |  | `early` |

            ![Picture](attachments/\(image))

            ---

            The end 🎉
            """)
    }

    private func text(ofWord data: Data) throws -> String {
        try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil).string
    }

    /// Set the variable to look at the files after the test.
    @Test func everyFormatIsWritten() throws {
        let target = ProcessInfo.processInfo.environment["FOLIO_SAMPLE_EXPORT"].map { URL(filePath: $0) } ?? folder
        for format in ExportFormat.allCases {
            let file = target.appending(path: "Sample.\(format.fileExtension)")
            try exporter.write([sample], as: format, to: file)
            #expect(try Data(contentsOf: file).count > 100, "\(format)")
        }
    }

    @Test func pagesHaveTheTextWithoutSyntax() throws {
        let document = try #require(PDFDocument(data: exporter.data(for: [sample], as: .pdf)))
        let text = try #require(document.string)
        #expect(text.contains("Sample & <friends>"))
        #expect(text.contains("A paragraph with bold, italic"))
        #expect(!text.contains("**") && !text.contains("```"))
        let size = try #require(document.page(at: 0)).bounds(for: .mediaBox).size
        #expect(abs(size.width - NSPrintInfo.shared.paperSize.width) < 1 && abs(size.height - NSPrintInfo.shared.paperSize.height) < 1)
    }

    @Test func longNotesTakeSeveralPagesAndEachNoteStartsItsOwn() throws {
        let body = (1...150).map { "Line number \($0)" }.joined(separator: "\n")
        let document = try #require(PDFDocument(data: exporter.data(for: [note("Long", body), note("", "Short")], as: .pdf)))
        #expect(document.pageCount >= 4)
        let last = try #require(document.page(at: document.pageCount - 1)?.string)
        #expect(last.trimmingCharacters(in: .whitespacesAndNewlines) == "Short")
        let all = try #require(document.string)
        #expect((1...150).allSatisfy { all.contains("Line number \($0)") }, "No line is lost between pages")
    }

    @Test func wordDocumentsAreValid() throws {
        let data = try exporter.data(for: [sample, note("Second", "Other")], as: .word)
        let text = try text(ofWord: data)
        for piece in ["Sample & <friends>", "A paragraph with bold, italic", "let answer = 42", "Hotel | spa", "Second", "The end 🎉"] {
            #expect(text.contains(piece), "“\(piece)” is missing")
        }

        let file = folder.appending(path: "a.docx"), unzipped = folder.appending(path: "a")
        try data.write(to: file)
        let unzip = Process()
        unzip.executableURL = URL(filePath: "/usr/bin/unzip")
        unzip.arguments = ["-q", file.path, "-d", unzipped.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        for name in ["[Content_Types].xml", "_rels/.rels", "word/document.xml", "word/_rels/document.xml.rels", "word/styles.xml", "word/numbering.xml"] {
            #expect(throws: Never.self, "\(name)") { try XMLDocument(contentsOf: unzipped.appending(path: name)) }
        }
        #expect(FileManager.default.fileExists(atPath: unzipped.appending(path: "word/media/image1.png").path))
        let document = try String(contentsOf: unzipped.appending(path: "word/document.xml"), encoding: .utf8)
        let links = try String(contentsOf: unzipped.appending(path: "word/_rels/document.xml.rels"), encoding: .utf8)
        #expect(links.contains("https://example.com/?a=1&amp;b=2"))
        #expect(document.contains("<w:jc w:val=\"right\"/>"))
        #expect(try String(contentsOf: unzipped.appending(path: "word/numbering.xml"), encoding: .utf8).contains("<w:start w:val=\"3\"/>"))
    }

    @Test func controlCharactersDoNotBreakWord() throws {
        #expect(try text(ofWord: exporter.data(for: [note("A\u{1}b", "x\u{b}y\u{0}z")], as: .word)).contains("xyz"))
    }

    @Test func webPagesIncludeTheImages() throws {
        let html = String(decoding: try exporter.data(for: [sample, note("Other", "x")], as: .html), as: UTF8.self)
        #expect(html.contains("src=\"data:image/png;base64,"))
        #expect(html.contains("<h1 class=\"title\">Sample &amp; &lt;friends&gt;</h1>"))
        #expect(html.components(separatedBy: "<article>").count == 3)
    }

    @Test func markdownKeepsItsAttachmentsNextToIt() throws {
        let file = folder.appending(path: "My note.md")
        try exporter.write([sample], as: .markdown, to: file)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.hasPrefix("# Sample & <friends>\n\nA paragraph with **bold**"))
        #expect(text.contains("](My%20note%20attachments/\(image))"))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "My note attachments/\(image)").path))
        try exporter.write([note("B", "text")], as: .markdown, to: folder.appending(path: "b.md"))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "b attachments").path))
    }

    @Test func severalNotesGoToFoldersByNotebook() async throws {
        let notebooks = [Notebook(id: "1", name: "Work", noteCount: 2)]
        let notes = [note("A", "1", notebookID: "1"), note("a", "2", notebookID: "1"), note("", "3")]
        var completed: [Int] = []
        try await exporter.write(notes, notebooks: notebooks, as: .plainText, toFolder: folder) { completed.append($0) }
        #expect(completed == [1, 2, 3])
        #expect(try String(contentsOf: folder.appending(path: "Work/A.txt"), encoding: .utf8) == "A\n1\n")
        #expect(try String(contentsOf: folder.appending(path: "Work/a 2.txt"), encoding: .utf8) == "a\n2\n")
        #expect(try String(contentsOf: folder.appending(path: "No Notebook/Untitled.txt"), encoding: .utf8) == "3\n")
    }

    /// Set the variable to a copy of a library. Prints counts only.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FOLIO_REAL_LIBRARY"] != nil))
    func realLibraryIsExported() async throws {
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment["FOLIO_REAL_LIBRARY"]))
        let location = LibraryLocation(root: root)
        let database = try NoteDatabase(url: location.database)
        let notes = try database.allNotes()
        let real = NoteExporter(images: ImageCache(store: AttachmentStore(folder: location.attachments)))
        for format in ExportFormat.allCases {
            let target = folder.appending(path: format.rawValue), start = ContinuousClock.now
            try await real.write(notes, notebooks: database.notebooks(), as: format, toFolder: target)
            let files = FileManager.default.enumerator(at: target, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
            let count = files.count { $0.pathExtension == format.fileExtension }
            print("REAL BACKUP export \(format): \(count) of \(notes.count) in \(ContinuousClock.now - start)")
            #expect(count >= notes.count)
        }
    }

    @Test func checksumsMatchTheStandard() {
        #expect(ZipArchive.checksum(of: Data("123456789".utf8)) == 0xCBF4_3926)
    }
}
