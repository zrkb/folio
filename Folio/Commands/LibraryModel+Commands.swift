import AppKit

extension LibraryModel {
    /// Notes that a command acts on: what is selected in the list.
    private var hasSelection: Bool { !selectedNoteIDs.isEmpty }
    private var isInTrash: Bool { sidebarSelection == .trash }

    func isEnabled(_ command: AppCommand) -> Bool {
        switch command {
        case .copyAsMarkdown, .exportNotes, .printNotes: hasSelection
        case _ where command.isAboutText:
            currentNote != nil && currentNote?.trashedAt == nil && !isReading
                && (command.tableAction == nil || editor.hasCaretInTable)
        case .moveToNotebook, .togglePin, .duplicateNote, .moveToTrash: hasSelection && !isInTrash
        case .toggleReading: currentNote != nil && !isInTrash
        case .goBack: canGoBack
        case .goForward: canGoForward
        case .useClaudeAnswer: usableAnswer != nil
        case .askClaude: canAskClaude
        case _ where command.claudeAction != nil: canAskClaude
        case .exportAll: !isLibraryEmpty
        default: true
        }
    }

    func perform(_ command: AppCommand) {
        guard isEnabled(command) else {
            NSSound.beep()
            return
        }
        switch command {
        case .copyAsMarkdown: copySelection(asMarkdown: true)
        case _ where command.tableAction != nil: command.tableAction.map { editor.perform($0) }
        case _ where command.editorAction != nil: command.editorAction.map { editor.perform($0) }
        case .askClaude: toggleClaude()
        case .useClaudeAnswer: usableAnswer.map { use($0, as: $0.destination) }
        case _ where command.claudeAction != nil:
            command.claudeAction.map { askClaude($0.title, action: $0) }
        case .newNote: createNote()
        case .newChecklist: createNote(withTask: true)
        case .newNotebook: isNamingNotebook = true
        case .importEvernote: LibraryPanels.importEvernoteBackup(into: self)
        case .exportNotes: ExportPanels.export(loadedNotes(selectedNoteIDs), named: "Folio Notes", from: self)
        case .exportAll: ExportPanels.export(notes(in: .allNotes), named: "Folio Export", from: self)
        case .printNotes: ExportPanels.print(loadedNotes(selectedNoteIDs), from: self)
        case .showLibrary: NSWorkspace.shared.activateFileViewerSelecting([location.database])
        case .moveToNotebook: quickPanel = .move(selectedNoteIDs)
        case .togglePin:
            setPinned(!notes.filter { selectedNoteIDs.contains($0.id) }.allSatisfy(\.isPinned), ids: selectedNoteIDs)
        case .duplicateNote: duplicate(selectedNoteIDs)
        case .moveToTrash: moveToTrash(selectedNoteIDs)
        case .openQuickly: quickPanel = .open
        case .commandPalette: quickPanel = .commands
        case .searchNotes: focusSearch()
        case .previousNote: selectNote(offsetBy: -1)
        case .nextNote: selectNote(offsetBy: 1)
        case .goBack: goBack()
        case .goForward: goForward()
        case .showAllNotes: show(.allNotes)
        case .showTasks: show(.openTasks)
        case .showPinned: show(.pinned)
        case .showTrash: show(.trash)
        case .toggleReading: isReading.toggle()
        case .toggleSidebar: WindowPart.toggle(WindowPart.sidebarKey)
        case .toggleNoteList: WindowPart.toggle(WindowPart.noteListKey)
        case .toggleFormatBar: WindowPart.toggle(WindowPart.formatBarKey)
        case .toggleSyntax:
            let defaults = UserDefaults.standard, key = EditorOptions.showsAllSyntaxKey
            defaults.set(!defaults.bool(forKey: key), forKey: key)
        case .biggerText: Self.changeFontSize(by: 1)
        case .smallerText: Self.changeFontSize(by: -1)
        default: break
        }
    }

    /// Copies what is selected in the editor if it is being used, or else the notes selected in the list.
    func copySelection(asMarkdown: Bool) {
        if let textView = editor.focusedTextView, textView.selectedRange().length > 0 {
            textView.copyAsMarkdown(nil)
        } else {
            copyNotes(selectedNoteIDs, asMarkdown: asMarkdown)
        }
    }

    func copyNotes(_ ids: Set<String>, asMarkdown: Bool = false) {
        copiedText(of: ids)?.write(to: .general, asMarkdown: asMarkdown)
    }

    /// The selected notes, for the Copy command of the list.
    func copiedNotes() -> [NSItemProvider] {
        copiedText(of: selectedNoteIDs).map { [$0.itemProvider(asMarkdown: CopyFormat.current == .markdown)] } ?? []
    }

    func copiedText(of ids: Set<String>) -> CopiedText? {
        CopiedText(notes: loadedNotes(ids))
    }

    private static func changeFontSize(by step: Double) {
        let defaults = UserDefaults.standard, range = Typography.fontSizes
        let size = defaults.object(forKey: Typography.fontSizeKey) as? Double ?? Double(EditorTheme().fontSize)
        defaults.set(min(max(size + step, range.lowerBound), range.upperBound), forKey: Typography.fontSizeKey)
    }
}
