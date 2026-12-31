import Foundation

/// What Claude, ChatGPT and other apps can do with the notes through `Folio --mcp`. Each level includes the ones before it.
enum NoteAccess: String, CaseIterable, Identifiable, Comparable, Sendable {
    static let key = "outsideNoteAccess"
    /// Notes with this tag, or one nested under it, are never shown to other apps.
    static let privateTag = "private"

    case off
    case read
    case add
    case edit

    static var current: NoteAccess { UserDefaults.standard.string(forKey: key).flatMap(NoteAccess.init) ?? .off }

    static func < (first: NoteAccess, second: NoteAccess) -> Bool { first.level < second.level }

    private var level: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "Off"
        case .read: "Read notes"
        case .add: "Read and add notes"
        case .edit: "Read, add and edit notes"
        }
    }

    // MARK: Setup

    static let argument = "--mcp"
    static var executable: String { Bundle.main.executablePath ?? "/Applications/Folio.app/Contents/MacOS/Folio" }

    /// Command that adds Folio to Claude Code, for every project.
    static func terminalCommand(executable: String = executable) -> String {
        "claude mcp add --scope user folio -- '\(executable.replacing("'", with: "'\\''"))' \(argument)"
    }
}
