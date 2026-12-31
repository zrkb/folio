import Foundation

struct Notebook: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var noteCount: Int
}

/// A tag and the tags nested under it, such as `work` and `work/meetings`.
struct TagNode: Identifiable, Hashable, Sendable {
    /// Last part of the path.
    var name: String
    var path: String
    /// Notes with this tag or any tag under it.
    var noteCount: Int
    var children: [TagNode]
    var id: String { path }

    /// Builds the tree from the tags of every note. Missing parents are created.
    static func tree(from notesByTag: [String: Set<String>]) -> [TagNode] {
        var groups: [String: (name: String, children: [String: Set<String>], notes: Set<String>)] = [:]
        for (path, notes) in notesByTag.sorted(by: { $0.key < $1.key }) {
            let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
            guard let name = parts.first else { continue }
            var group = groups[name.lowercased()] ?? (name, [:], [])
            group.notes.formUnion(notes)
            if parts.count > 1 { group.children[parts[1], default: []].formUnion(notes) }
            groups[name.lowercased()] = group
        }
        return groups.values
            .map { group in
                TagNode(
                    name: group.name, path: group.name, noteCount: group.notes.count,
                    children: tree(from: group.children).map { $0.prefixed(with: group.name) })
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func prefixed(with parent: String) -> TagNode {
        TagNode(name: name, path: "\(parent)/\(path)", noteCount: noteCount, children: children.map { $0.prefixed(with: parent) })
    }
}

/// Full note, loaded only while it is being edited.
struct Note: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var body: String
    var notebookID: String?
    var createdAt: Date
    var updatedAt: Date
    var isPinned: Bool
    var trashedAt: Date?
}

/// Lightweight row used by the note list.
struct NoteSummary: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var snippet: String
    var notebookID: String?
    var createdAt: Date
    var updatedAt: Date
    var isPinned: Bool
    var isTrashed: Bool
    var openTaskCount: Int
    var doneTaskCount: Int
    var coverAttachment: String?
}

enum SidebarItem: Hashable, Sendable {
    case allNotes
    case openTasks
    case pinned
    case trash
    case notebook(String)
    case tag(String)
}

enum NoteSortOrder: String, CaseIterable, Identifiable, Sendable {
    case updated
    case created
    case title

    var id: String { rawValue }

    var label: String {
        switch self {
        case .updated: "Date Modified"
        case .created: "Date Created"
        case .title: "Title"
        }
    }
}

struct SidebarCounts: Equatable, Sendable {
    var allNotes = 0
    var openTasks = 0
    var pinned = 0
    var trash = 0
}
