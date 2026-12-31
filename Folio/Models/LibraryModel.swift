import PDFKit
import Foundation
import Observation

/// State shared by the whole app: what is listed, what is open, and saving it.
@MainActor
@Observable
final class LibraryModel {
    enum ImportPhase: Equatable {
        case reading(completed: Int, total: Int)
        case finished(ImportReport)
    }

    struct ImportReport: Equatable {
        var summary: ImportSummary
        var attachmentCount: Int
        var failures: [String]
    }

    private static let sortOrderKey = "noteSortOrder"
    private static let lastNoteKey = "lastNote"
    private static let recentNotebooksKey = "recentNotebooks"
    static let opensInReadingViewKey = "opensInReadingView"
    private static let saveDelay = Duration.milliseconds(400)
    /// Seconds without typing after which the person is probably done.
    private static let typingPause = 3.0
    /// How many notes Back can return to.
    private static let visitLimit = 100
    /// Each step may hold a copy of a note, and the app can stay open for weeks.
    private static let undoLimit = 500

    let location: LibraryLocation
    @ObservationIgnored let images: ImageCache
    @ObservationIgnored let editor = EditorProxy()
    @ObservationIgnored let claude: ClaudeAssistant
    @ObservationIgnored let backups: BackupManager
    /// Set while many notes are being exported.
    private(set) var exportProgress: ExportProgress?
    @ObservationIgnored var exportTask: Task<Void, Never>?
    @ObservationIgnored private let database: NoteDatabase
    @ObservationIgnored private let defaults: UserDefaults

    private(set) var notebooks: [Notebook] = []
    private(set) var tags: [TagNode] = []
    private(set) var counts = SidebarCounts()
    private(set) var notes: [NoteSummary] = []
    private(set) var currentNote: Note?
    private(set) var latestBackup: URL?
    /// Shows notes as they look when finished, without letting them be edited.
    var isReading = false
    var importPhase: ImportPhase?
    var errorMessage: String?
    /// Set when a note was just created or opened with the keyboard, so the caret goes to it.
    var noteAwaitingFocus: String?
    /// Set when an undo or redo changed the text of the open note.
    private(set) var restoredEdit: RestoredEdit?

    var sidebarSelection: SidebarItem? = .allNotes {
        didSet {
            guard sidebarSelection != oldValue else { return }
            reloadNotes()
            if let id = currentNote?.id, !notes.contains(where: { $0.id == id }) { selectedNoteIDs = [] }
        }
    }

    var selectedNoteIDs: Set<String> = [] {
        didSet { if selectedNoteIDs != oldValue { openSelection() } }
    }

    var searchText = "" {
        didSet { if searchText != oldValue { reloadNotes() } }
    }

    /// Changes every time the search field should take the focus.
    private(set) var searchFocusRequests = 0
    /// Changes every time the note list should take the focus.
    private(set) var listFocusRequests = 0
    /// Changes every time the quick panel is about to open.
    private(set) var quickPanelRequests = 0
    var quickPanel: QuickPanelMode? {
        willSet { if quickPanel == nil, newValue != nil { quickPanelRequests += 1 } }
    }
    var isNamingNotebook = false

    /// Notes opened before and after this one, for Back and Forward.
    private var earlierNoteIDs: [String] = []
    private var laterNoteIDs: [String] = []
    @ObservationIgnored private var isGoingThroughHistory = false

    var sortOrder: NoteSortOrder {
        didSet {
            defaults.set(sortOrder.rawValue, forKey: Self.sortOrderKey)
            reloadNotes()
        }
    }

    /// History of the window. It holds what was typed and everything done to notes and notebooks, in order.
    @ObservationIgnored var undoManager: UndoManager? {
        didSet { undoManager?.levelsOfUndo = Self.undoLimit }
    }

    /// A new note nobody has typed in yet. Its steps have their own target, so they can be dropped with it.
    private struct UntouchedNote {
        let note: Note
        let undoTarget = NSObject()
    }

