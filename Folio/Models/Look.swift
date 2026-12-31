import AppKit

/// Color of buttons, links and checked boxes.
enum AccentChoice: String, CaseIterable, Identifiable, Sendable {
    static let key = "accent"
    /// The orange of the icon.
    static let standard = AccentChoice.orange

    case orange
    case green
    case blue
    case purple
    case pink
    case red
    case graphite

    /// A color for the light appearance and another for the dark one.
    struct Pair {
        let light: Int
        let dark: Int
    }

    static var current: AccentChoice { UserDefaults.standard.string(forKey: key).flatMap(AccentChoice.init) ?? .standard }

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Main button, caret and tint.
    var accent: Pair {
        switch self {
        case .orange: Pair(light: 0xE8590C, dark: 0xF5994A)
        case .green: Pair(light: 0x00A82D, dark: 0x4DC869)
        case .blue: Pair(light: 0x2F6BFF, dark: 0x6C95FF)
        case .purple: Pair(light: 0x8A4DFF, dark: 0xAE87FF)
        case .pink: Pair(light: 0xD6336C, dark: 0xF0719F)
        case .red: Pair(light: 0xD93A3A, dark: 0xF27474)
        case .graphite: Pair(light: 0x55585E, dark: 0xA9ADB5)
        }
    }

    /// Links, checked boxes and focus. Only the orange of the brand is paired with another color.
    var link: Pair { self == .standard ? Pair(light: 0x4D64FF, dark: 0x7C8EFF) : accent }

    var selectionOutline: Pair {
        switch self {
        case .orange: Pair(light: 0x7C8EFF, dark: 0x3245BB)
        case .green: Pair(light: 0x86CF98, dark: 0x2B7440)
        case .blue: Pair(light: 0x8FB0FF, dark: 0x2C4FA8)
        case .purple: Pair(light: 0xB79BFF, dark: 0x5B3BA8)
        case .pink: Pair(light: 0xEE9BB9, dark: 0x93304F)
        case .red: Pair(light: 0xEFA0A0, dark: 0x8F3434)
        case .graphite: Pair(light: 0xA5A8AE, dark: 0x5C5F66)
        }
    }
}

/// Lets views know when the accent changes, because colors cannot be observed.
@MainActor
@Observable
final class LookSettings {
    static let shared = LookSettings()

    var accent = AccentChoice.current {
        didSet { UserDefaults.standard.set(accent.rawValue, forKey: AccentChoice.key) }
    }
}

/// Behavior of the editor that the user can change.
struct EditorOptions: Equatable {
    static let showsAllSyntaxKey = "showsAllSyntax"
    static let checksSpellingKey = "checksSpelling"

    var accent = AccentChoice.standard
    /// Shows the Markdown symbols of every line, not only of the one being edited.
    var showsAllSyntax = false
    var checksSpelling = true
}

/// What the note list shows about each note.
enum ListOptions {
    static let previewLinesKey = "listPreviewLines"
    static let showsThumbnailsKey = "listShowsThumbnails"
    static let previewLines = 0...4
    static let defaultPreviewLines = 2

    /// Height of the title and the preview, for the default text size.
    static func textHeight(previewLines: Int) -> CGFloat {
        let heights: [CGFloat] = [20, 38, 70, 89, 108]
        return heights[min(max(previewLines, 0), heights.count - 1)]
    }
}

/// Parts of the window that can be hidden.
enum WindowPart {
    static let sidebarKey = "showsSidebar"
    static let noteListKey = "showsNoteList"
    static let formatBarKey = "showsFormatBar"
    static let tasksKey = "sidebarShowsTasks"
    static let pinnedKey = "sidebarShowsPinned"
    static let tagSectionKey = "sidebarShowsTagSection"
    static let countsKey = "sidebarShowsCounts"

    /// Changes one of them, which are all visible at first.
    static func toggle(_ key: String, in defaults: UserDefaults = .standard) {
        defaults.set(!(defaults.object(forKey: key) as? Bool ?? true), forKey: key)
    }
}
