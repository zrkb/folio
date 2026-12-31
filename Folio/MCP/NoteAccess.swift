import Foundation

/// What Claude Code, Claude Desktop and other apps can do with the notes through `Folio --mcp`.
enum NoteAccess: String, CaseIterable, Identifiable, Sendable {
    static let key = "outsideNoteAccess"
    /// Notes with this tag, or one nested under it, are never shown to other apps.
    static let privateTag = "private"

    case off
    case read
    case add

    static var current: NoteAccess { UserDefaults.standard.string(forKey: key).flatMap(NoteAccess.init) ?? .off }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "Off"
        case .read: "Read notes"
        case .add: "Read and add notes"
        }
    }

    // MARK: Setup

    static let argument = "--mcp"
    private static var executable: String { Bundle.main.executablePath ?? "/Applications/Folio.app/Contents/MacOS/Folio" }

    /// Command that adds Folio to Claude Code, for every project.
    static func terminalCommand(executable: String = executable) -> String {
        "claude mcp add --scope user folio -- '\(executable.replacing("'", with: "'\\''"))' \(argument)"
    }

    /// Entry for `claude_desktop_config.json`.
    static func desktopConfiguration(executable: String = executable) -> String {
        let configuration: JSONValue = ["mcpServers": ["folio": ["command": .string(executable), "args": [.string(argument)]]]]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(configuration)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Tells the app, if it is open, that another process changed the library.
enum LibraryBroadcast {
    private static let name = Notification.Name("la.felixaya.folio.libraryChanged")

    /// Says only which library changed. Every process can read these messages, so they never have text of the notes.
    static func post(_ location: LibraryLocation) {
        DistributedNotificationCenter.default().postNotificationName(name, object: identifier(location), deliverImmediately: true)
    }

    static func changes(of location: LibraryLocation) -> AsyncStream<Void> {
        AsyncStream { continuation in
            nonisolated(unsafe) let observer = DistributedNotificationCenter.default().addObserver(
                forName: name, object: identifier(location), queue: .main) { _ in continuation.yield() }
            continuation.onTermination = { _ in DistributedNotificationCenter.default().removeObserver(observer) }
        }
    }

    private static func identifier(_ location: LibraryLocation) -> String {
        location.root.resolvingSymlinksInPath().path(percentEncoded: false)
    }
}
