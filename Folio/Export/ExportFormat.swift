import Foundation
import UniformTypeIdentifiers

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    /// Last one used.
    static let key = "exportFormat"

    case pdf
    case word
    case html
    case markdown
    case plainText

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pdf: "PDF"
        case .word: "Word"
        case .html: "Web Page (HTML)"
        case .markdown: "Markdown"
        case .plainText: "Plain Text"
        }
    }

    var fileExtension: String {
        switch self {
        case .pdf: "pdf"
        case .word: "docx"
        case .html: "html"
        case .markdown: "md"
        case .plainText: "txt"
        }
    }

    var contentType: UTType { UTType(filenameExtension: fileExtension) ?? .data }
}