    @ObservationIgnored private var hasUnsavedChanges = false
    @ObservationIgnored private var lastTyped: Date?
    @ObservationIgnored private var untouchedNote: UntouchedNote?
    /// Whether the last step of the history is typing that the next keystroke can join.
    @ObservationIgnored private var isTypingStepOpen = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(location: LibraryLocation, defaults: UserDefaults = .standard, claude: ClaudeAssistant? = nil) throws {
        self.defaults = defaults
        self.claude = claude ?? ClaudeAssistant(defaults: defaults)
        try location.prepare()
        self.location = location
        images = ImageCache(store: AttachmentStore(folder: location.attachments))
        backups = BackupManager(folder: location.backups)
        database = try NoteDatabase(url: location.database)
        sortOrder = defaults.string(forKey: Self.sortOrderKey).flatMap(NoteSortOrder.init) ?? .updated
        reload()
        backUpIfNeeded()
        let last = defaults.string(forKey: Self.lastNoteKey)
        selectedNoteIDs = (notes.first { $0.id == last } ?? notes.first).map { [$0.id] } ?? []
    }

    var isLibraryEmpty: Bool { counts.allNotes == 0 && counts.trash == 0 }
    var isSearching: Bool { NoteDatabase.matchExpression(for: searchText) != nil }

    var selectionTitle: String {
        switch sidebarSelection {
        case .allNotes, nil: "Notes"
        case .openTasks: "To-Do"
        case .pinned: "Pinned"
        case .trash: "Trash"
        case .notebook(let id): notebookName(id) ?? "Notebook"
        case .tag(let name): name
        }
    }

    func notebookName(_ id: String?) -> String? {
        id.flatMap { id in notebooks.first { $0.id == id }?.name }
    }

    // MARK: Search

    func focusSearch() { searchFocusRequests += 1 }

    /// Goes from the search field to the first result.
    func openFirstResult() {
        if selectedNoteIDs.isDisjoint(with: notes.map(\.id)) { selectedNoteIDs = notes.first.map { [$0.id] } ?? [] }
        focusList()
    }

    // MARK: Moving around

    func focusList() { listFocusRequests += 1 }

    func show(_ item: SidebarItem) {
        searchText = ""
        sidebarSelection = item
        openFirstResult()
    }

    /// Opens a note wherever it is, with the caret in it.
    func open(_ id: String) {
        if reveal(id) { noteAwaitingFocus = id }
    }

    /// Shows a note wherever it is, and leaves the keyboard where it was.
    func reveal(_ id: String) -> Bool {
        if !notes.contains(where: { $0.id == id }) {
            searchText = ""
            sidebarSelection = .allNotes
        }
        guard notes.contains(where: { $0.id == id }) else { return false }
        selectedNoteIDs = [id]
        return true
    }

    func selectNote(offsetBy step: Int) {
        let selected = notes.indices.filter { selectedNoteIDs.contains(notes[$0].id) }
        guard let edge = step < 0 ? selected.first : selected.last else {
            selectedNoteIDs = notes.first.map { [$0.id] } ?? []
            return
        }
        if notes.indices.contains(edge + step) { selectedNoteIDs = [notes[edge + step].id] }
    }

    var canGoBack: Bool { !earlierNoteIDs.isEmpty }
    var canGoForward: Bool { !laterNoteIDs.isEmpty }
    var recentNoteIDs: [String] {
        var seen: Set<String> = []
        return earlierNoteIDs.reversed().filter { seen.insert($0).inserted }
    }

    func goBack() { goThroughHistory(from: \.earlierNoteIDs, to: \.laterNoteIDs) }
    func goForward() { goThroughHistory(from: \.laterNoteIDs, to: \.earlierNoteIDs) }

    private func goThroughHistory(
        from source: ReferenceWritableKeyPath<LibraryModel, [String]>, to destination: ReferenceWritableKeyPath<LibraryModel, [String]>
    ) {
        let current = currentNote?.id
        while let id = self[keyPath: source].popLast() {
            // Notes deleted or put in the trash since then are skipped.
            guard id != current, let note = attempt({ try database.note(id: id) }) ?? nil, note.trashedAt == nil else { continue }
            isGoingThroughHistory = true
            defer { isGoingThroughHistory = false }
            if !notes.contains(where: { $0.id == id }) {
                searchText = ""
                sidebarSelection = .allNotes
            }
            selectedNoteIDs = [id]
            if let current { self[keyPath: destination].append(current) }
            return
        }
    }

    // MARK: Loading

    func reload(keeping keptNoteID: String? = nil) {
        attempt {
            notebooks = try database.notebooks()
            tags = try database.tags()
            counts = try database.counts()
        }
        reloadNotes(keeping: keptNoteID)
    }

