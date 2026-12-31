import AppKit
import SwiftUI

/// Lets other views reach the editor, for example to move focus from the title to the body.
@MainActor
@Observable
final class EditorProxy {
    /// Whether the caret is in a table, so its commands make sense.
    fileprivate(set) var isInTable = false

    /// How much text is selected. Views that depend on the selection follow this.
    fileprivate(set) var selectedLength = 0

    @ObservationIgnored fileprivate(set) weak var textView: MarkdownTextView? {
        didSet {
            guard isWaitingForView, let textView else { return }
            isWaitingForView = false
            textView.requestFocus()
        }
    }
    @ObservationIgnored private var isWaitingForView = false

    /// The selected text, even while another view has the keyboard.
    var selection: (range: NSRange, text: String)? {
        guard selectedLength > 0, let textView else { return nil }
        let range = textView.selectedRange()
        return range.length > 0 ? (range, textView.text(in: range.location..<NSMaxRange(range))) : nil
    }

    /// Whether a character is half typed, such as an accent that waits for its letter.
    var isComposing: Bool { textView.map { ($0.tables.activeEditor ?? $0).hasMarkedText() } ?? false }

    /// The editor, if it has the keyboard focus.
    var focusedTextView: MarkdownTextView? { textView?.window?.firstResponder as? MarkdownTextView }

    /// The same, but also right when another view has the keyboard, such as the command palette.
    var hasCaretInTable: Bool {
        textView.map { $0.tables.position(atCharacter: $0.selectedRange().location) != nil } ?? false
    }

    func focus() {
        if let textView { textView.requestFocus() } else { isWaitingForView = true }
    }

    /// Runs an editing command as if it came from the menu bar.
    func perform(_ action: Selector) {
        guard let textView else { return }
        // Climbs the responder chain, because the window is the one that handles undo.
        if !focusedEditor(of: textView).tryToPerform(action, with: nil) { NSSound.beep() }
    }

    func perform(_ action: TableAction) {
        guard let textView else { return }
        _ = focusedEditor(of: textView)
        textView.tables.perform(action)
    }

    /// The editor itself, or the one of the table cell that has the caret.
    private func focusedEditor(of textView: MarkdownTextView) -> MarkdownTextView {
        if let cell = textView.tables.activeEditor { return cell }
        textView.requestFocus()
        textView.tables.enterAtCaret()
        return textView.tables.activeEditor ?? textView
    }
}

struct MarkdownEditor: NSViewRepresentable {
    let noteID: String
    let title: String
    let text: String
    var isEditable: Bool
    var allowsCheckingTasks = true
    var theme: EditorTheme
    var options = EditorOptions()
    var highlightedTerms: [String]
    let images: ImageCache
    let proxy: EditorProxy
    var restoredEdit: RestoredEdit?
    /// Called when Escape is pressed.
    var onExit: () -> Void = {}
    var onChange: (_ title: String, _ body: String, _ edit: TextEdit) -> Void
    var onError: (Error) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = MarkdownTextView(images: images)
        textView.delegate = context.coordinator
        textView.theme = theme
        textView.onFilesReceived = { [coordinator = context.coordinator] in coordinator.storeFiles($0) }
        textView.onTableFocus = { [proxy] in proxy.isInTable = $0 }
        textView.onExit = { [coordinator = context.coordinator] in coordinator.parent.onExit() }
        textView.onImageReceived = { [coordinator = context.coordinator] in coordinator.storeImage($0, fileExtension: $1) }

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Palette.page
        scrollView.documentView = textView
        proxy.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MarkdownTextView else { return }
        let coordinator = context.coordinator
        coordinator.parent = self
        proxy.textView = textView
        textView.isEditable = isEditable
        textView.allowsCheckingTasks = allowsCheckingTasks
        textView.options = options
        textView.theme = theme

        let isNewNote = coordinator.loadedNoteID != noteID
        let isOutdated = textView.noteBody != text || textView.noteTitle != MarkdownTextView.singleLine(title)
        if isNewNote {
            coordinator.loadedNoteID = noteID
            textView.load(title: title, body: text)
        } else if isOutdated && !textView.hasMarkedText() {
            coordinator.isUpdating = true
            textView.update(title: title, body: text)
            coordinator.isUpdating = false
        }
        if isNewNote || coordinator.highlightedTerms != highlightedTerms {
            coordinator.highlightedTerms = highlightedTerms
            textView.highlight(highlightedTerms, scrollsToFirst: isNewNote)
        }
        if let restoredEdit, restoredEdit.noteID == noteID, restoredEdit != coordinator.shownEdit {
            coordinator.shownEdit = restoredEdit
            textView.reveal(restoredEdit.changed, selecting: restoredEdit.selection)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        var loadedNoteID: String?
        var highlightedTerms: [String] = []
        var shownEdit: RestoredEdit?
        /// Set while the text is being replaced with what the library has, which is not an edit.
        var isUpdating = false

        init(parent: MarkdownEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? MarkdownTextView, !textView.hasMarkedText() else { return }
            let edit = textView.finishEdit()
            if !isUpdating { parent.onChange(textView.noteTitle, textView.noteBody, edit) }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? MarkdownTextView else { return }
            textView.selectionDidChange()
            let length = textView.selectedRange().length
            guard parent.proxy.textView === textView, parent.proxy.selectedLength != length else { return }
            parent.proxy.selectedLength = length
        }

        func textView(
            _ textView: NSTextView,
            willChangeSelectionFromCharacterRange old: NSRange,
            toCharacterRange new: NSRange
        ) -> NSRange {
            guard new.length == 0, let textView = textView as? MarkdownTextView, !textView.hasMarkedText() else { return new }
            return NSRange(location: textView.visibleCaretLocation(new.location, movingFrom: old.location), length: 0)
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let destination = link as? String else { return false }
            let store = parent.images.store
            guard let url = store.url(forMarkdownPath: destination) ?? URL(string: destination) else { return false }
            return NSWorkspace.shared.open(url)
        }

        func storeFiles(_ urls: [URL]) -> [String] {
            urls.compactMap { url in
                do {
                    let name = try parent.images.store.save(Data(contentsOf: url), fileExtension: url.pathExtension)
                    return AttachmentStore.markdown(forStoredName: name, originalName: url.lastPathComponent)
                } catch {
                    parent.onError(error)
                    return nil
                }
            }
        }

        func storeImage(_ data: Data, fileExtension: String) -> String? {
            do {
                let name = try parent.images.store.save(data, fileExtension: fileExtension)
                return AttachmentStore.markdown(forStoredName: name, originalName: "Image")
            } catch {
                parent.onError(error)
                return nil
            }
        }
    }
}
