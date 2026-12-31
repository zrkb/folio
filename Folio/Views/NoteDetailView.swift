import SwiftUI

struct NoteDetailView: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        Group {
            if let note = model.currentNote {
                NoteEditorView(note: note)
            } else if model.selectedNoteIDs.count > 1 {
                ContentUnavailableView(
                    "\(model.selectedNoteIDs.count) Notes Selected", systemImage: "square.stack",
                    description: Text("Drag them to a notebook, or right-click for more actions."))
            } else {
                ContentUnavailableView("No Note Selected", systemImage: "note.text")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(\.page))
    }
}

private struct NoteEditorView: View {
    @Environment(LibraryModel.self) private var model
    @Typography private var theme
    @AppStorage(WindowPart.formatBarKey) private var showsFormatBar = true
    @AppStorage(EditorOptions.showsAllSyntaxKey) private var showsAllSyntax = false
    @AppStorage(EditorOptions.checksSpellingKey) private var checksSpelling = true
    private var proxy: EditorProxy { model.editor }
    @State private var isShowingInfo = false
    let note: Note

    private var isTrashed: Bool { note.trashedAt != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            if isTrashed {
                trashBanner
            } else if !model.isReading {
                if showsFormatBar { FormatBar(proxy: proxy) } else { Color(\.separator).frame(height: 1) }
            }
            MarkdownEditor(
                noteID: note.id,
                title: note.title,
                text: note.body,
                isEditable: !isTrashed && !model.isReading,
                allowsCheckingTasks: !isTrashed,
                theme: theme,
                options: EditorOptions(
                    accent: LookSettings.shared.accent, showsAllSyntax: showsAllSyntax, checksSpelling: checksSpelling),
                highlightedTerms: NoteDatabase.searchTerms(in: model.searchText),
                images: model.images,
                proxy: proxy,
                restoredEdit: model.restoredEdit,
                onExit: { model.focusList() },
                onChange: { model.updateContent(title: $0, body: $1, edit: $2) },
                onError: { model.errorMessage = $0.localizedDescription }
            )
            .frame(minHeight: 120)
            if model.claude.isOpen, !isTrashed { ClaudePanel(noteID: note.id) }
        }
        .onChange(of: model.noteAwaitingFocus, initial: true) { focusNewNote() }
        .onChange(of: note.id) { focusNewNote() }
    }

    private var trashBanner: some View {
        HStack {
            Label("This note is in the trash.", systemImage: "trash")
            Spacer()
            Button("Restore") { model.restore([note.id]) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(\.block))
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button {
                model.quickPanel = .move([note.id])
            } label: {
                Label(model.notebookName(note.notebookID) ?? "No Notebook", systemImage: "book.closed")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(\.mutedText))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Move to another notebook")
            .disabled(isTrashed)
            Spacer()
            Text("Edited \(note.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.system(size: 12))
                .foregroundStyle(Color(\.mutedText))
                .lineLimit(1)
                .padding(.trailing, 6)
            Button(
                model.isReading ? "Edit" : "Reading View", systemImage: model.isReading ? "pencil" : "eye"
            ) { model.isReading.toggle() }
                .buttonStyle(IconButtonStyle())
                .help(model.isReading ? "Edit the note (⌘R)" : "Reading view: no Markdown symbols, no accidental edits (⌘R)")
                .disabled(isTrashed)
            Button("Ask Claude", systemImage: "sparkles") { model.claude.isOpen ? model.closeClaude() : model.claude.open() }
                .buttonStyle(IconButtonStyle())
                .help("Ask Claude about this note (\(ShortcutSettings.shared[.askClaude]?.label ?? "no shortcut"))")
                .disabled(isTrashed)
            Button("Note Info", systemImage: "info.circle") { isShowingInfo.toggle() }
                .buttonStyle(IconButtonStyle())
                .help("Note info")
                .popover(isPresented: $isShowingInfo, arrowEdge: .bottom) { NoteInfoView(note: note) }
            Menu("More", systemImage: "ellipsis") {
                Button(note.isPinned ? "Unpin" : "Pin", systemImage: note.isPinned ? "pin.slash" : "pin") {
                    model.setPinned(!note.isPinned, ids: [note.id])
                }
                Button("Move to Notebook…", systemImage: "book.closed") { model.quickPanel = .move([note.id]) }
                Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate([note.id]) }
                Divider()
                Button("Export…", systemImage: "square.and.arrow.up") {
                    ExportPanels.export(model.loadedNotes([note.id]), named: note.title, from: model)
                }
                Button("Print…", systemImage: "printer") { ExportPanels.print(model.loadedNotes([note.id]), from: model) }
                Divider()
                Button("Move to Trash", systemImage: "trash", role: .destructive) { model.moveToTrash([note.id]) }
            }
            .iconMenu()
            .help("More")
            .disabled(isTrashed)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .frame(height: 44)
    }

    private func focusNewNote() {
        guard model.noteAwaitingFocus == note.id else { return }
        model.noteAwaitingFocus = nil
        proxy.focus()
    }
}

/// Statistics and dates of a note.
private struct NoteInfoView: View {
    private static let wordsPerMinute = 230

    @Environment(LibraryModel.self) private var model
    let note: Note

    var body: some View {
        let text = MarkdownText.plainText(note.body)
        let wordCount = Self.wordCount(text)
        VStack(alignment: .leading, spacing: 14) {
            Grid(horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow {
                    statistic(wordCount.formatted(), "Words")
                    statistic(text.count { !$0.isNewline }.formatted(), "Characters")
                    statistic("\(max(1, wordCount / Self.wordsPerMinute)) min", "Read time")
                }
            }
            Divider()
            LabeledContent("Notebook", value: model.notebookName(note.notebookID) ?? "None")
            LabeledContent("Modified", value: note.updatedAt.formatted(date: .abbreviated, time: .shortened))
            LabeledContent("Created", value: note.createdAt.formatted(date: .abbreviated, time: .shortened))
        }
        .padding(18)
        .frame(width: 290)
    }

    private func statistic(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private static func wordCount(_ text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in count += 1 }
        return count
    }
}
