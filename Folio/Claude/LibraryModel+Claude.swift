import AppKit

extension LibraryModel {
    var canAskClaude: Bool { currentNote != nil && currentNote?.trashedAt == nil }

    /// What a question would be about right now: the selected text, or else the whole note.
    var claudeContext: ClaudeContext? {
        guard let note = currentNote, note.trashedAt == nil else { return nil }
        if let selection = editor.selection, !selection.text.allSatisfy(\.isWhitespace) {
            return ClaudeContext(title: note.title, text: selection.text, selection: selection.range)
        }
        return ClaudeContext(title: note.title, text: note.body)
    }

    /// The answer that the shortcut would put in the note.
    var usableAnswer: ClaudeConversation.Turn? {
        guard canAskClaude, claude.isOpen, let id = currentNote?.id, let turn = claude.conversation(about: id).turns.last,
              !turn.isRunning, !turn.answer.isEmpty else { return nil }
        return turn
    }

    /// Opens the panel, or goes back to the note if it already has the keyboard.
    func toggleClaude() {
        if claude.isOpen, editor.focusedTextView == nil {
            closeClaude()
        } else {
            claude.open()
        }
    }

    func closeClaude() {
        claude.isOpen = false
        editor.focus()
    }

    func askClaude(_ question: String, action: ClaudeAction? = nil) {
        guard let note = currentNote, let context = claudeContext else { return }
        claude.open()
        guard claude.hasKey else { return }
        if action != nil, context.isEmpty {
            NSSound.beep()
            return
        }
        claude.conversation(about: note.id).ask(question, action: action, about: context, settings: claude.settings)
    }

    /// Puts an answer in the open note. Undo takes it back, like any other edit.
    func use(_ turn: ClaudeConversation.Turn, as destination: ClaudeDestination) {
        guard let note = currentNote, note.trashedAt == nil else { return }
        guard let placement = ClaudePlacement(turn.answer, as: destination, about: turn.context, in: NoteContent(note).document) else {
            errorMessage = "The selected text is not in the note anymore. You can still copy the answer or insert it."
            return
        }
        // What replaced a selection stays selected, so another action can follow.
        replaceText(
            in: placement.range, with: placement.text, named: "Claude’s Answer",
            isSelected: destination == .replacement && turn.context.selection != nil)
    }

    func createNote(from turn: ClaudeConversation.Turn) {
        let title = turn.action.map { "\($0.title): \(turn.context.title)" } ?? turn.question
        createNote(title: title, body: turn.answer, notebookID: currentNote?.notebookID)
    }
}
