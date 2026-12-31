import AppKit
import SwiftUI

/// A key combination, stored as text such as `cmd+shift+k`.
struct Shortcut: Hashable, Sendable, RawRepresentable {
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int

        static let control = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let shift = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)

        /// In the order menus show them.
        static let all: [(modifier: Modifiers, name: String, symbol: String)] = [
            (.control, "ctrl", "⌃"), (.option, "opt", "⌥"), (.shift, "shift", "⇧"), (.command, "cmd", "⌘"),
        ]
    }

    private struct SpecialKey {
        let name: String
        let symbol: String
        let equivalent: KeyEquivalent
        let code: UInt16
    }

    private static let specialKeys = [
        SpecialKey(name: "up", symbol: "↑", equivalent: .upArrow, code: 126),
        SpecialKey(name: "down", symbol: "↓", equivalent: .downArrow, code: 125),
        SpecialKey(name: "left", symbol: "←", equivalent: .leftArrow, code: 123),
        SpecialKey(name: "right", symbol: "→", equivalent: .rightArrow, code: 124),
        SpecialKey(name: "delete", symbol: "⌫", equivalent: .delete, code: 51),
        SpecialKey(name: "return", symbol: "↩", equivalent: .return, code: 36),
        SpecialKey(name: "tab", symbol: "⇥", equivalent: .tab, code: 48),
        SpecialKey(name: "space", symbol: "Space", equivalent: .space, code: 49),
    ]

    /// A character, or the name of a special key.
    let key: String
    let modifiers: Modifiers

    init(_ key: String, _ modifiers: Modifiers = .command) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }

    init?(rawValue: String) {
        var rest = Substring(rawValue)
        var modifiers: Modifiers = []
        while let match = Modifiers.all.first(where: { rest.hasPrefix($0.name + "+") && rest.count > $0.name.count + 1 }) {
            modifiers.insert(match.modifier)
            rest = rest.dropFirst(match.name.count + 1)
        }
        guard rest.count == 1 || Self.specialKeys.contains(where: { $0.name == rest }) else { return nil }
        self.init(String(rest), modifiers)
    }

    /// Reads a key press. It needs ⌘ or ⌃, because anything else would get in the way of typing.
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        guard !modifiers.isDisjoint(with: [.command, .control]) else { return nil }
        if let special = Self.specialKeys.first(where: { $0.code == event.keyCode }) {
            self.init(special.name, modifiers)
        } else if let key = event.characters(byApplyingModifiers: []), key.count == 1, key.first?.isWhitespace == false {
            self.init(key, modifiers)
        } else {
            return nil
        }
    }

    var rawValue: String { Modifiers.all.filter { modifiers.contains($0.modifier) }.map { $0.name + "+" }.joined() + key }

    var label: String {
        Modifiers.all.filter { modifiers.contains($0.modifier) }.map(\.symbol).joined()
            + (Self.specialKeys.first { $0.name == key }?.symbol ?? key.uppercased())
    }

    /// Whether macOS or every text field already uses it.
    var isReserved: Bool {
        let system = ["cmd+c", "cmd+v", "cmd+x", "cmd+a", "cmd+z", "shift+cmd+z", "cmd+q", "cmd+w", "cmd+h", "opt+cmd+h", "cmd+m",
                      "cmd+,", "cmd+f", "cmd+g", "shift+cmd+g", "cmd+tab", "shift+cmd+tab", "cmd+space", "ctrl+space", "ctrl+cmd+f"]
        return system.contains(rawValue)
    }

    var keyboardShortcut: KeyboardShortcut {
        var flags: EventModifiers = []
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.command) { flags.insert(.command) }
        let equivalent = Self.specialKeys.first { $0.name == key }?.equivalent ?? KeyEquivalent(Character(key))
        return KeyboardShortcut(equivalent, modifiers: flags)
    }
}

/// Shortcuts of every command: the ones the app comes with, plus the user's changes.
@MainActor
@Observable
final class ShortcutSettings {
    static let shared = ShortcutSettings(defaults: .standard)
    private static let key = "shortcuts"

    @ObservationIgnored private let defaults: UserDefaults
    /// Changes only. An empty text means that the command has no shortcut.
    private var changes: [String: String] {
        didSet { defaults.set(changes, forKey: Self.key) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        changes = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    var isCustomized: Bool { !changes.isEmpty }

    subscript(command: AppCommand) -> Shortcut? {
        guard let change = changes[command.rawValue] else { return command.defaultShortcut }
        return Shortcut(rawValue: change)
    }

    /// Gives a shortcut to a command, taking it away from the one that had it.
    func set(_ shortcut: Shortcut?, for command: AppCommand) {
        if let shortcut {
            for other in AppCommand.allCases where other != command && self[other] == shortcut { changes[other.rawValue] = "" }
        }
        changes[command.rawValue] = shortcut == command.defaultShortcut ? nil : shortcut?.rawValue ?? ""
    }

    func restoreDefaults() { changes = [:] }
}
