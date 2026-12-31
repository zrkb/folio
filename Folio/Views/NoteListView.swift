import SwiftUI
import UniformTypeIdentifiers

/// A note being dragged from the list to a notebook.
struct DraggedNote: Codable, Transferable {
    let id: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .folioNote)
    }
}

extension UTType {
    static let folioNote = UTType(exportedAs: "la.felixaya.folio.note")
}

struct NoteListView: View {
    @Environment(LibraryModel.self) private var model
    @InterfaceMetrics private var metrics
    @FocusState private var isListFocused: Bool
    @AppStorage(ListOptions.previewLinesKey) private var previewLines = ListOptions.defaultPreviewLines
    @State private var idsBeingDeleted: Set<String> = []

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                list.onChange(of: model.selectedNoteIDs) { _, ids in
                    // Only moves if the note is out of sight, such as after an undo or when it was opened by name.
                    if ids.count == 1, let id = ids.first { proxy.scrollTo(id) }
                }
            }
        }
        .background(Color(\.list))
        .clipped()
        .confirmationDialog(
            idsBeingDeleted.count == 1 ? "Delete this note permanently?" : "Delete \(idsBeingDeleted.count) notes permanently?",
            isPresented: Binding { !idsBeingDeleted.isEmpty } set: { if !$0 { idsBeingDeleted = [] } }
        ) {
            Button("Delete Permanently", role: .destructive) { model.deletePermanently(idsBeingDeleted) }
        } message: {
            Text("You can undo this only until you quit Folio.")
        }
    }

    private var list: some View {
        @Bindable var model = model
        return List(selection: $model.selectedNoteIDs) {
            ForEach(model.notes) { note in
                NoteRow(note: note, isSelected: model.selectedNoteIDs.contains(note.id), showsNotebook: showsNotebooks)
                    .draggable(DraggedNote(id: note.id))
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .drawsOwnSelection()
            }
        }
            .listStyle(.plain)
            .focused($isListFocused)
            .onAppear { isListFocused = true }
            .onChange(of: model.listFocusRequests) { isListFocused = true }
            .onKeyPress(.return) {
                guard let id = model.currentNote?.id else { return .ignored }
                model.open(id)
                return .handled
            }
            .onCopyCommand { model.copiedNotes() }
            .scrollContentBackground(.hidden)
            // Cancels the margin of the list, so the text of the rows lines up with the title. The trailing one stays,
            // because the scroller is there.
            .padding(.leading, -8)
            // The list measures its rows only once.
            .id("\(metrics.size) \(previewLines)")
            .contextMenu(forSelectionType: String.self) { ids in
                if !ids.isEmpty { actions(for: ids) }
            }
            .onDeleteCommand { delete(model.selectedNoteIDs) }
            .overlay { if model.notes.isEmpty { emptyState } }
    }

    private var showsNotebooks: Bool {
        if case .notebook = model.sidebarSelection { false } else { true }
    }

    private var header: some View {
        @Bindable var model = model
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(model.selectionTitle)
                .font(metrics.font(6, .semibold))
                .foregroundStyle(Color(\.text))
                .lineLimit(1)
            Text(model.notes.count, format: .number)
                .font(metrics.font())
                .monospacedDigit()
                .foregroundStyle(Color(\.mutedText))
                .accessibilityLabel(noteCount(model.notes.count))
            Spacer(minLength: 4)
            Menu("Sort", systemImage: "line.3.horizontal.decrease") {
                Picker("Sort By", selection: $model.sortOrder) {
                    ForEach(NoteSortOrder.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            }
            .iconMenu()
            .help("Sort notes")
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    // MARK: Actions

    private func delete(_ ids: Set<String>) {
        if model.sidebarSelection == .trash { idsBeingDeleted = ids } else { model.moveToTrash(ids) }
    }

    @ViewBuilder
    private func actions(for ids: Set<String>) -> some View {
        if model.sidebarSelection == .trash {
            Button("Restore") { model.restore(ids) }
            Button("Delete Permanently…", role: .destructive) { idsBeingDeleted = ids }
        } else {
            let isPinned = model.notes.filter { ids.contains($0.id) }.allSatisfy(\.isPinned)
            Button(isPinned ? "Unpin" : "Pin") { model.setPinned(!isPinned, ids: ids) }
            Menu("Move to Notebook") { NotebookChoices(ids: ids) }
            Button("Duplicate") { model.duplicate(ids) }
            Menu("Copy As") {
                Button("Text") { model.copyNotes(ids) }
                Button("Markdown") { model.copyNotes(ids, asMarkdown: true) }
            }
            Button("Export…") { ExportPanels.export(model.loadedNotes(ids), named: "Folio Notes", from: model) }
            Divider()
            Button("Move to Trash", role: .destructive) { model.moveToTrash(ids) }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.isSearching {
            ContentUnavailableView.search(text: model.searchText)
        } else if model.isLibraryEmpty {
            ContentUnavailableView {
                Label("No Notes Yet", systemImage: "note.text")
            } description: {
                Text("Write your first note, or bring your notes from an evernote-backup file.")
            } actions: {
                Button("New Note") { model.createNote() }
                Button("Import Evernote Backup…") { LibraryPanels.importEvernoteBackup(into: model) }
            }
        } else {
            ContentUnavailableView("Nothing Here", systemImage: "tray", description: Text("\(model.selectionTitle) is empty."))
        }
    }
}

/// Menu items that move notes to a notebook, shared by the list and the editor.
struct NotebookChoices: View {
    @Environment(LibraryModel.self) private var model
    let ids: Set<String>

    var body: some View {
        Button("No Notebook") { model.move(ids, toNotebook: nil) }
        Divider()
        ForEach(model.notebooks) { notebook in
            Button(notebook.name) { model.move(ids, toNotebook: notebook.id) }
        }
    }
}

/// Date and notebook on top, then the title and the start of the text next to a thumbnail.
private struct NoteRow: View {
    @Environment(LibraryModel.self) private var model
    @InterfaceMetrics private var metrics
    @AppStorage(ListOptions.previewLinesKey) private var previewLines = ListOptions.defaultPreviewLines
    @AppStorage(ListOptions.showsThumbnailsKey) private var showsThumbnails = true
    @State private var isHovering = false
    let note: NoteSummary
    let isSelected: Bool
    let showsNotebook: Bool

    var body: some View {
        let height = metrics.scaled(ListOptions.textHeight(previewLines: previewLines))
        let side = min(height, metrics.scaled(70))
        return VStack(spacing: previewLines == 0 ? 4 : 8) {
            details.frame(height: metrics.scaled(16))
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(note.title.isEmpty ? "Untitled" : note.title)
                        .font(metrics.font(0, .semibold))
                        .foregroundStyle(Color(\.text))
                        .lineLimit(previewLines < 2 ? 1 : 2)
                        .layoutPriority(1)
                    if previewLines > 0 {
                        Text(note.snippet)
                            .font(metrics.font())
                            .foregroundStyle(Color(\.mutedText))
                            .lineLimit(previewLines)
                    }
                }
                .lineSpacing(metrics.scaled(3))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if showsThumbnails, let cover = note.coverAttachment, let thumbnail = model.images.thumbnail(for: cover) {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: side, height: side)
                        .clipShape(.rect(cornerRadius: 4))
                        .accessibilityHidden(true)
                }
            }
            .frame(height: height)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, previewLines == 0 ? 9 : 13)
        .background(isSelected ? Color(\.page) : isHovering ? Color(\.hover) : .clear, in: .rect(cornerRadius: 8))
        .overlay {
            if isSelected { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(\.selectionOutline)) }
        }
        .overlay(alignment: .bottom) {
            if !isSelected && !isHovering { Color(\.separator).frame(height: 1).padding(.horizontal, 16) }
        }
        .padding(.leading, 4)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
    }

    private var details: some View {
        HStack(spacing: 6) {
            Text(Self.dateText(note.updatedAt)).layoutPriority(1)
            if showsNotebook, let notebook = model.notebookName(note.notebookID) {
                Circle().frame(width: 2, height: 2).accessibilityHidden(true)
                Text(notebook)
            }
            Spacer(minLength: 4)
            if note.openTaskCount + note.doneTaskCount > 0 {
                Label("\(note.doneTaskCount)/\(note.openTaskCount + note.doneTaskCount)", systemImage: "checkmark.circle")
                    .labelIconToTitleSpacing(3)
                    .monospacedDigit()
                    .accessibilityLabel("\(note.doneTaskCount) of \(note.openTaskCount + note.doneTaskCount) tasks done")
            }
            if note.isPinned { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
        }
        .font(metrics.font(-1, .medium))
        .foregroundStyle(Color(\.mutedText))
        .lineLimit(1)
    }

    private static func dateText(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        let age = now.timeIntervalSince(date)
        if age < 60 { return "Just now" }
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
        }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return date.formatted(.dateTime.day().month()) }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
