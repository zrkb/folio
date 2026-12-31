import Foundation

/// Writes the library as plain Markdown: one folder per notebook, one file per note, plus attachments.
struct MarkdownExporter {
    let attachments: AttachmentStore

    @discardableResult
    func export(notes: [Note], notebooks: [Notebook], to destination: URL) throws -> Int {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        var paths = ExportPaths(notebooks: notebooks)
        var usedAttachments: Set<String> = []

        for note in notes {
            let file = destination.appending(path: paths.path(for: note) + ".md")
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)

            let digest = NoteDigest(body: note.body)
            usedAttachments.formUnion(digest.attachments)
            let body = note.body.replacing("](\(AttachmentStore.pathPrefix)", with: "](../\(AttachmentStore.pathPrefix)")
            let text = Self.frontMatter(for: note, tags: digest.tags) + body + "\n"
            try Data(text.utf8).write(to: file, options: .atomic)
        }
        try Self.copy(
            usedAttachments, from: attachments, to: destination.appending(path: "attachments", directoryHint: .isDirectory))
        return notes.count
    }

    /// Copies attachments, leaving out the missing ones and those already there.
    static func copy(_ names: Set<String>, from attachments: AttachmentStore, to folder: URL) throws {
        guard !names.isEmpty else { return }
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names {
            let source = attachments.url(for: name), target = folder.appending(path: name)
            if manager.fileExists(atPath: source.path(percentEncoded: false)),
               !manager.fileExists(atPath: target.path(percentEncoded: false)) {
                try manager.copyItem(at: source, to: target)
            }
        }
    }

    private static func frontMatter(for note: Note, tags: [String]) -> String {
        func quoted(_ text: String) -> String {
            "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
        }
        var lines = [
            "---",
            "title: \(quoted(note.title))",
            "created: \(note.createdAt.formatted(.iso8601))",
            "updated: \(note.updatedAt.formatted(.iso8601))",
        ]
        if !tags.isEmpty { lines.append("tags: [\(tags.map(quoted).joined(separator: ", "))]") }
        return (lines + ["---", "", ""]).joined(separator: "\n")
    }
}
