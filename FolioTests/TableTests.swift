import AppKit
import Testing
@testable import Folio

struct TableContentTests {
    @Test func cellsBecomeTidyMarkdown() throws {
        let text = Array("|A|  B |\n|:-:|--:|\n| 1 |\n| x \\| y | `a \\| b` |".utf16)
        let table = try #require(MarkdownTable(lines: MarkdownLineParser.parse(text)[...], in: text))
        let content = TableContent(table, in: text)
        #expect(content.rows == [["A", "B"], ["1", ""], ["x \\| y", "`a \\| b`"]])
        #expect(content.lines == ["| A | B |", "|:-:|--:|", "| 1 |  |", "| x \\| y | `a \\| b` |"])
        let joined = Array(content.lines.joined(separator: "\n").utf16)
        let offset = content.offset(row: 2, column: 1)
        #expect(String(decoding: joined[offset...].prefix(2), as: UTF16.self) == "`a")
    }

    @Test func cellTextSurvivesBeingStored() {
        for text in ["plain", "a | b", "line\nother", "**b**", "x\\|y", "back\\slash", ""] {
            let markdown = TableContent.markdown(ofCell: text)
            #expect(!markdown.contains("\n"))
            let row = Array("| \(markdown) | z |".utf16)
            let line = MarkdownLineParser.classify(row, 0..<row.count)
            #expect(MarkdownTable.row(line, in: row)?.cellCount == 2, "“\(text)” must stay in one cell")
        }
        #expect(TableContent.text(ofCell: TableContent.markdown(ofCell: "a | b\nc")) == "a | b\nc")
    }

    @Test func rowsAreSortedByValue() {
        var content = TableContent(rows: [["N"], ["10"], [""], ["**9**"], ["b"], ["a"]])
        content.sort(by: 0, ascending: true)
        #expect(content.rows.map { $0[0] } == ["N", "**9**", "10", "a", "b", ""])
        content.sort(by: 0, ascending: false)
        #expect(content.rows.map { $0[0] } == ["N", "b", "a", "10", "**9**", ""])
    }

    @Test func spreadsheetCellsAreRead() throws {
        let content = try #require(TableContent(separated: "a\tb\n\"x\ny\"\t\"say \"\"hi\"\"\"\n1|2\t\n", by: "\t"))
        #expect(content.rows == [["a", "b"], ["x<br>y", "say \"hi\""], ["1\\|2", ""]])
        #expect(TableContent(separated: "just text", by: "\t") == nil)
        #expect(TableContent(separated: "a\tb\nc", by: "\t") == nil)
    }

    @Test func widthsFitTheColumn() {
        #expect(TableLayout.widths(natural: [50, 80], minimum: [40, 40], available: 200) == [50, 80])
        let shared = TableLayout.widths(natural: [50, 600], minimum: [50, 80], available: 300)
        #expect(shared == [50, 250], "The column with more text gets the room")
        #expect(TableLayout.widths(natural: [500, 500], minimum: [200, 200], available: 100).reduce(0, +) <= 100)
    }
}

/// Edits tables through the same methods the keyboard uses.
@MainActor
struct TableEditingTests {
    private let library: TemporaryLibrary
    private let window: NSWindow
    private let coordinator: MarkdownEditor.Coordinator
    private let editor: MarkdownTextView
    private let recorder = Recorder()

    private final class Recorder { var edits: [TextEdit] = [] }

    init() throws {
        library = try TemporaryLibrary()
        let images = ImageCache(store: library.attachments)
        editor = MarkdownTextView(images: images)
        coordinator = MarkdownEditor.Coordinator(parent: MarkdownEditor(
            noteID: "1", title: "", text: "", isEditable: true, theme: EditorTheme(), highlightedTerms: [],
            images: images, proxy: EditorProxy(), onChange: { [recorder] _, _, edit in recorder.edits.append(edit) },
            onError: { _ in }))
        editor.delegate = coordinator
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        editor.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView?.addSubview(editor)
        window.makeFirstResponder(editor)
    }

    private static let sample = "Before\n| A | B |\n|---|---|\n| 1 | **2** |\nAfter"

    private func open(_ row: Int, _ column: Int, body: String = sample) throws -> TableCellEditor {
        editor.load(title: "T", body: body)
        window.makeFirstResponder(editor)
        let line = try #require(editor.lines.firstIndex { $0.kind == .tableRow })
        editor.tables.begin(.init(firstLine: line, row: row, column: column), placing: .end)
        return try #require(editor.tables.activeEditor)
    }

