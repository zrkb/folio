import Foundation

/// Everything that can be done from the menu bar, the command palette and the keyboard.
enum AppCommand: String, CaseIterable, Identifiable, Sendable {
    enum Group: String, CaseIterable, Sendable {
        case file = "File"
        case note = "Note"
        case go = "Go"
        case format = "Format"
        case table = "Table"
        case claude = "Claude"
        case view = "View"
    }

    // File
    case newNote, newChecklist, newNotebook
    case importEvernote, exportNotes, exportAll, printNotes, showLibrary
    // Note
    case moveToNotebook, togglePin, duplicateNote, copyAsMarkdown, moveToTrash
    // Go
    case openQuickly, commandPalette, searchNotes
    case previousNote, nextNote, goBack, goForward
    case showAllNotes, showTasks, showPinned, showTrash
    // Format
    case bold, italic, underline, strikethrough, highlight, code, link
    case heading1, heading2, heading3, body
    case checklist, toggleTask, bulletedList, numberedList, quote
    case insertTable, insertCodeBlock, insertDivider, insertAttachment
    case moveLineUp, moveLineDown
    // Table, with the same names as `TableAction`
    case insertRowAbove, insertRowBelow, insertColumnBefore, insertColumnAfter
    case moveRowUp, moveRowDown, moveColumnLeft, moveColumnRight
    case alignLeft, alignCenter, alignRight, sortAscending, sortDescending
    case deleteRow, deleteColumn, deleteTable
    // Claude. The second line has the same names as `ClaudeAction`.
    case askClaude, useClaudeAnswer
    case summarize, improveWriting, fixGrammar, shorten, translate, continueWriting, findTasks
    // View
    case toggleReading, toggleSidebar, toggleNoteList, toggleFormatBar, toggleSyntax, biggerText, smallerText

    var id: String { rawValue }

    private struct Definition {
        let title: String
        let systemImage: String
        let group: Group
        var shortcut: Shortcut?

        init(title: String, systemImage: String, group: Group, shortcut: Shortcut? = nil) {
            self.title = title
            self.systemImage = systemImage
            self.group = group
            self.shortcut = shortcut
        }

        init(_ action: TableAction, shortcut: Shortcut? = nil) {
            self.init(title: action.title, systemImage: action.systemImage, group: .table, shortcut: shortcut)
        }

        init(_ action: ClaudeAction) {
            self.init(title: action.title, systemImage: action.systemImage, group: .claude)
        }
    }

    var title: String { definition.title }
    var systemImage: String { definition.systemImage }
    var group: Group { definition.group }
    var defaultShortcut: Shortcut? { definition.shortcut }

