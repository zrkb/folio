import AppKit
import UniformTypeIdentifiers

/// Writes notes as files that other apps can open.
@MainActor
struct NoteExporter {
    let images: ImageCache
    var theme = EditorTheme()

    private var attachments: AttachmentStore { images.store }

    // MARK: One file

    /// Writes all the notes into one file.
    func write(_ notes: [Note], as format: ExportFormat, to file: URL) throws {
        if format == .markdown {
            try writeMarkdown(notes, to: file)
        } else {
            try data(for: notes, as: format).write(to: file, options: .atomic)
        }
    }

    func data(for notes: [Note], as format: ExportFormat) throws -> Data {
        switch format {
        case .pdf:
            return try NotePrinter(images: images, theme: theme).document(of: notes).dataRepresentation() ?? Data()
        case .word:
            var page = WordDocument.Page()
            page.size = NSPrintInfo.shared.paperSize
            var document = WordDocument(attachments: attachments, page: page, fonts: WordDocument.Fonts(theme))
            for note in notes { document.append(title: note.title, markdown: note.body) }
            return document.data
        case .html:
            let renderer = HTMLRenderer { [attachments] in Self.embeddedImage($0, in: attachments) }
            return Data(renderer.page(notes.map { ($0.title, $0.body) }).utf8)
        case .markdown:
            return Data((notes.map { note in
                (note.title.isEmpty ? "" : "# \(MarkdownText.escapingInline(note.title))\n\n") + note.body
            }.joined(separator: "\n\n") + "\n").utf8)
        case .plainText:
            return Data(((CopiedText(notes: notes)?.plain ?? "") + "\n").utf8)
        }
    }

    /// Markdown cannot have files inside, so they go in a folder next to it.
    private func writeMarkdown(_ notes: [Note], to file: URL) throws {
        let names = Set(notes.flatMap { NoteDigest(body: $0.body).attachments })
        var text = String(decoding: try data(for: notes, as: .markdown), as: UTF8.self)
        if !names.isEmpty {
            let folderName = file.deletingPathExtension().lastPathComponent + " attachments"
            let folder = file.deletingLastPathComponent().appending(path: folderName, directoryHint: .isDirectory)
            try MarkdownExporter.copy(names, from: attachments, to: folder)
            let path = folderName.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? folderName
            text = text.replacing("](\(AttachmentStore.pathPrefix)", with: "](\(path)/")
        }
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    private nonisolated static func embeddedImage(_ name: String, in attachments: AttachmentStore) -> String? {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension), type.conforms(to: .image),
              let mimeType = type.preferredMIMEType, let data = try? Data(contentsOf: attachments.url(for: name)) else { return nil }
        return "data:\(mimeType);base64,\(data.base64EncodedString())"
    }

    // MARK: One file for each note

    /// Writes one file for each note, in folders named after their notebooks.
    func write(
        _ notes: [Note], notebooks: [Notebook], as format: ExportFormat, toFolder folder: URL,
        progress: (_ completed: Int) -> Void = { _ in }
    ) async throws {
        if format == .markdown {
            try MarkdownExporter(attachments: attachments).export(notes: notes, notebooks: notebooks, to: folder)
            return
        }
        var paths = ExportPaths(notebooks: notebooks)
        for (index, note) in notes.enumerated() {
            try Task.checkCancellation()
            let file = folder.appending(path: paths.path(for: note) + "." + format.fileExtension)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try autoreleasepool { try data(for: [note], as: format).write(to: file, options: .atomic) }
            progress(index + 1)
            // Lets the window show the progress and the Cancel button work.
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}

/// Gives every exported note its own path: the name of its notebook and its title.
struct ExportPaths {
    private let notebookNames: [String: String]
    private var used: Set<String> = []

    init(notebooks: [Notebook]) {
        notebookNames = Dictionary(uniqueKeysWithValues: notebooks.map { ($0.id, $0.name) })
    }

    /// Without a file extension.
    mutating func path(for note: Note) -> String {
        let folder = Self.fileName(note.notebookID.flatMap { notebookNames[$0] } ?? "No Notebook")
        let title = Self.fileName(note.title)
        var path = "\(folder)/\(title)"
        var suffix = 2
        while !used.insert(path.lowercased()).inserted {
            path = "\(folder)/\(title) \(suffix)"
            suffix += 1
        }
        return path
    }

    static func fileName(_ title: String) -> String {
        let cleaned = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(100))
    }
}

extension CopiedText {
    /// Whole notes, with their titles.
    init?(notes: [Note]) {
        let text = Array(notes.map { note in
            note.title.isEmpty ? note.body : MarkdownTextView.document(title: note.title, body: note.body)
        }.joined(separator: "\n\n").utf16)
        guard !text.isEmpty else { return nil }
        self.init(0..<text.count, of: MarkdownLineParser.parseDocument(text)[...], in: text)
    }
}

private extension WordDocument.Fonts {
    /// The fonts of the system are not available in other apps, so they are replaced by similar ones.
    init(_ theme: EditorTheme) {
        func name(_ choice: FontChoice) -> String {
            switch choice {
            case .sanFrancisco: "Helvetica Neue"
            case .newYork: "Georgia"
            case .sfMono: "Menlo"
            default: choice.rawValue
            }
        }
        self.init(text: name(theme.textFont), heading: name(theme.headingFont), code: name(theme.codeFont))
    }
}