    private func type(_ text: String) {
        let target = editor.tables.activeEditor ?? editor
        for character in text { target.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    private var place: [Int]? { editor.tables.position.map { [$0.row, $0.column] } }

    @Test func typingInACellChangesOnlyThatCell() throws {
        let cell = try open(1, 1)
        #expect(cell.string == "**2**")
        #expect(window.firstResponder === cell)
        type("x | y z")
        #expect(editor.noteBody == "Before\n| A | B |\n|---|---|\n| 1 | **2**x \\| y z |\nAfter")
        #expect(recorder.edits.count == 7)
        #expect(recorder.edits.dropFirst().filter(\.continuesTyping).count >= 4, "Typing is undone together")
        cell.insertLineBreak(nil)
        type("w ")
        #expect(editor.noteBody.contains("| **2**x \\| y z<br>w  |"))
    }

    @Test func tabGoesThroughTheCellsAndAddsRows() throws {
        let cell = try open(0, 0)
        cell.insertTab(nil)
        #expect(place == [0, 1])
        cell.insertTab(nil)
        cell.insertTab(nil)
        #expect(place == [1, 1])
        cell.insertTab(nil)
        #expect(place == [2, 0])
        type("new")
        #expect(editor.noteBody == "Before\n| A | B |\n|---|---|\n| 1 | **2** |\n| new |  |\nAfter")
        cell.insertBacktab(nil)
        #expect(place == [1, 1])
    }

    @Test func returnGoesDownAndLeavesAfterAnEmptyRow() throws {
        let cell = try open(1, 0)
        cell.insertNewline(nil)
        #expect(place == [2, 0])
        #expect(editor.noteBody.contains("| 1 | **2** |\n|  |  |\nAfter"))
        cell.insertNewline(nil)
        #expect(place == nil)
        #expect(editor.noteBody == Self.sample)
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange().location == (editor.string as NSString).range(of: "After").location)
    }

    @Test func arrowsLeaveTheTable() throws {
        var cell = try open(0, 0)
        cell.moveUp(nil)
        #expect(place == nil)
        #expect(editor.selectedRange().location == ("T\nBefore" as NSString).length)
        cell = try open(1, 1)
        cell.moveDown(nil)
        #expect(editor.selectedRange().location == (editor.string as NSString).range(of: "After").location)

        editor.load(title: "T", body: "| A | B |\n|---|---|\n| 1 | 2 |")
        editor.tables.begin(.init(firstLine: 1, row: 1, column: 1), placing: .end)
        try #require(editor.tables.activeEditor).cancelOperation(nil)
        type("x")
        #expect(editor.noteBody == "| A | B |\n|---|---|\n| 1 | 2 |\nx", "A line is added when the note ends with a table")
    }

    @Test func theCaretEntersTheTable() throws {
        editor.load(title: "T", body: Self.sample)
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).range(of: "**2").location + 3, length: 0))
        #expect(editor.tables.enterAtCaret())
        #expect(place == [1, 1])
        #expect(editor.tables.activeEditor?.selectedRange().location == 3)
    }

    @Test func rowsAndColumnsCanBeRearranged() throws {
        _ = try open(1, 1)
        editor.tables.perform(.moveColumnLeft)
        #expect(editor.noteBody == "Before\n| B | A |\n|---|---|\n| **2** | 1 |\nAfter")
        #expect(place == [1, 0])
        editor.tables.perform(.insertColumnAfter)
        editor.tables.perform(.alignRight)
        #expect(editor.noteBody.contains("| B |  | A |\n|---|--:|---|"))
        editor.tables.perform(.deleteColumn)
        editor.tables.perform(.insertRowAbove)
        #expect(editor.noteBody.contains("|---|---|\n|  |  |\n| **2** | 1 |"))
        editor.tables.perform(.moveRowDown)
        #expect(place == [2, 1])
        editor.tables.perform(.deleteRow)
        editor.tables.perform(.deleteTable)
        #expect(editor.noteBody == "Before\n\nAfter")
        #expect(window.firstResponder === editor)
    }

    @Test func severalCellsAreFilledAtOnce() throws {
        _ = try open(1, 1)
        editor.tables.fill(with: TableContent(rows: [["a", "b"], ["c", "d"]]))
        #expect(editor.noteBody == "Before\n| A | B |  |\n|---|---|---|\n| 1 | a | b |\n|  | c | d |\nAfter")
        #expect(place == [2, 2])
    }

    @Test func shortRowsGetTheirMissingCells() throws {
        let cell = try open(1, 1, body: "| A | B |\n|---|---|\n| 1 |")
        #expect(cell.string.isEmpty)
        type("xy")
        #expect(editor.noteBody == "| A | B |\n|---|---|\n| 1 | xy |")
    }

    @Test func tablesAreStartedByHandOrFromText() throws {
        editor.load(title: "T", body: "")
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        type("| Name | Price |")
        editor.insertNewline(nil)
        #expect(editor.noteBody == "| Name | Price |\n|---|---|\n|  |  |")
        #expect(place == [1, 0])

        editor.load(title: "T", body: "a, b\n1, 2")
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 2, length: 9))
        editor.insertTable(nil)
        #expect(editor.noteBody == "| a | b |\n|---|---|\n| 1 | 2 |\n")
        #expect(place == [0, 0])
    }

    @Test func deletingNextToATableNeverBreaksIt() throws {
        editor.load(title: "T", body: Self.sample)
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).range(of: "After").location, length: 0))
        editor.deleteBackward(nil)
        #expect(editor.noteBody == Self.sample)
        #expect(place == [1, 1])
        try #require(editor.tables.activeEditor).cancelOperation(nil)
        editor.setSelectedRange(NSRange(location: ("T\nBefore" as NSString).length, length: 0))
        editor.deleteForward(nil)
        #expect(editor.noteBody == Self.sample)
        #expect(place == [0, 0])
    }

    @Test func blocksStayOutOfCells() throws {
        let cell = try open(1, 0)
        for action in [#selector(MarkdownTextView.makeHeading1(_:)), #selector(MarkdownTextView.toggleBulletedList(_:)),
                       #selector(MarkdownTextView.insertTable(_:)), #selector(MarkdownTextView.insertCodeBlock(_:))] {
            cell.perform(action, with: nil)
        }
        #expect(editor.noteBody == Self.sample)
        cell.selectAll(nil)
        cell.toggleBoldface(nil)
        #expect(editor.noteBody.contains("| **1** |"))
    }

    @Test func undoneTextIsShownInTheCell() throws {
        let cell = try open(1, 0)
        type("23")
        editor.update(title: "T", body: Self.sample)
        #expect(cell.string == "1")
        let location = (editor.string as NSString).range(of: "| 1").location + 3
        editor.reveal(NSRange(location: location, length: 0), selecting: NSRange(location: location, length: 0))
        #expect(place == [1, 0])
        #expect(cell.selectedRange().location == 1)
        editor.update(title: "T", body: "No table")
        #expect(place == nil && window.firstResponder === editor)
    }

    @Test(arguments: ["Before\n", ""]) func theCellStaysOpenWhenItsTableMoves(intro: String) throws {
        let table = "| A | B |\n|---|---|\n| 1 | 2 |"
        let cell = try open(1, 1, body: intro + table)
        let added = "| C | D |\n|---|---|\n| 5 | 6 |\n\n"
        editor.update(title: "T", body: added + intro + table)
        #expect(place == [1, 1] && editor.tables.activeEditor === cell)
        type("3")
        #expect(editor.noteBody == added + intro + "| A | B |\n|---|---|\n| 1 | 23 |")
        editor.update(title: "T", body: intro + "| A | B |\n|---|---|\n| 0 | 0 |\n| 1 | 23 |")
        #expect(place == [2, 1], "A row was added above it")
        type("4")
        #expect(editor.noteBody.hasSuffix("| 0 | 0 |\n| 1 | 234 |"))
        editor.update(title: "T", body: added)
        #expect(place == nil)
    }

    @Test func theCellFollowsTheLookOfTheNote() throws {
        let cell = try open(1, 0)
        let height = cell.frame.height
        editor.theme.fontSize += 8
        #expect(place == [1, 0] && cell.frame.height > height)
        #expect(window.firstResponder === cell)
        editor.isEditable = false
        #expect(place == nil && window.firstResponder === editor)
    }

    @Test func everyActionHasACommand() {
        #expect(TableAction.allCases.allSatisfy { AppCommand(rawValue: $0.rawValue)?.tableAction == $0 })
    }

    @Test func longTextWrapsAndTheEditorFitsItsCell() throws {
        let long = String(repeating: "several words that need more than one line ", count: 6).trimmingCharacters(in: .whitespaces)
        for text in [long, "**bold** " + long, "`code` " + long, "one\ntwo\nthree", "short", ""] {
            let body = "| A | B |\n|---|---|\n| x | \(TableContent.markdown(ofCell: text)) |"
            let cell = try open(1, 1, body: body)
            let layout = try #require(cell.layoutManager), container = try #require(cell.textContainer)
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height
            #expect(cell.frame.height >= used - 1, "“\(text.prefix(12))” is cut: \(cell.frame.height) < \(used)")
            #expect(cell.frame.height <= used + 8)
            #expect(cell.frame.maxX <= editor.bounds.maxX)
        }
    }
}
