import Foundation
import UniformTypeIdentifiers

struct EvernoteLibrary: Sendable {
    var notebooks: [ImportedNotebook] = []
    var notes: [ImportedNote] = []
    var attachmentCount = 0
    /// Titles of notes that could not be read, with the reason.
    var failures: [String] = []
}

/// Reads a database created by the `evernote-backup` tool. The file is opened read-only, and its `config`
/// table (which holds the Evernote login token) is never touched.
struct EvernoteBackupReader {
    struct Failure: LocalizedError {
        var errorDescription: String? { "This file is not an evernote-backup database." }
    }

    let source: URL
    let attachments: AttachmentStore

    func read(progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> EvernoteLibrary {
        let connection = try SQLiteConnection(url: source, readOnly: true)
        let tables = Set((try? connection.query("SELECT name FROM sqlite_master") { $0.string(0) }) ?? [])
        guard tables.isSuperset(of: ["notebooks", "notes"]) else { throw Failure() }

        var library = EvernoteLibrary()
        library.notebooks = try connection.query("SELECT guid, name, stack FROM notebooks") { row in
            let stack = row.optionalString(2).map { "\($0) / " } ?? ""
            return ImportedNotebook(sourceID: row.string(0), name: stack + row.string(1))
        }

        let guids = try connection.query("SELECT guid FROM notes WHERE raw_note IS NOT NULL") { $0.string(0) }
        for (index, guid) in guids.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                let rows = try connection.query("SELECT title, raw_note FROM notes WHERE guid = ?", [guid]) {
                    (title: $0.string(0), data: $0.data(1))
                }
                guard let row = rows.first else { return }
                do {
                    let (note, attachmentCount) = try readNote(row.data)
                    library.notes.append(note)
                    library.attachmentCount += attachmentCount
                } catch {
                    library.failures.append("\(row.title): \(error.localizedDescription)")
                }
            }
            progress(index + 1, guids.count)
        }
        return library
    }

    private func readNote(_ compressed: Data) throws -> (ImportedNote, attachmentCount: Int) {
        let raw = try PickleReader.read((compressed as NSData).decompressed(using: .lzma) as Data)
        guard let guid = raw["guid"].string, let content = raw["content"].string else {
            throw PickleReader.Failure.malformed
        }

        var media: [String: String] = [:]
        for resource in raw["resources"].items {
            guard let body = resource["data"]["body"].data, let hash = resource["data"]["bodyHash"].data else { continue }
            let type = resource["mime"].string.flatMap { UTType(mimeType: $0) }
            let originalName = resource["attributes"]["fileName"].string
            let fileExtension = originalName.map { ($0 as NSString).pathExtension }.flatMap { $0.isEmpty ? nil : $0 }
                ?? type?.preferredFilenameExtension ?? ""
            let name = try attachments.save(body, fileExtension: fileExtension)
            media[hash.map { String(format: "%02x", $0) }.joined()] =
                AttachmentStore.markdown(forStoredName: name, originalName: originalName ?? "attachment")
        }

        var body = try ENMLConverter(media: media).convert(content)
        let tags = raw["tagNames"].items.compactMap(\.string).map(Self.tag)
        if !tags.isEmpty { body += (body.isEmpty ? "" : "\n\n") + tags.joined(separator: " ") }

        let createdAt = Self.date(raw["created"]) ?? .now
        let note = ImportedNote(
            sourceID: guid,
            title: raw["title"].string ?? "",
            body: body,
            notebookSourceID: raw["notebookGuid"].string,
            createdAt: createdAt,
            updatedAt: Self.date(raw["updated"]) ?? createdAt,
            trashedAt: Self.trashedDate(raw),
            originalContent: content,
            originalMetadata: Self.metadata(raw["attributes"])
        )
        return (note, media.count)
    }

    private static func trashedDate(_ raw: PickleReader.Value) -> Date? {
        guard case .bool(false) = raw["active"] else { return nil }
        return date(raw["deleted"]) ?? .now
    }

    private static func date(_ value: PickleReader.Value) -> Date? {
        value.int.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    private static func tag(_ name: String) -> String {
        "#" + name.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    /// Keeps details the app does not show, such as author and location, next to the original content.
    private static func metadata(_ attributes: PickleReader.Value) -> String {
        guard case .object(let container) = attributes else { return "{}" }
        let values: [String: Any] = container.fields.compactMapValues { value in
            switch value {
            case .string(let string): string
            case .int(let int): int
            case .double(let double) where double.isFinite: double
            case .bool(let bool): bool
            default: nil
            }
        }
        let data = try? JSONSerialization.data(withJSONObject: values, options: .sortedKeys)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