    private var definition: Definition {
        switch self {
        case .newNote: .init(title: "New Note", systemImage: "square.and.pencil", group: .file, shortcut: Shortcut("n"))
        case .newChecklist:
            .init(title: "New Checklist", systemImage: "checkmark.circle", group: .file, shortcut: Shortcut("n", [.shift, .command]))
        case .newNotebook: .init(title: "New Notebook…", systemImage: "book.closed", group: .file)
        case .importEvernote: .init(title: "Import Evernote Backup…", systemImage: "square.and.arrow.down", group: .file)
        case .exportNotes:
            .init(title: "Export…", systemImage: "square.and.arrow.up", group: .file, shortcut: Shortcut("e", [.shift, .command]))
        case .exportAll: .init(title: "Export All Notes…", systemImage: "square.and.arrow.up.on.square", group: .file)
        case .printNotes: .init(title: "Print…", systemImage: "printer", group: .file, shortcut: Shortcut("p"))
        case .showLibrary: .init(title: "Show Library in Finder", systemImage: "folder", group: .file)

        case .moveToNotebook:
            .init(title: "Move to Notebook…", systemImage: "book.closed", group: .note, shortcut: Shortcut("m", [.shift, .command]))
        case .togglePin: .init(title: "Pin or Unpin", systemImage: "pin", group: .note, shortcut: Shortcut("p", [.option, .command]))
        case .duplicateNote: .init(title: "Duplicate", systemImage: "plus.square.on.square", group: .note, shortcut: Shortcut("d"))
        case .copyAsMarkdown:
            .init(title: "Copy as Markdown", systemImage: "document.on.document", group: .note, shortcut: Shortcut("c", [.shift, .command]))
        case .moveToTrash:
            .init(title: "Move to Trash", systemImage: "trash", group: .note, shortcut: Shortcut("delete", [.shift, .command]))

        case .openQuickly: .init(title: "Open Quickly…", systemImage: "arrow.right.circle", group: .go, shortcut: Shortcut("o"))
        case .commandPalette:
            .init(title: "Commands…", systemImage: "command", group: .go, shortcut: Shortcut("p", [.shift, .command]))
        case .searchNotes: .init(title: "Search Notes", systemImage: "magnifyingglass", group: .go, shortcut: Shortcut("k"))
        case .previousNote:
            .init(title: "Previous Note", systemImage: "chevron.up", group: .go, shortcut: Shortcut("up", [.option, .command]))
        case .nextNote:
            .init(title: "Next Note", systemImage: "chevron.down", group: .go, shortcut: Shortcut("down", [.option, .command]))
        case .goBack: .init(title: "Back", systemImage: "chevron.backward", group: .go, shortcut: Shortcut("["))
        case .goForward: .init(title: "Forward", systemImage: "chevron.forward", group: .go, shortcut: Shortcut("]"))
        case .showAllNotes: .init(title: "Notes", systemImage: "note.text", group: .go, shortcut: Shortcut("1", [.option, .command]))
        case .showTasks: .init(title: "To-Do", systemImage: "checkmark.circle", group: .go, shortcut: Shortcut("2", [.option, .command]))
        case .showPinned: .init(title: "Pinned", systemImage: "pin", group: .go, shortcut: Shortcut("3", [.option, .command]))
        case .showTrash: .init(title: "Trash", systemImage: "trash", group: .go, shortcut: Shortcut("4", [.option, .command]))

        case .bold: .init(title: "Bold", systemImage: "bold", group: .format, shortcut: Shortcut("b"))
        case .italic: .init(title: "Italic", systemImage: "italic", group: .format, shortcut: Shortcut("i"))
        case .underline: .init(title: "Underline", systemImage: "underline", group: .format, shortcut: Shortcut("u"))
        case .strikethrough:
            .init(title: "Strikethrough", systemImage: "strikethrough", group: .format, shortcut: Shortcut("x", [.shift, .command]))
        case .highlight:
            .init(title: "Highlight", systemImage: "highlighter", group: .format, shortcut: Shortcut("h", [.shift, .command]))
        case .code:
            .init(title: "Code", systemImage: "chevron.left.forwardslash.chevron.right", group: .format, shortcut: Shortcut("c", [.option, .command]))
        case .link: .init(title: "Link", systemImage: "link", group: .format, shortcut: Shortcut("k", [.shift, .command]))
        case .heading1: .init(title: "Heading 1", systemImage: "1.square", group: .format, shortcut: Shortcut("1"))
        case .heading2: .init(title: "Heading 2", systemImage: "2.square", group: .format, shortcut: Shortcut("2"))
        case .heading3: .init(title: "Heading 3", systemImage: "3.square", group: .format, shortcut: Shortcut("3"))
        case .body: .init(title: "Body", systemImage: "paragraphsign", group: .format, shortcut: Shortcut("0"))
        case .checklist: .init(title: "Checklist", systemImage: "checklist", group: .format, shortcut: Shortcut("l", [.shift, .command]))
        case .toggleTask:
            .init(title: "Mark as Done", systemImage: "checkmark.square", group: .format, shortcut: Shortcut("u", [.shift, .command]))
        case .bulletedList: .init(title: "Bulleted List", systemImage: "list.bullet", group: .format, shortcut: Shortcut("8"))
        case .numberedList: .init(title: "Numbered List", systemImage: "list.number", group: .format, shortcut: Shortcut("7"))
        case .quote: .init(title: "Quote", systemImage: "text.quote", group: .format, shortcut: Shortcut("9"))
        case .insertTable: .init(title: "Table", systemImage: "tablecells", group: .format, shortcut: Shortcut("t", [.option, .command]))
        case .insertCodeBlock:
            .init(title: "Code Block", systemImage: "curlybraces", group: .format, shortcut: Shortcut("e", [.option, .command]))
        case .insertDivider: .init(title: "Divider", systemImage: "minus", group: .format)
        case .insertAttachment:
            .init(title: "Attachment…", systemImage: "paperclip", group: .format, shortcut: Shortcut("a", [.shift, .command]))
        case .moveLineUp:
            .init(title: "Move Line Up", systemImage: "arrow.up", group: .format, shortcut: Shortcut("up", [.control, .command]))
        case .moveLineDown:
            .init(title: "Move Line Down", systemImage: "arrow.down", group: .format, shortcut: Shortcut("down", [.control, .command]))

        case .insertRowAbove: .init(.insertRowAbove)
        case .insertRowBelow: .init(.insertRowBelow, shortcut: Shortcut("return"))
        case .insertColumnBefore: .init(.insertColumnBefore)
        case .insertColumnAfter: .init(.insertColumnAfter, shortcut: Shortcut("return", [.option, .command]))
        case .moveRowUp: .init(.moveRowUp)
        case .moveRowDown: .init(.moveRowDown)
        case .moveColumnLeft: .init(.moveColumnLeft, shortcut: Shortcut("left", [.control, .command]))
        case .moveColumnRight: .init(.moveColumnRight, shortcut: Shortcut("right", [.control, .command]))
        case .alignLeft: .init(.alignLeft)
        case .alignCenter: .init(.alignCenter)
        case .alignRight: .init(.alignRight)
        case .sortAscending: .init(.sortAscending)
        case .sortDescending: .init(.sortDescending)
        case .deleteRow: .init(.deleteRow, shortcut: Shortcut("delete", [.control, .command]))
        case .deleteColumn: .init(.deleteColumn)
        case .deleteTable: .init(.deleteTable)

        case .askClaude: .init(title: "Ask Claude…", systemImage: "sparkles", group: .claude, shortcut: Shortcut("j", [.option, .command]))
        case .useClaudeAnswer:
            .init(title: "Put Answer in Note", systemImage: "text.insert", group: .claude, shortcut: Shortcut("j", [.shift, .command]))
        case .summarize: .init(.summarize)
        case .improveWriting: .init(.improveWriting)
        case .fixGrammar: .init(.fixGrammar)
        case .shorten: .init(.shorten)
        case .translate: .init(.translate)
        case .continueWriting: .init(.continueWriting)
        case .findTasks: .init(.findTasks)

        case .toggleReading: .init(title: "Reading View", systemImage: "eye", group: .view, shortcut: Shortcut("r"))
        case .toggleSidebar:
            .init(title: "Show or Hide Sidebar", systemImage: "sidebar.left", group: .view, shortcut: Shortcut("s", [.control, .command]))
        case .toggleNoteList:
            .init(title: "Show or Hide Note List", systemImage: "sidebar.squares.left", group: .view, shortcut: Shortcut("l", [.control, .command]))
        case .toggleFormatBar: .init(title: "Show or Hide Format Bar", systemImage: "bold.italic.underline", group: .view)
        case .toggleSyntax: .init(title: "Show or Hide Markdown Symbols", systemImage: "number", group: .view)
        case .biggerText: .init(title: "Bigger Text", systemImage: "textformat.size.larger", group: .view, shortcut: Shortcut("+"))
        case .smallerText: .init(title: "Smaller Text", systemImage: "textformat.size.smaller", group: .view, shortcut: Shortcut("-"))
        }
    }

