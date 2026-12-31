import SwiftUI

struct SidebarView: View {
    @Environment(LibraryModel.self) private var model
    @InterfaceMetrics private var metrics
    @AppStorage("sidebarShowsNotebooks") private var showsNotebooks = true
    @AppStorage("sidebarShowsTags") private var showsTags = true
    @AppStorage(WindowPart.tasksKey) private var hasTasks = true
    @AppStorage(WindowPart.pinnedKey) private var hasPinned = true
    @AppStorage(WindowPart.tagSectionKey) private var hasTags = true
    @AppStorage(WindowPart.countsKey) private var hasCounts = true
    @FocusState private var isSearchFocused: Bool
    @State private var expandedTags: Set<String> = []
    @State private var notebookBeingRenamed: Notebook?
    @State private var notebookBeingDeleted: Notebook?
    @State private var isEmptyingTrash = false
    @State private var name = ""

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 10) {
            searchField
            newNoteButtons
            ScrollView {
                VStack(spacing: 1) { rows }
                    .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, 10)
        .alert("New Notebook", isPresented: $model.isNamingNotebook) {
            TextField("Name", text: $name)
            Button("Create") { model.createNotebook(named: name) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Notebook", isPresented: isPresenting($notebookBeingRenamed), presenting: notebookBeingRenamed) { notebook in
            TextField("Name", text: $name)
            Button("Rename") { model.renameNotebook(notebook.id, to: name) }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.isNamingNotebook) { if model.isNamingNotebook { name = "" } }
        .confirmationDialog(
            "Delete “\(notebookBeingDeleted?.name ?? "")”?",
            isPresented: isPresenting($notebookBeingDeleted), presenting: notebookBeingDeleted
        ) { notebook in
            Button("Delete Notebook", role: .destructive) { model.deleteNotebook(notebook.id) }
        } message: { notebook in
            Text(notebook.noteCount == 0 ? "It is empty." : "What it has (\(noteCount(notebook.noteCount))) stays in Notes.")
        }
        .confirmationDialog("Empty the trash?", isPresented: $isEmptyingTrash) {
            Button("Delete \(noteCount(model.counts.trash))", role: .destructive) { model.emptyTrash() }
        } message: {
            Text("These notes will be deleted permanently. You can undo this only until you quit Folio.")
        }
    }

    // MARK: Search and new notes

    private var searchField: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(\.mutedText))
            TextField("Search", text: $model.searchText)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .onSubmit { model.openFirstResult() }
                .onKeyPress(.downArrow) {
                    model.openFirstResult()
                    return .handled
                }
                .onExitCommand { if model.searchText.isEmpty { model.focusList() } else { model.searchText = "" } }
            if model.searchText.isEmpty {
                Text("⌘K").font(metrics.font(-1)).foregroundStyle(Color(\.mutedText)).accessibilityHidden(true)
            } else {
                Button("Clear Search", systemImage: "xmark.circle.fill") { model.searchText = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(\.mutedText))
            }
        }
        .font(metrics.font())
        .padding(.horizontal, 10)
        .frame(height: metrics.scaled(36))
        .background(Color(\.hover), in: .rect(cornerRadius: 8))
        .overlay {
            if isSearchFocused { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(\.selectionOutline)) }
        }
        .onChange(of: model.searchFocusRequests, initial: true) { if model.searchFocusRequests > 0 { isSearchFocused = true } }
    }

    private var newNoteButtons: some View {
        HStack(spacing: 8) {
            Button { model.createNote() } label: {
                Label("Note", systemImage: "square.and.pencil")
                    .font(metrics.font(0, .semibold))
                    .foregroundStyle(Color(\.onAccent))
                    .padding(.horizontal, 14)
                    .frame(height: metrics.scaled(34))
                    .background(Color(\.accent), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("New note (⌘N)")
            Button { model.createNote(withTask: true) } label: {
                circle("checkmark.circle", color: Color(\.link))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New Checklist")
            .help("New checklist")
            Menu {
                Button("New Notebook…", systemImage: "book.closed", action: startNamingNotebook)
                Divider()
                Button("Import Evernote Backup…", systemImage: "square.and.arrow.down") {
                    LibraryPanels.importEvernoteBackup(into: model)
                }
                Button("Export All Notes…", systemImage: "square.and.arrow.up") { model.perform(.exportAll) }
            } label: {
                circle("ellipsis", color: Color(\.text))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("More")
            .help("More")
            Spacer(minLength: 0)
        }
    }

    private func circle(_ systemImage: String, color: Color) -> some View {
        Image(systemName: systemImage)
            .font(metrics.font(1))
            .foregroundStyle(color)
            .frame(width: metrics.scaled(34), height: metrics.scaled(34))
            .overlay { Circle().strokeBorder(Color(\.panelBorder)) }
            .contentShape(.circle)
    }

    // MARK: Rows

    @ViewBuilder
    private var rows: some View {
        row("Notes", "note.text", .allNotes, count: model.counts.allNotes)
        if hasTasks { row("To-Do", "checkmark.circle", .openTasks, count: model.counts.openTasks) }
        if hasPinned {
            row("Pinned", "pin", .pinned, count: model.counts.pinned)
                .dropDestination(for: DraggedNote.self) { dragged, _ in
                    model.setPinned(true, ids: model.draggedNotes(dragged.map(\.id)))
                    return true
                }
        }
        gap
        SidebarRow(title: "Notebooks", systemImage: "book.closed", isExpanded: $showsNotebooks) { showsNotebooks.toggle() }
            .contextMenu { Button("New Notebook…", action: startNamingNotebook) }
        if showsNotebooks {
            ForEach(model.notebooks, content: notebookRow)
            SidebarRow(
                title: "New Notebook", systemImage: "plus", level: 1, color: Color(\.accent), action: startNamingNotebook)
        }
        if hasTags, !model.tags.isEmpty {
            SidebarRow(title: "Tags", systemImage: "tag", isExpanded: $showsTags) { showsTags.toggle() }
            if showsTags {
                ForEach(visibleTags, id: \.node.path) { tag in tagRow(tag.node, level: tag.level + 1) }
            }
        }
        gap
        row("Trash", "trash", .trash, count: model.counts.trash)
            .dropDestination(for: DraggedNote.self) { dragged, _ in
                model.moveToTrash(model.draggedNotes(dragged.map(\.id)))
                return true
            }
            .contextMenu {
                Button("Empty Trash…", role: .destructive) { isEmptyingTrash = true }
                    .disabled(model.counts.trash == 0)
            }
    }

    private var gap: some View {
        Color.clear.frame(height: 12).accessibilityHidden(true)
    }

    private func notebookRow(_ notebook: Notebook) -> some View {
        row(notebook.name, "book.closed", .notebook(notebook.id), count: notebook.noteCount, level: 1)
            .contextMenu {
                Button("Rename…") {
                    name = notebook.name
                    notebookBeingRenamed = notebook
                }
                exportButton(for: .notebook(notebook.id), named: notebook.name, count: notebook.noteCount)
                Button("Delete…", role: .destructive) { notebookBeingDeleted = notebook }
            }
            .dropDestination(for: DraggedNote.self) { dragged, _ in
                model.dropped(dragged.map(\.id), onNotebook: notebook.id)
                return true
            }
    }

    private func tagRow(_ tag: TagNode, level: Int) -> some View {
        row(
            tag.name, "tag", .tag(tag.path), count: tag.noteCount, level: level,
            isExpanded: tag.children.isEmpty ? nil : isExpanded(tag))
            .contextMenu { exportButton(for: .tag(tag.path), named: tag.name, count: tag.noteCount) }
    }

    private func exportButton(for item: SidebarItem, named name: String, count: Int) -> some View {
        Button("Export Notes…") { ExportPanels.export(model.notes(in: item), named: name, from: model) }
            .disabled(count == 0)
    }

    private func row(
        _ title: String, _ systemImage: String, _ item: SidebarItem, count: Int, level: Int = 0, isExpanded: Binding<Bool>? = nil
    ) -> some View {
        SidebarRow(
            title: title, systemImage: systemImage, count: hasCounts ? count : nil, level: level,
            isSelected: model.sidebarSelection == item, isExpanded: isExpanded
        ) { model.sidebarSelection = item }
    }

    private func startNamingNotebook() { model.isNamingNotebook = true }

    // MARK: Tags

    /// Tags whose parents are all expanded, in display order.
    private var visibleTags: [(node: TagNode, level: Int)] {
        func flatten(_ nodes: [TagNode], level: Int) -> [(node: TagNode, level: Int)] {
            nodes.flatMap { node in
                [(node, level)] + (expandedTags.contains(node.path) ? flatten(node.children, level: level + 1) : [])
            }
        }
        return flatten(model.tags, level: 0)
    }

    private func isExpanded(_ tag: TagNode) -> Binding<Bool> {
        Binding { expandedTags.contains(tag.path) } set: { isExpanded in
            if isExpanded { expandedTags.insert(tag.path) } else { expandedTags.remove(tag.path) }
        }
    }

    private func isPresenting<Item>(_ item: Binding<Item?>) -> Binding<Bool> {
        Binding { item.wrappedValue != nil } set: { if !$0 { item.wrappedValue = nil } }
    }
}

private struct SidebarRow: View {
    @InterfaceMetrics private var metrics
    @State private var isHovering = false
    let title: String
    let systemImage: String
    var count: Int?
    var level = 0
    var color = Color(\.text)
    var isSelected = false
    /// The arrow goes on the trailing side, so rows without one waste no space.
    var isExpanded: Binding<Bool>?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage).frame(width: metrics.scaled(18))
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if let count {
                    Text(count, format: .number)
                        .font(metrics.font(-2))
                        .monospacedDigit()
                        .foregroundStyle(Color(\.mutedText))
                }
            }
            .padding(.trailing, isExpanded == nil ? 0 : 20)
            .font(metrics.font())
            .foregroundStyle(color)
            .padding(.leading, 8 + CGFloat(level) * 12)
            .padding(.trailing, 8)
            .frame(height: metrics.scaled(30))
            .background(Color(\.hover).opacity(isSelected ? 1 : isHovering ? 0.5 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) { disclosure }
        .onHover { isHovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(count.map(noteCount) ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var disclosure: some View {
        if let isExpanded {
            Button(isExpanded.wrappedValue ? "Collapse \(title)" : "Expand \(title)", systemImage: "chevron.right") {
                isExpanded.wrappedValue.toggle()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(metrics.font(-3, .semibold))
            .foregroundStyle(Color(\.mutedText))
            .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
            .frame(width: 26, height: metrics.scaled(30))
            .contentShape(.rect)
        }
    }
}
