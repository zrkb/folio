import AppKit
import Testing
@testable import Folio

@MainActor
struct CommandTests {
    private let library: TemporaryLibrary
    private let model: LibraryModel
    private let defaults: UserDefaults
    private let undoManager = UndoManager()

    init() throws {
        library = try TemporaryLibrary()
        defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        model = try LibraryModel(location: library.location, defaults: defaults)
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    private func addNote(_ title: String, body: String = "text") throws -> String {
        model.createNote()
        model.updateContent(title: title, body: body)
        model.saveNow()
        return try #require(model.currentNote?.id)
    }

    private func titles(_ query: String, _ mode: QuickPanelMode = .open) -> [String] {
        model.quickPanelItems(mode, matching: query).map(\.title)
    }

    // MARK: Shortcuts

    @Test func shortcutsSurviveBeingStored() {
        for command in AppCommand.allCases {
            guard let shortcut = command.defaultShortcut else { continue }
            #expect(Shortcut(rawValue: shortcut.rawValue) == shortcut)
        }
        #expect(Shortcut("p", [.command, .shift]).label == "⇧⌘P")
        #expect(Shortcut("up", [.control, .command]).label == "⌃⌘↑")
        #expect(Shortcut(rawValue: "cmd++") == Shortcut("+"))
        #expect(Shortcut(rawValue: "cmd") == nil)
    }

    @Test func everyDefaultShortcutIsDifferent() {
        let shortcuts = AppCommand.allCases.compactMap(\.defaultShortcut)
        #expect(Set(shortcuts).count == shortcuts.count)
        let system = ["q", "w", "h", "m", "c", "v", "x", "a", "z", "f", "g", ","].map { Shortcut($0) }
        #expect(Set(shortcuts).isDisjoint(with: system))
    }

    /// The menus of the system come first, so a shortcut they already have would never reach the command.
    @Test func noDefaultShortcutIsTakenByTheSystem() throws {
        func items(of menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
        }
        let taken = items(of: try #require(NSApp.mainMenu)).filter { !$0.keyEquivalent.isEmpty }
        #expect(taken.contains { $0.keyEquivalent == "j" }, "The menus have to be there for this to mean anything")
        for command in AppCommand.allCases {
            guard let shortcut = command.defaultShortcut, shortcut.key.count == 1 else { continue }
            let owners = taken.filter { item in
                var flags = item.keyEquivalentModifierMask
                if item.keyEquivalent != item.keyEquivalent.lowercased() { flags.insert(.shift) }
                let modifiers: [(NSEvent.ModifierFlags, Shortcut.Modifiers)] = [
                    (.control, .control), (.option, .option), (.shift, .shift), (.command, .command),
                ]
                return item.keyEquivalent.lowercased() == shortcut.key
                    && modifiers.allSatisfy { flags.contains($0) == shortcut.modifiers.contains($1) }
            }
            let titles = Set(owners.map(\.title)).subtracting([command.title])
            #expect(titles.isEmpty, "\(shortcut.label) of \(command.title) is also used by \(titles)")
        }
    }

    @Test func aShortcutBelongsToOneCommand() {
        let settings = ShortcutSettings(defaults: defaults)
        settings.set(Shortcut("n"), for: .togglePin)
        #expect(settings[.togglePin] == Shortcut("n"))
        #expect(settings[.newNote] == nil)
        #expect(ShortcutSettings(defaults: defaults)[.togglePin] == Shortcut("n"), "Changes are saved")
        settings.set(AppCommand.togglePin.defaultShortcut, for: .togglePin)
        settings.set(Shortcut("n"), for: .newNote)
        #expect(!settings.isCustomized)
    }

    // MARK: Quick panel

    @Test func matchingPrefersWordsOverLooseLetters() throws {
        let match = TextMatch("mtn")
        #expect(match.score("Move to Notebook…") != nil)
        #expect(match.score("Move to Notebook…", allowsGaps: false) == nil)
        #expect(match.score("Bold") == nil)
        let cafe = TextMatch("cafe")
        #expect(cafe.score("Café notes") != nil)
        #expect(try #require(cafe.score("Café notes")) > #require(cafe.score("The best café")))
        #expect(try #require(TextMatch("notes caf").score("Café notes")) > 0, "Words can go in any order")
    }

    @Test func openPanelFindsTitlesThenTextThenOffersANewNote() throws {
        _ = try addNote("Pancakes", body: "flour")
        _ = try addNote("Shopping", body: "flour and pancake mix")
        model.createNotebook(named: "Pantry")
        #expect(titles("pan") == ["Pantry", "Pancakes", "Shopping", "New Note “pan”"])
        #expect(titles("").first == "Pancakes" || titles("").first == "Shopping")
        #expect(titles(">new note").first == "New Note")
    }

    @Test func movePanelPutsRecentNotebooksFirst() throws {
        for name in ["Alpha", "Beta", "Gamma"] { model.createNotebook(named: name) }
        model.sidebarSelection = .allNotes
        let id = try addNote("A")
        #expect(titles("", .move([id])) == ["Alpha", "Beta", "Gamma", "No Notebook"])
        let gamma = try #require(model.notebooks.first { $0.name == "Gamma" })
        model.perform(.move([id], notebookID: gamma.id))
        #expect(titles("", .move([id])) == ["Gamma", "Alpha", "Beta", "No Notebook"])
        #expect(titles("be", .move([id])) == ["Beta", "New Notebook “be”"])
    }

    @Test func movingToANewNotebookIsOneStep() throws {
        let id = try addNote("A")
        undoManager.removeAllActions()
        model.perform(.moveToNewNotebook([id], name: "Fresh"))
        #expect(model.notebooks.map(\.name) == ["Fresh"])
        #expect(model.currentNote?.notebookID == model.notebooks.first?.id)
        #expect(undoManager.undoActionName == "Move to Notebook")
        undoManager.undo()
        #expect(model.notebooks.isEmpty && model.currentNote?.notebookID == nil)
        #expect(!undoManager.canUndo)
        undoManager.redo()
        #expect(model.currentNote?.notebookID == model.notebooks.first?.id && model.notebooks.count == 1)
    }

    // MARK: Moving around

    @Test func backAndForwardFollowTheNotesOpened() throws {
        let ids = try ["A", "B", "C"].map { try addNote($0) }
        for id in ids { model.selectedNoteIDs = [id] }
        model.perform(.goBack)
        #expect(model.currentNote?.id == ids[1])
        model.perform(.goBack)
        #expect(model.currentNote?.id == ids[0])
        model.perform(.goForward)
        #expect(model.currentNote?.id == ids[1])
        model.moveToTrash([ids[2]])
        model.selectedNoteIDs = [ids[0]]
        #expect(!model.canGoForward, "Opening another note starts over")
    }

    @Test func commandsActOnTheSelectedNotes() throws {
        let first = try addNote("A"), second = try addNote("B")
        model.selectedNoteIDs = [first, second]
        model.perform(.togglePin)
        #expect(model.counts.pinned == 2)
        model.perform(.duplicateNote)
        #expect(Set(model.notes.map(\.title)) == ["A", "B", "A copy", "B copy"])
        #expect(model.selectedNoteIDs.count == 2 && !model.selectedNoteIDs.contains(first))
        model.perform(.moveToTrash)
        #expect(model.counts.trash == 2)
        #expect(!model.isEnabled(.bold) || model.currentNote != nil)
    }

    @Test func nextAndPreviousStopAtTheEnds() throws {
        let ids = try ["A", "B"].map { try addNote($0) }
        model.selectedNoteIDs = [ids[1]]
        model.perform(.previousNote)
        #expect(model.currentNote?.id == ids[1])
        model.perform(.nextNote)
        #expect(model.currentNote?.id == ids[0])
        model.perform(.nextNote)
        #expect(model.currentNote?.id == ids[0])
    }

    @Test func theLastNoteIsOpenAgainNextTime() throws {
        let id = try addNote("A")
        _ = try addNote("B")
        model.selectedNoteIDs = [id]
        #expect(try LibraryModel(location: library.location, defaults: defaults).currentNote?.id == id)
    }

    // MARK: Lists

    @Test func numbersBecomeConsecutive() {
        #expect(OrderedList.renumbered(["2. b", "1. a", "3. c"]) == ["1. b", "2. a", "3. c"])
        #expect(OrderedList.renumbered(["5. a", "\t1. x", "\t1. y", "9. b"]) == ["5. a", "\t1. x", "\t2. y", "6. b"])
        #expect(OrderedList.renumbered(["1. a", "- b", "1. c"]) == ["1. a", "- b", "1. c"])
    }
}
