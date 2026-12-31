import Foundation

enum QuickPanelMode: Equatable {
    /// Notes, notebooks, tags and sections. Typing `>` first lists the commands.
    case open
    case commands
    /// Notebooks to move some notes to.
    case move(Set<String>)
}

/// A line of the quick panel.
struct QuickPanelItem: Identifiable, Equatable {
    enum Action: Equatable {
        case openNote(String)
        case show(SidebarItem)
        case run(AppCommand)
        case move(Set<String>, notebookID: String?)
        case moveToNewNotebook(Set<String>, name: String)
        case createNote(title: String)
    }

    let id: String
    let title: String
    var detail = ""
    let systemImage: String
    var shortcut: String?
    let action: Action
}

/// "1 note", "2 notes".
func noteCount(_ count: Int) -> String { "\(count.formatted()) \(count == 1 ? "note" : "notes")" }

extension LibraryModel {
    private static let longestList = 60

    func quickPanelItems(_ mode: QuickPanelMode, matching query: String) -> [QuickPanelItem] {
        let query = query.trimmingCharacters(in: .whitespaces)
        switch mode {
        case .open where query.hasPrefix(">"): return commandItems(matching: String(query.dropFirst()))
        case .open: return openItems(matching: query)
        case .commands: return commandItems(matching: query)
        case .move(let ids): return notebookItems(for: ids, matching: query)
        }
    }

    func perform(_ action: QuickPanelItem.Action) {
        switch action {
        case .openNote(let id): open(id)
        case .show(let item): show(item)
        case .run(let command): perform(command)
        case .move(let ids, let notebookID): move(ids, toNotebook: notebookID)
        case .moveToNewNotebook(let ids, let name): moveToNewNotebook(ids, named: name)
        case .createNote(let title): createNote(title: title)
        }
    }

    private func ranked(_ items: [(item: QuickPanelItem, score: Int?)]) -> [QuickPanelItem] {
        items.compactMap { item, score in score.map { (item, $0) } }
            // Equal scores keep their order. A plain sort does not promise it.
            .enumerated().sorted { ($1.element.1, $0.offset) < ($0.element.1, $1.offset) }
            .map(\.element.0)
    }

    private func commandItems(matching query: String) -> [QuickPanelItem] {
        let match = TextMatch(query)
        return ranked(AppCommand.allCases.filter { $0 != .commandPalette && isEnabled($0) }.map { command in
            (QuickPanelItem(
                id: command.id, title: command.title, detail: command.group.rawValue, systemImage: command.systemImage,
                shortcut: ShortcutSettings.shared[command]?.label, action: .run(command)),
             match.score(command.title) ?? match.score(command.keywords, allowsGaps: false))
        })
    }

    private func notebookItems(for ids: Set<String>, matching query: String) -> [QuickPanelItem] {
        let match = TextMatch(query)
        let recent = recentNotebookIDs
        let sorted = notebooks.sorted { first, second in
            (recent.firstIndex(of: first.id) ?? .max) < (recent.firstIndex(of: second.id) ?? .max)
        }
        var items = ranked(sorted.map { notebook in
            (QuickPanelItem(
                id: notebook.id, title: notebook.name, detail: noteCount(notebook.noteCount), systemImage: "book.closed",
                action: .move(ids, notebookID: notebook.id)), match.score(notebook.name))
        })
        if let score = match.score("No Notebook"), match.isEmpty || score > 0 {
            items.append(QuickPanelItem(
                id: "none", title: "No Notebook", systemImage: "tray", action: .move(ids, notebookID: nil)))
        }
        if !query.isEmpty, !notebooks.contains(where: { $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame }) {
            items.append(QuickPanelItem(
                id: "new", title: "New Notebook “\(query)”", systemImage: "plus", action: .moveToNewNotebook(ids, name: query)))
        }
        return items
    }

    private func openItems(matching query: String) -> [QuickPanelItem] {
        let match = TextMatch(query)
        let all = summaries(in: .allNotes, search: "")
        guard !match.isEmpty else {
            let visited = Dictionary(uniqueKeysWithValues: recentNoteIDs.enumerated().map { ($1, $0) })
            let recent = all.filter { visited[$0.id] != nil }.sorted { visited[$0.id]! < visited[$1.id]! }
            let rest = all.lazy.filter { visited[$0.id] == nil }
            return (recent + rest.prefix(Self.longestList)).prefix(Self.longestList).map(item)
        }

        // Names only match by words here, because loose letters would find something in almost every note.
        let places = ranked(
            notebooks.map { notebook in
                (QuickPanelItem(
                    id: "notebook-" + notebook.id, title: notebook.name, detail: "Notebook · " + noteCount(notebook.noteCount),
                    systemImage: "book.closed", action: .show(.notebook(notebook.id))),
                 match.score(notebook.name, allowsGaps: false))
            } + tags.flatMap(\.withDescendants).map { tag in
                (QuickPanelItem(
                    id: "tag-" + tag.path, title: tag.path, detail: "Tag · " + noteCount(tag.noteCount), systemImage: "tag",
                    action: .show(.tag(tag.path))),
                 match.score(tag.path, allowsGaps: false))
            })
        let titles = ranked(all.map { (item($0), $0.title.isEmpty ? nil : match.score($0.title, allowsGaps: false)) })
        let found = Set(titles.map(\.id))
        let texts = summaries(in: .allNotes, search: query).filter { !found.contains($0.id) }.map(item)
        return places.prefix(4) + (titles + texts).prefix(Self.longestList) + [
            QuickPanelItem(id: "new", title: "New Note “\(query)”", systemImage: "plus", action: .createNote(title: query)),
        ]
    }

    private func item(_ note: NoteSummary) -> QuickPanelItem {
        QuickPanelItem(
            id: note.id, title: note.title.isEmpty ? "Untitled" : note.title,
            detail: [notebookName(note.notebookID), note.snippet].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "),
            systemImage: "note.text", action: .openNote(note.id))
    }
}

private extension TagNode {
    var withDescendants: [TagNode] { [self] + children.flatMap(\.withDescendants) }
}
