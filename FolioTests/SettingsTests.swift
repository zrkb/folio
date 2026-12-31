import AppKit
import Testing
@testable import Folio

@MainActor
struct SettingsTests {
    @Test func formatBarButtonsAreRemembered() throws {
        var buttons = FormatBarButtons.standard
        buttons[.insertTable] = true
        buttons[.bold] = false
        let restored = try #require(FormatBarButtons(rawValue: buttons.rawValue + " removedInTheFuture"))
        #expect(restored == buttons)
        #expect(restored.groups.first?.first == .italic)
        #expect(FormatBarButtons(commands: []).groups.isEmpty)
        #expect(FormatBarButtons.choices.joined().allSatisfy { $0.editorAction != nil })
    }

    @Test func systemShortcutsCannotBeTaken() {
        #expect(Shortcut("c").isReserved)
        #expect(Shortcut("z", [.shift, .command]).isReserved)
        #expect(AppCommand.allCases.allSatisfy { $0.defaultShortcut?.isReserved != true })
    }

    @Test func hiddenPartsComeBack() throws {
        let defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        WindowPart.toggle(WindowPart.noteListKey, in: defaults)
        #expect(!defaults.bool(forKey: WindowPart.noteListKey))
        WindowPart.toggle(WindowPart.noteListKey, in: defaults)
        #expect(defaults.bool(forKey: WindowPart.noteListKey))
    }

    @Test func notesCanOpenInReadingView() throws {
        let library = try TemporaryLibrary()
        let defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        let database = try library.database()
        let first = try database.createNote(title: "A", notebookID: nil), second = try database.createNote(title: "B", notebookID: nil)
        defaults.set(true, forKey: LibraryModel.opensInReadingViewKey)
        let model = try LibraryModel(location: library.location, defaults: defaults)
        #expect(model.isReading)
        model.isReading = false
        model.selectedNoteIDs = [model.currentNote?.id == first.id ? second.id : first.id]
        #expect(model.isReading)
        model.createNote()
        #expect(!model.isReading, "A new note is for writing")
    }
}
