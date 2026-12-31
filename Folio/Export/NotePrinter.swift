import AppKit
import PDFKit

/// Draws notes on paper with the same view that shows them on the screen.
@MainActor
struct NotePrinter {
    static let margin: CGFloat = 54
    private static let fontSize: CGFloat = 12

    let images: ImageCache
    var theme: EditorTheme

    /// One document with all the notes. Each one starts on a new page.
    func document(of notes: [Note]) throws -> PDFDocument {
        let result = PDFDocument()
        for note in notes {
            let document = try document(title: note.title, body: note.body)
            for index in 0..<document.pageCount {
                if let page = document.page(at: index) { result.insert(page, at: result.pageCount) }
            }
        }
        let title = notes.count == 1 ? notes[0].title : ""
        if !title.isEmpty { result.documentAttributes = [PDFDocumentAttribute.titleAttribute: title] }
        return result
    }

    private func document(title: String, body: String) throws -> PDFDocument {
        let file = FileManager.default.temporaryDirectory.appending(path: "Folio-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: file])
        info.paperSize = NSPrintInfo.shared.paperSize
        info.leftMargin = Self.margin
        info.rightMargin = Self.margin
        info.topMargin = Self.margin
        info.bottomMargin = Self.margin
        info.horizontalPagination = .clip
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false

        var theme = theme
        theme.fontSize = Self.fontSize
        let view = MarkdownPageView(images: images, theme: theme, width: info.paperSize.width - Self.margin * 2)
        // Paper is always light.
        view.appearance = NSAppearance(named: .aqua)
        view.load(noteTitle: title, body: body)
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run(), let document = PDFDocument(url: file) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "This note could not be turned into a PDF."])
        }
        // The file is about to be deleted, so the pages have to be in memory.
        return document.dataRepresentation().flatMap(PDFDocument.init(data:)) ?? document
    }
}
