import SwiftUI

struct AppCommands: Commands {
    let model: LibraryModel?

    var body: some Commands {
        TextEditingCommands()

        CommandGroup(replacing: .newItem) { items(.newNote, .newChecklist, .newNotebook) }
        CommandGroup(replacing: .importExport) {
            items(.importEvernote)
            Divider()
            items(.exportNotes, .exportAll)
            Divider()
            items(.showLibrary)
        }
        CommandGroup(replacing: .printItem) { items(.printNotes) }
        CommandGroup(replacing: .sidebar) {
            items(.toggleReading)
            Divider()
            items(.toggleSidebar, .toggleNoteList, .toggleFormatBar, .toggleSyntax)
            Divider()
            items(.biggerText, .smallerText)
        }
        CommandMenu("Format") {
            items(.bold, .italic, .underline, .strikethrough, .highlight, .code, .link)
            Divider()
            items(.heading1, .heading2, .heading3, .body)
            Divider()
            items(.checklist, .toggleTask, .bulletedList, .numberedList, .quote)
            Divider()
            Menu("Insert") { items(.insertTable, .insertCodeBlock, .insertDivider, .insertAttachment) }
            Menu("Table") {
                ForEach(TableAction.menuGroups, id: \.self) { group in
                    Section {
                        ForEach(group.compactMap { AppCommand(rawValue: $0.rawValue) }) { CommandButton(command: $0, model: model) }
                    }
                }
            }
            Divider()
            items(.moveLineUp, .moveLineDown)
        }
        CommandMenu("Note") {
            items(.moveToNotebook, .togglePin, .duplicateNote, .copyAsMarkdown)
            Divider()
            items(.moveToTrash)
        }
        CommandMenu("Claude") {
            items(.askClaude, .useClaudeAnswer)
            Divider()
            items(.summarize, .findTasks, .continueWriting)
            Divider()
            items(.improveWriting, .fixGrammar, .shorten, .translate)
        }
        CommandMenu("Go") {
            items(.openQuickly, .commandPalette, .searchNotes)
            Divider()
            items(.previousNote, .nextNote, .goBack, .goForward)
            Divider()
            items(.showAllNotes, .showTasks, .showPinned, .showTrash)
        }
    }

    private func items(_ commands: AppCommand...) -> some View {
        ForEach(commands) { CommandButton(command: $0, model: model) }
    }
}

/// Menu item of a command, with its current shortcut.
struct CommandButton: View {
    let command: AppCommand
    let model: LibraryModel?

    var body: some View {
        Button(title, systemImage: command.systemImage) { run() }
            .keyboardShortcut(ShortcutSettings.shared[command]?.keyboardShortcut)
    }

    private var title: String {
        command == .toggleReading && model?.isReading == true ? "Edit Note" : command.title
    }

    private func run() {
        // Editing shortcuts must not change a note while the user types somewhere else, such as in the search field.
        if command.isAboutText, (NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor == true {
            NSSound.beep()
        } else {
            model?.perform(command)
        }
    }
}

@MainActor
enum LibraryPanels {
    static func importEvernoteBackup(into model: LibraryModel) {
        let panel = NSOpenPanel()
        panel.message = "Choose a database created by evernote-backup (.db)"
        panel.prompt = "Import"
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.importEvernoteBackup(from: url) }
    }
}
