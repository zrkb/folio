import Foundation

/// Folder that holds everything the app stores.
///
///     ~/Library/Application Support/Folio/
///     ├── library.sqlite   notes, notebooks, tags, full-text index
///     ├── Attachments/     images and files, named by content hash
///     └── Backups/         snapshots of library.sqlite
struct LibraryLocation: Sendable {
    static let pathOverrideVariable = "FOLIO_LIBRARY_PATH"

    let root: URL
    var database: URL { root.appending(path: "library.sqlite") }
    var attachments: URL { root.appending(path: "Attachments", directoryHint: .isDirectory) }
    var backups: URL { root.appending(path: "Backups", directoryHint: .isDirectory) }

    init(root: URL) {
        self.root = root
    }

    static var standard: LibraryLocation {
        if let path = ProcessInfo.processInfo.environment[pathOverrideVariable], !path.isEmpty {
            return LibraryLocation(root: URL(filePath: path, directoryHint: .isDirectory))
        }
        return LibraryLocation(root: .applicationSupportDirectory.appending(path: "Folio", directoryHint: .isDirectory))
    }

    /// Creates the folders, readable only by the current user.
    func prepare() throws {
        for folder in [root, attachments, backups] {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }
}
