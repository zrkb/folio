import AppKit
import SwiftUI

/// Every color in the app, each with a light and a dark value.
enum Palette {
    /// Main button, caret, tint.
    static var accent: NSColor { dynamic(AccentChoice.current.accent) }
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x141414)
    /// Links, checked boxes and focus.
    static var link: NSColor { dynamic(AccentChoice.current.link) }

    /// Behind the sidebar and around the content panel.
    static let sidebar = dynamic(light: 0xF3F2F1, dark: 0x262626)
    static let list = dynamic(light: 0xF9F8F8, dark: 0x1A1A1A)
    static let page = dynamic(light: 0xFFFFFF, dark: 0x141414)
    static let hover = dynamic(light: 0xE7E6E5, dark: 0x343332)
    static let separator = dynamic(light: 0xE7E6E5, dark: 0x343332)
    static let panelBorder = dynamic(light: 0xDAD9D8, dark: 0x41403F)
    static var selectionOutline: NSColor { dynamic(AccentChoice.current.selectionOutline) }

    static let text = dynamic(light: 0x212121, dark: 0xF3F2F1)
    static let mutedText = dynamic(light: 0x696564, dark: 0xB3B2B1)
    /// Markdown symbols, empty checkboxes and other quiet details.
    static let faint = dynamic(light: 0xB3B2B1, dark: 0x696564)

    static let block = dynamic(light: 0xF3F2F1, dark: 0x262626)
    static let pill = dynamic(light: 0xEEEDEC, dark: 0x343332)
    static let highlight = dynamic(light: 0xFBEF9C, dark: 0x6A5D1C)

    static func dynamic(_ pair: AccentChoice.Pair) -> NSColor { dynamic(light: pair.light, dark: pair.dark) }

    private static func dynamic(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        }
    }

    private static func color(_ hex: Int) -> NSColor {
        func component(_ shift: Int) -> CGFloat { CGFloat((hex >> shift) & 0xFF) / 255 }
        return NSColor(srgbRed: component(16), green: component(8), blue: component(0), alpha: 1)
    }
}

extension Color {
    @MainActor
    init(_ color: KeyPath<Palette.Type, NSColor>) {
        // Reading it here is what makes views follow the accent.
        _ = LookSettings.shared.accent
        self.init(nsColor: Palette.self[keyPath: color])
    }
}

enum AppearancePreference: String, CaseIterable, Identifiable {
    static let key = "appearance"

    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    @MainActor
    func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