    /// Other words that find it in the command palette.
    var keywords: String {
        switch self {
        case .exportNotes, .exportAll: "save as pdf word docx html markdown text share"
        case .printNotes: "pdf paper"
        case .toggleReading: "preview"
        case .insertCodeBlock: "snippet"
        case .checklist: "todo task"
        case .insertAttachment: "image file picture"
        case .askClaude: "ai assistant chat question"
        case .improveWriting: "ai claude rewrite rephrase"
        case .fixGrammar: "ai claude correct proofread"
        case .summarize, .shorten, .translate, .continueWriting, .findTasks: "ai claude"
        default: ""
        }
    }

    var tableAction: TableAction? { TableAction(rawValue: rawValue) }
    var claudeAction: ClaudeAction? { ClaudeAction(rawValue: rawValue) }

    /// Whether it changes the text of the note where the caret is.
    var isAboutText: Bool { tableAction != nil || (editorAction != nil && self != .copyAsMarkdown) }

    /// Method of the editor that does it, for commands about its text.
    var editorAction: Selector? {
        switch self {
        case .copyAsMarkdown: #selector(MarkdownTextView.copyAsMarkdown(_:))
        case .bold: #selector(MarkdownTextView.toggleBoldface(_:))
        case .italic: #selector(MarkdownTextView.toggleItalics(_:))
        case .underline: #selector(MarkdownTextView.toggleUnderlining(_:))
        case .strikethrough: #selector(MarkdownTextView.toggleStrikethrough(_:))
        case .highlight: #selector(MarkdownTextView.toggleHighlight(_:))
        case .code: #selector(MarkdownTextView.toggleInlineCode(_:))
        case .link: #selector(MarkdownTextView.insertMarkdownLink(_:))
        case .heading1: #selector(MarkdownTextView.makeHeading1(_:))
        case .heading2: #selector(MarkdownTextView.makeHeading2(_:))
        case .heading3: #selector(MarkdownTextView.makeHeading3(_:))
        case .body: #selector(MarkdownTextView.makeBodyText(_:))
        case .checklist: #selector(MarkdownTextView.toggleChecklist(_:))
        case .toggleTask: #selector(MarkdownTextView.toggleTaskDone(_:))
        case .bulletedList: #selector(MarkdownTextView.toggleBulletedList(_:))
        case .numberedList: #selector(MarkdownTextView.toggleNumberedList(_:))
        case .quote: #selector(MarkdownTextView.toggleQuote(_:))
        case .insertTable: #selector(MarkdownTextView.insertTable(_:))
        case .insertCodeBlock: #selector(MarkdownTextView.insertCodeBlock(_:))
        case .insertDivider: #selector(MarkdownTextView.insertDivider(_:))
        case .insertAttachment: #selector(MarkdownTextView.insertAttachments(_:))
        case .moveLineUp: #selector(MarkdownTextView.moveLinesUp(_:))
        case .moveLineDown: #selector(MarkdownTextView.moveLinesDown(_:))
        default: nil
        }
    }
}