    private func reloadNotes(keeping keptNoteID: String? = nil) {
        attempt {
            notes = try database.summaries(
                in: sidebarSelection ?? .allNotes, search: searchText, sort: sortOrder, keeping: keptNoteID)
        }
    }

    private func openSelection() {
        let previous = currentNote
        saveNow()
        isTypingStepOpen = false
        restoredEdit = nil
        if hasUnsavedChanges, let previous {
            // Saving failed. Stay on the note, so its text is not lost.
            if selectedNoteIDs != [previous.id] { selectedNoteIDs = [previous.id] }
            return
        }
        attempt {
            currentNote = selectedNoteIDs.count == 1 ? try selectedNoteIDs.first.flatMap(database.note) : nil
        }
        if let id = currentNote?.id { defaults.set(id, forKey: Self.lastNoteKey) }
        if previous?.id != currentNote?.id, defaults.bool(forKey: Self.opensInReadingViewKey) { isReading = true }
        if let previous, previous.id != currentNote?.id, !isGoingThroughHistory {
            earlierNoteIDs = (earlierNoteIDs + [previous.id]).suffix(Self.visitLimit)
            laterNoteIDs = []
        }
        discardUntouchedNote(previous)
    }

    /// A note that was created and left without typing anything is not worth keeping.
    private func discardUntouchedNote(_ note: Note?) {
        // During an undo the note stays, because the next undo is the one that removes it.
        guard !isReverting else { return }
        guard let note, let untouchedNote, note.id == untouchedNote.note.id, note.id != currentNote?.id else { return }
        self.untouchedNote = nil
        guard note.title == untouchedNote.note.title, note.body == untouchedNote.note.body, note.trashedAt == nil else { return }
        undoManager?.removeAllActions(withTarget: untouchedNote.undoTarget)
        attempt { try database.apply(.removeNotes([note.id])) }
        reload()
    }

    // MARK: Editing

    func updateContent(title: String, body: String, edit: TextEdit = TextEdit()) {
        guard let note = currentNote, note.title != title || note.body != body else { return }
        if !(edit.continuesTyping && isTypingStepOpen) {
            record(HistoryStep(
                change: .setContent(NoteContent(note)), name: edit.isTyping ? "Typing" : "Edit", noteIDs: [note.id],
                place: place, selection: edit.selection))
        }
        isTypingStepOpen = edit.isTyping
        if edit.isTyping { lastTyped = .now }
        restoredEdit = nil
        currentNote?.title = title
        currentNote?.body = body
        contentDidChange()
    }

    /// Changes part of the open note from outside the editor, counting from the start of the title, and shows it there.
    func replaceText(in range: Range<Int>, with text: String, named name: String, isSelected: Bool) {
        guard let note = currentNote else { return }
        var document = NoteContent(note).document
        document.replaceSubrange(range, with: Array(text.utf16))
        let parts = String(decoding: document, as: UTF16.self).split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        record(HistoryStep(
            change: .setContent(NoteContent(note)), name: name, noteIDs: [note.id], place: place,
            selection: editor.selection?.range ?? NSRange(location: range.lowerBound, length: 0)))
        currentNote?.title = String(parts[0])
        currentNote?.body = parts.count > 1 ? String(parts[1]) : ""
        contentDidChange()
        let inserted = NSRange(location: range.lowerBound, length: text.utf16.count)
        restoredEdit = RestoredEdit(
            noteID: note.id, selection: isSelected ? inserted : NSRange(location: NSMaxRange(inserted), length: 0), changed: inserted)
    }

    private func contentDidChange() {
        currentNote?.updatedAt = .now
        hasUnsavedChanges = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes pending changes. Called after a pause in typing, when switching notes and when quitting.
    func saveNow() {
        saveTask?.cancel()
        guard hasUnsavedChanges, let note = currentNote else { return }
        attempt {
            try database.saveContent(id: note.id, title: note.title, body: note.body, updatedAt: note.updatedAt)
            hasUnsavedChanges = false
        }
        reload(keeping: note.id)
    }

    // MARK: Changes from other apps

    /// Whether the person is in the middle of writing, so the note should stay on screen.
    var isTyping: Bool { lastTyped.map { $0.timeIntervalSinceNow > -Self.typingPause } ?? false }

    /// Makes what a call changes a step of its own in the history. The undo manager puts together what happens during one
    /// event, but AppKit only ends an event when the window gets another one, and there may be none between two calls.
    func asOwnStep<Result>(_ work: () throws -> Result) rethrows -> Result {
        guard let undoManager, undoManager.groupsByEvent else { return try work() }
        while undoManager.groupingLevel > 0 { undoManager.endUndoGrouping() }
        undoManager.groupsByEvent = false
        defer { undoManager.groupsByEvent = true }
        return try work()
    }

    /// Replaces the title and text of any note. If it is the open one, the editor shows it in place.
    func replaceContent(_ content: NoteContent, named name: String) -> Bool {
        perform(.setContent(content), named: name, noteIDs: [content.id], from: place)
    }

    /// Gives a note another title, notebook or pin. One undo takes back all of it.
    func update(_ note: Note, to changed: Note) -> Bool {
        let name = "Change Note"
        undoManager?.beginUndoGrouping()
        defer {
            undoManager?.setActionName(name)
            undoManager?.endUndoGrouping()
        }
        if changed.title != note.title {
            let content = NoteContent(id: note.id, title: changed.title, body: note.body, updatedAt: .now)
            guard replaceContent(content, named: name) else { return false }
        }
        guard changed.notebookID != note.notebookID || changed.isPinned != note.isPinned else { return true }
        let placement = NotePlacement(
            id: note.id, notebookID: changed.notebookID, isPinned: changed.isPinned, trashedAt: note.trashedAt)
        return perform(.setPlacements([placement]), named: name, noteIDs: [note.id], from: place)
    }

    // MARK: Notes

    func createNote(title: String = "", withTask: Bool = false) {
        saveNow()
        let place = place
        var notebookID: String?
        var body = ""
        switch sidebarSelection {
        case .notebook(let id): notebookID = id
        case .tag(let name): body = "\n\n#\(name)"
        case .openTasks: body = "- [ ] "
        case .trash: sidebarSelection = .allNotes
        case .allNotes, .pinned, nil: break
        }
        if withTask, sidebarSelection != .openTasks { body = "- [ ] " + body }
        searchText = ""
        attempt {
            let note = try database.createNote(title: title, body: body, notebookID: notebookID, isPinned: sidebarSelection == .pinned)
            reload()
            noteAwaitingFocus = note.id
            selectedNoteIDs = [note.id]
            isReading = false
            if title.isEmpty { untouchedNote = UntouchedNote(note: note) }
            record(HistoryStep(change: .removeNotes([note.id]), name: "New Note", noteIDs: [note.id], place: place))
        }
    }

    /// Adds a note that is already written, and opens it.
    func createNote(title: String, body: String, notebookID: String?) {
        if let id = addNote(title: title, body: body, notebookID: notebookID) { open(id) }
    }

    /// Adds a note that is already written, without going to it.
    func addNote(title: String, body: String, notebookID: String?) -> String? {
        let note = Note(
            id: NoteDatabase.makeID(), title: MarkdownTextView.singleLine(title), body: body, notebookID: notebookID,
            createdAt: .now, updatedAt: .now, isPinned: false)
        let isAdded = perform(.insertNotes([StoredNote(note: note)]), named: "New Note", noteIDs: [note.id], from: place)
        return isAdded ? note.id : nil
    }

    func setPinned(_ isPinned: Bool, ids: Set<String>) {
        changePlacement(of: ids, named: isPinned ? "Pin" : "Unpin") { $0.isPinned = isPinned }
    }

    func move(_ ids: Set<String>, toNotebook notebookID: String?) {
        changePlacement(of: ids, named: "Move to Notebook") { $0.notebookID = notebookID }
        if let notebookID {
            defaults.set(([notebookID] + recentNotebookIDs.filter { $0 != notebookID }).prefix(8).map(\.self), forKey: Self.recentNotebooksKey)
        }
    }

    /// Notebooks that notes were moved to, the latest first.
    var recentNotebookIDs: [String] { defaults.stringArray(forKey: Self.recentNotebooksKey) ?? [] }

    func moveToNewNotebook(_ ids: Set<String>, named name: String) {
        guard let name = Self.cleaned(name) else { return }
        let notebook = StoredNotebook(id: NoteDatabase.makeID(), name: name, createdAt: .now, sourceID: nil, noteIDs: [])
        undoManager?.beginUndoGrouping()
        perform(.insertNotebook(notebook), named: "New Notebook", from: place)
        move(ids, toNotebook: notebook.id)
        undoManager?.setActionName("Move to Notebook")
        undoManager?.endUndoGrouping()
    }

    func duplicate(_ ids: Set<String>) {
        saveNow()
        let place = place
        let copies = loadedNotes(ids).map { note in
            var copy = Note(
                id: NoteDatabase.makeID(), title: note.title, body: note.body, notebookID: note.notebookID,
                createdAt: .now, updatedAt: .now, isPinned: note.isPinned)
            if !copy.title.isEmpty { copy.title += " copy" }
            return StoredNote(note: copy)
        }
        guard !copies.isEmpty else { return }
        let copyIDs = Set(copies.map(\.note.id))
        perform(.insertNotes(copies), named: "Duplicate", noteIDs: copyIDs, from: place)
        selectedNoteIDs = copyIDs.intersection(notes.map(\.id))
    }

    /// Full notes, in the order of the list.
    func loadedNotes(_ ids: Set<String>) -> [Note] {
        saveNow()
        return attempt { try notes.filter { ids.contains($0.id) }.compactMap { try database.note(id: $0.id) } } ?? []
    }

    func summaries(in item: SidebarItem, search: String) -> [NoteSummary] {
        attempt { try database.summaries(in: item, search: search, sort: .updated) } ?? []
    }

    func moveToTrash(_ ids: Set<String>) {
        changePlacement(of: ids, named: "Move to Trash", leavesList: true) { $0.trashedAt = .now }
    }

    func restore(_ ids: Set<String>) {
        changePlacement(of: ids, named: "Restore Note", leavesList: true) { $0.trashedAt = nil }
    }

    /// Deletes notes for good, but only those already in the trash. They can come back only until the app quits.
    func deletePermanently(_ ids: Set<String>, named name: String = "Delete Note") {
        saveNow()
        let place = place
        selectNeighbor(of: ids)
        attempt {
            let trashed = Set(try database.placements(of: ids).filter { $0.trashedAt != nil }.map(\.id))
            if !trashed.isEmpty { perform(.removeNotes(trashed), named: name, noteIDs: trashed, from: place) }
        }
    }

    func emptyTrash() {
        attempt {
            let trashed = try database.summaries(in: .trash, search: "", sort: .updated)
            deletePermanently(Set(trashed.map(\.id)), named: "Empty Trash")
        }
    }

    /// Dragging one of several selected notes moves the whole selection.
    func draggedNotes(_ ids: [String]) -> Set<String> {
        let dragged = Set(ids)
        return dragged.isDisjoint(with: selectedNoteIDs) ? dragged : dragged.union(selectedNoteIDs)
    }

    func dropped(_ ids: [String], onNotebook notebookID: String) { move(draggedNotes(ids), toNotebook: notebookID) }

    private func selectNeighbor(of ids: Set<String>) {
        guard !selectedNoteIDs.isDisjoint(with: ids) else { return }
        let index = notes.firstIndex { ids.contains($0.id) } ?? 0
        let next = notes[index...].first { !ids.contains($0.id) } ?? notes[..<index].last
        selectedNoteIDs = next.map { [$0.id] } ?? []
    }

    private func changePlacement(
        of ids: Set<String>, named name: String, leavesList: Bool = false, _ edit: (inout NotePlacement) -> Void
    ) {
        saveNow()
        let place = place
        if leavesList { selectNeighbor(of: ids) }
        // Filing a new note is a reason to keep it, even without text.
        if let untouchedNote, ids.contains(untouchedNote.note.id) { self.untouchedNote = nil }
        attempt {
            let current = try database.placements(of: ids)
            var changed = current
            for index in changed.indices { edit(&changed[index]) }
            if changed != current { perform(.setPlacements(changed), named: name, noteIDs: ids, from: place) }
        }
    }

    // MARK: Undo and redo

    private var place: LibraryPlace {
        LibraryPlace(sidebar: sidebarSelection, search: searchText, selection: selectedNoteIDs)
    }

    private var isReverting: Bool { undoManager.map { $0.isUndoing || $0.isRedoing } ?? false }

    /// Makes a change, refreshes everything that may show it, and adds it to the history.
    @discardableResult
    private func perform(
        _ change: LibraryChange, named name: String, noteIDs: Set<String> = [], from place: LibraryPlace
    ) -> Bool {
        saveNow()
        let inverse = attempt { try database.apply(change) }
        refreshCurrentNote()
        reload()
        guard let inverse else { return false }
        record(HistoryStep(change: inverse, name: name, noteIDs: noteIDs, place: place))
        return true
    }

    /// Adds a step to the undo history or, while undoing, to the redo history.
    private func record(_ step: HistoryStep) {
        isTypingStepOpen = false
        guard let undoManager else { return }
        let ownTarget = untouchedNote.flatMap { step.noteIDs == [$0.note.id] ? $0.undoTarget : nil }
        let target: AnyObject = ownTarget ?? self
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        // The undo manager does not keep its targets alive, so the step does.
        undoManager.registerUndo(withTarget: target) { [weak self, ownTarget] _ in
            withExtendedLifetime(ownTarget) { self?.revert(step) }
        }
        undoManager.setActionName(step.name)
    }

    private func revert(_ step: HistoryStep) {
        saveNow()
        guard !hasUnsavedChanges else { return }
        if let untouchedNote, step.change == .removeNotes([untouchedNote.note.id]) { self.untouchedNote = nil }
        let place = place
        let index = notes.firstIndex { step.noteIDs.contains($0.id) }
        let inverse = attempt { try database.apply(step.change) }
        refreshCurrentNote()
        // A note being edited stays in the list, even if undoing makes it stop matching.
        if case .setContent(let content) = step.change, content.id == currentNote?.id { reload(keeping: content.id) } else { reload() }
        guard let inverse else { return }
        show(step, formerIndex: index)
        if case (.setContent(let new), .setContent(let old)) = (step.change, inverse) {
            let changed = TextDifference(from: old.document, to: new.document).inserted
            restoredEdit = RestoredEdit(
                noteID: new.id, selection: step.selection ?? NSRange(location: changed.upperBound, length: 0),
                changed: NSRange(changed))
        }
        record(HistoryStep(change: inverse, name: step.name, noteIDs: step.noteIDs, place: place))
    }

    /// Goes to what an undo or redo changed, so it never happens out of sight.
    private func show(_ step: HistoryStep, formerIndex: Int?) {
        switch step.change {
        case .insertNotebook, .removeNotebook:
            sidebarSelection = step.place.sidebar
            if case .notebook(let id) = sidebarSelection, notebookName(id) == nil { sidebarSelection = .allNotes }
            return
        case .renameNotebook:
            return
        case .setContent, .setPlacements, .insertNotes, .removeNotes:
            break
        }
        func listed(_ ids: Set<String>) -> Set<String> { ids.intersection(notes.map(\.id)) }
        func go(to sidebar: SidebarItem?, search: String) {
            sidebarSelection = sidebar
            searchText = search
        }
        if listed(step.noteIDs).isEmpty { go(to: step.place.sidebar, search: step.place.search) }
        if case .setContent = step.change, listed(step.noteIDs).isEmpty { go(to: .allNotes, search: "") }

        let candidates = [step.noteIDs, selectedNoteIDs, step.place.selection].map(listed)
        if let selection = candidates.first(where: { !$0.isEmpty }) {
            selectedNoteIDs = selection
        } else {
            let neighbor = formerIndex.flatMap { notes.indices.contains($0) ? notes[$0] : notes.last }
            selectedNoteIDs = neighbor.map { [$0.id] } ?? []
        }
    }

    /// Reads the open note again, unless that would replace text that could not be saved.
    private func refreshCurrentNote() {
        guard !hasUnsavedChanges, let id = currentNote?.id else { return }
        attempt {
            currentNote = try database.note(id: id)
        }
    }

    // MARK: Notebooks

    func createNotebook(named name: String) {
        if let id = addNotebook(named: name) { sidebarSelection = .notebook(id) }
    }

    /// Adds a notebook without going to it.
    func addNotebook(named name: String) -> String? {
        guard let name = Self.cleaned(name) else { return nil }
        let notebook = StoredNotebook(id: NoteDatabase.makeID(), name: name, createdAt: .now, sourceID: nil, noteIDs: [])
        return perform(.insertNotebook(notebook), named: "New Notebook", from: place) ? notebook.id : nil
    }

    func renameNotebook(_ id: String, to name: String) {
        guard let name = Self.cleaned(name), name != notebookName(id) else { return }
        perform(.renameNotebook(id: id, name: name), named: "Rename Notebook", from: place)
    }

    func deleteNotebook(_ id: String) {
        let place = place
        if sidebarSelection == .notebook(id) { sidebarSelection = .allNotes }
        perform(.removeNotebook(id: id), named: "Delete Notebook", from: place)
    }

    private static func cleaned(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    // MARK: Import, export and backup

    func importEvernoteBackup(from source: URL) async {
        guard importPhase == nil else { return }
        saveNow()
        importPhase = .reading(completed: 0, total: 0)
        do {
            if !isLibraryEmpty { try backups.createSnapshot(of: database) }
            let reader = EvernoteBackupReader(source: source, attachments: images.store)
            let reportProgress: @Sendable (Int, Int) -> Void = { [weak self] completed, total in
                guard completed.isMultiple(of: 25) || completed == total else { return }
                Task { @MainActor in self?.reportImportProgress(completed, of: total) }
            }
            let library = try await Task.detached(priority: .userInitiated) {
                try reader.read(progress: reportProgress)
            }.value
            let summary = try database.importLibrary(notebooks: library.notebooks, notes: library.notes)
            // Older steps may be about notes that the import just replaced.
            undoManager?.removeAllActions()
            isTypingStepOpen = false
            importPhase = .finished(ImportReport(
                summary: summary, attachmentCount: library.attachmentCount, failures: library.failures))
        } catch {
            importPhase = nil
            errorMessage = error.localizedDescription
        }
        refreshCurrentNote()
        reload()
        backUpIfNeeded()
    }

    private func reportImportProgress(_ completed: Int, of total: Int) {
        if case .reading = importPhase { importPhase = .reading(completed: completed, total: total) }
    }

    // MARK: Export

    struct ExportProgress: Equatable {
        var completed: Int
        var total: Int
    }

    private var exporter: NoteExporter { NoteExporter(images: images, theme: Typography().wrappedValue) }

    /// Every note of a notebook, tag or other place, as the list would show them.
    func notes(in item: SidebarItem) -> [Note] {
        saveNow()
        return attempt {
            try database.summaries(in: item, search: "", sort: sortOrder).compactMap { try database.note(id: $0.id) }
        } ?? []
    }

    func export(_ notes: [Note], as format: ExportFormat, to file: URL) {
        attempt { try exporter.write(notes, as: format, to: file) }
    }

    /// Exports several notes, and returns the file or folder it creates inside `parent`.
    func export(
        _ notes: [Note], named name: String, as format: ExportFormat, inOneFile isOneFile: Bool, into parent: URL
    ) async -> URL? {
        let name = ExportPaths.fileName(name)
        let fileExtension = isOneFile ? "." + format.fileExtension : ""
        var destination = parent.appending(path: name + fileExtension)
        var suffix = 2
        while FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            destination = parent.appending(path: "\(name) \(suffix)\(fileExtension)")
            suffix += 1
        }
        do {
            if isOneFile {
                try exporter.write(notes, as: format, to: destination)
                return destination
            }
            exportProgress = ExportProgress(completed: 0, total: notes.count)
            defer { exportProgress = nil }
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try await exporter.write(notes, notebooks: notebooks, as: format, toFolder: destination) {
                exportProgress?.completed = $0
            }
            return destination
        } catch is CancellationError {
            // Half of the notes in a folder would look like all of them.
            try? FileManager.default.removeItem(at: destination)
        } catch {
            errorMessage = error.localizedDescription
        }
        return nil
    }

    func printedDocument(of notes: [Note]) -> PDFDocument? {
        attempt { try NotePrinter(images: images, theme: Typography().wrappedValue).document(of: notes) }
    }

    /// Makes the snapshot of the day. Called at launch and whenever the app comes to the front, because it may
    /// stay open for weeks.
    func backUpIfNeeded() {
        if !isLibraryEmpty { attempt { try backups.createDailySnapshotIfNeeded(of: database) } }
        latestBackup = backups.snapshots().first
    }

    func backUpNow() {
        saveNow()
        attempt { try backups.createSnapshot(of: database) }
        latestBackup = backups.snapshots().first
    }

    @discardableResult
    private func attempt<Result>(_ work: () throws -> Result) -> Result? {
        do {
            return try work()
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
