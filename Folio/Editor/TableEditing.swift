import AppKit

/// Edits the tables of a note in place: shows an editor over one cell at a time and writes what it holds
/// back to the note as Markdown.
@MainActor
final class TableEditing: NSObject, NSTextViewDelegate {
    struct Position: Equatable {
        /// Index of the first line of the table.
        var firstLine: Int
        /// The header is row 0. The line under it is not a row.
        var row: Int
        var column: Int
    }

    enum Caret {
        case start
        case end
        /// Offset in the Markdown of the cell.
        case offset(Int)
        case mouse(NSEvent)
    }

    enum Side { case before, after }

    private unowned let host: MarkdownTextView
    private lazy var editor = makeEditor()
    private let outline = CellOutline()
    private lazy var controls = TableControls(target: self, addRow: #selector(addRow), addColumn: #selector(addColumn))
    private(set) var position: Position? {
        didSet { if (position == nil) != (oldValue == nil) { host.onTableFocus?(position != nil) } }
    }
    /// Spaces around the text of the cell, kept as they were.
    private var padding = (before: " ", after: " ")
    /// Table whose buttons are visible because the mouse is over it.
    private var hoveredTable: Int?

    init(host: MarkdownTextView) {
        self.host = host
    }

    private func makeEditor() -> TableCellEditor {
        let editor = TableCellEditor(owner: self, images: host.images)
        editor.delegate = self
        return editor
    }

    var activeEditor: TableCellEditor? { position == nil ? nil : editor }

    // MARK: Finding tables

    /// The complete table that has a line, with the index of its first line.
    private func table(at line: Int) -> (firstLine: Int, table: MarkdownTable)? {
        let lines = host.lines
        guard lines.indices.contains(line), lines[line].kind == .tableRow else { return nil }
        let first = lines[..<line].lastIndex { $0.kind != .tableRow }.map { $0 + 1 } ?? 0
        let end = lines[line...].firstIndex { $0.kind != .tableRow } ?? lines.count
        return MarkdownTable(lines: lines[first..<end], in: host.units).map { (first, $0) }
    }

    /// Cell that has a character of the note.
    func position(atCharacter index: Int) -> Position? {
        let line = host.lineIndex(at: index)
        guard let (firstLine, table) = table(at: line) else { return nil }
        let row = max(0, line - firstLine - (line > firstLine ? 1 : 0))
        let column = table.contentRows[row].pipes.dropLast().lastIndex { $0 < index } ?? 0
        return Position(firstLine: firstLine, row: row, column: column)
    }

    func position(at point: NSPoint) -> Position? {
        guard let index = host.characterIndex(at: point), let line = host.lines.indices.contains(host.lineIndex(at: index))
            ? host.lineIndex(at: index) : nil, let (layout, frame) = rowFrame(line: line), frame.contains(point),
            let position = position(atCharacter: host.lines[line].range.lowerBound) else { return nil }
        let column = layout.columnEdges.dropFirst().firstIndex { point.x - frame.minX < $0 }.map { $0 - 1 } ?? 0
        return Position(firstLine: position.firstLine, row: position.row, column: column)
    }

    /// Layout of a table and place of one of its rows, in the coordinates of the note.
    private func rowFrame(line: Int) -> (layout: TableLayout, frame: NSRect)? {
        guard host.lines.indices.contains(line) else { return nil }
        let start = host.lines[line].range.lowerBound
        guard let decoration = host.markdownLayout.decoration(at: start), case .tableRow(let layout, _) = decoration.kind else { return nil }
        let origin = host.textContainerOrigin
        return (layout, host.markdownLayout.frame(of: decoration, at: start).offsetBy(dx: origin.x, dy: origin.y))
    }

    private func line(of position: Position) -> Int { position.firstLine + (position.row == 0 ? 0 : position.row + 1) }

    /// Range of a cell between its pipes. Missing if its row has fewer cells than the table.
    private func range(of position: Position) -> Range<Int>? {
        guard let (_, table) = table(at: position.firstLine), table.contentRows.indices.contains(position.row) else { return nil }
        let row = table.contentRows[position.row]
        return position.column < row.cellCount ? (row.pipes[position.column] + 1)..<row.pipes[position.column + 1] : nil
    }

    /// Where the cell being edited starts in the note.
    var cellStart: Int? { position.flatMap(range)?.lowerBound }

    /// Offset of the `|` before the cell being edited, for the styler.
    var editedPipe: Int? { host.isEditable ? cellStart.map { $0 - 1 } : nil }

    // MARK: Editing a cell

    /// Opens the cell that has the caret of the note, if there is one.
    @discardableResult
    func enterAtCaret() -> Bool {
        guard position == nil, host.isEditable, host.selectedRange().length == 0,
              let position = position(atCharacter: host.selectedRange().location) else { return false }
        begin(position, placing: caret(for: host.selectedRange().location, in: position))
        return true
    }

    private func caret(for location: Int, in position: Position) -> Caret {
        guard let range = range(of: position) else { return .end }
        let leading = host.units[range].prefix(while: \.isBlank).count
        return .offset(max(0, location - range.lowerBound - leading))
    }

    func begin(_ position: Position, placing caret: Caret) {
        guard let (firstLine, table) = table(at: position.firstLine), let window = host.window else { return }
        let previous = self.position
        let row = min(max(0, position.row), table.contentRows.count - 1)
        let position = Position(firstLine: firstLine, row: row, column: min(max(0, position.column), table.columnCount - 1))
        self.position = position
        if let previous, previous.firstLine != firstLine { restyle(previous.firstLine) }
        restyle(firstLine)

        var markdown = ""
        padding = (" ", " ")
        if let range = range(of: position) {
            let cell = host.units[range]
            let before = cell.prefix(while: \.isBlank)
            let after = cell.dropFirst(before.count).reversed().prefix(while: \.isBlank)
            // An empty cell is only spaces, which are not split in two.
            if before.count < cell.count { padding = (String(decoding: before, as: UTF16.self), String(repeating: " ", count: after.count)) }
            markdown = String(decoding: cell.dropFirst(before.count).dropLast(after.count), as: UTF16.self)
        }
        editor.isEditable = true
        editor.theme = host.theme.forCell(isHeader: row == 0, alignment: table.alignments(in: host.units)[position.column])
        editor.options = host.options
        editor.load(cell: TableContent.text(ofCell: markdown))
        editor.isEditable = host.isEditable
        outline.isHeader = row == 0
        if outline.superview == nil { host.addSubview(outline) }
        if editor.superview == nil { host.addSubview(editor) }
        layout()
        window.makeFirstResponder(editor)
        place(caret, markdown: markdown)
        editor.updateActiveLine()
        host.scrollToVisible(outline.frame.insetBy(dx: 0, dy: -30))
        if case .mouse(let event) = caret { editor.mouseDown(with: event) }
    }

    private func place(_ caret: Caret, markdown: String) {
        let length = editor.units.count
        let location = switch caret {
        case .start: 0
        case .end: length
        case .offset(let offset): (0...length).first { markdownLength(upTo: $0) >= offset } ?? length
        case .mouse(let event): editor.characterIndexForInsertion(at: editor.convert(event.locationInWindow, from: nil))
        }
        editor.setSelectedRange(NSRange(location: location, length: 0))
    }

    /// Length in the note of the first characters of the cell.
    private func markdownLength(upTo offset: Int) -> Int {
        TableContent.markdown(ofCell: String(decoding: editor.units[..<offset], as: UTF16.self)).utf16.count
    }

    private func end() {
        guard let position else { return }
        self.position = nil
        host.markdownLayout.hiddenCell = nil
        editor.removeFromSuperview()
        outline.removeFromSuperview()
        restyle(position.firstLine)
        layout()
    }

    /// Closes the cell when the keyboard goes somewhere else.
    func editorMayHaveLostFocus() {
        if position != nil, let window = host.window, window.firstResponder !== editor { end() }
    }

    /// Closes the cell and gives the keyboard back to the note.
    func close() {
        let hadFocus = position != nil && host.window?.firstResponder === editor
        end()
        layout()
        if hadFocus { host.window?.makeFirstResponder(host) }
    }

    /// Opens the same cell again, because the note looks different now.
    func reopen() {
        guard let position else { return }
        begin(position, placing: .offset(markdownLength(upTo: editor.selectedRange().location)))
    }

    /// Forgets the table, because the note is about to be replaced by another one.
    func reset() {
        let hadFocus = position != nil && host.window?.firstResponder === editor
        position = nil
        hoveredTable = nil
        host.markdownLayout.hiddenCell = nil
        editor.removeFromSuperview()
        outline.removeFromSuperview()
        controls.hide()
        if hadFocus { host.window?.makeFirstResponder(host) }
    }

    /// Moves the caret out of the table.
    func leave(_ side: Side) {
        guard let position, let (firstLine, table) = table(at: position.firstLine) else { return }
        let next = firstLine + table.contentRows.count + 1
        end()
        host.window?.makeFirstResponder(host)
        switch side {
        case .before: host.setSelectedRange(NSRange(location: host.lines[firstLine - 1].range.upperBound, length: 0))
        case .after: host.moveCaret(toLine: next)
        }
    }

    func find(_ sender: Any?) {
        close()
        host.performTextFinderAction(sender)
    }

    func selectWholeNote() {
        end()
        host.window?.makeFirstResponder(host)
        host.selectAll(nil)
    }

    // MARK: Changes from outside

    /// The text of the note was replaced, for example by an undo.
    /// - Parameter cellStart: Where the cell being edited starts now.
    func noteDidChange(cellStart: Int?) {
        if let cellStart, let former = position {
            guard let current = position(atCharacter: cellStart) else {
                close()
                return
            }
            if current != former {
                position = current
                // The text was styled before the cell was found again.
                restyle(former.firstLine)
                restyle(current.firstLine)
            }
        }
        guard let position else { return }
        guard let range = range(of: position) else {
            close()
            return
        }
        let text = TableContent.text(ofCell: String(decoding: host.units[range], as: UTF16.self).trimmingCharacters(in: .whitespaces))
        if text != editor.string { begin(position, placing: .end) } else { layout() }
    }

    /// Puts the caret where an undo wants it. Returns false if that is not in a table.
    func reveal(_ location: Int) -> Bool {
        guard let focused = host.window?.firstResponder, focused === host || focused === editor, host.isEditable else { return false }
        guard let target = position(atCharacter: location) else {
            if position != nil {
                end()
                host.window?.makeFirstResponder(host)
            }
            return false
        }
        begin(target, placing: caret(for: location, in: target))
        return true
    }

    // MARK: Text view delegate

    func textDidChange(_ notification: Notification) {
        guard let position, !editor.hasMarkedText() else { return }
        let selection = editor.selectedRange()
        let markdown = TableContent.markdown(ofCell: editor.string)
        let caret = markdownLength(upTo: NSMaxRange(selection))
        _ = editor.finishEdit()
        if let range = range(of: position) {
            host.replaceQuietly(
                range, with: padding.before + markdown + padding.after,
                caret: range.lowerBound + padding.before.utf16.count + caret)
        } else {
            rewrite(position, placing: nil) { $0.set(markdown, row: position.row, column: position.column) }
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        editor.selectionDidChange()
        guard !editor.isChangingText, editor.superview != nil, let position, let range = range(of: position) else { return }
        // The note follows the caret, so undoing knows where it was.
        let location = range.lowerBound + padding.before.utf16.count + markdownLength(upTo: editor.selectedRange().location)
        host.setSelectedRange(NSRange(location: min(location, range.upperBound), length: 0))
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        host.delegate?.textView?(host, clickedOnLink: link, at: index) ?? false
    }

    // MARK: Moving between cells

    private var size: (rows: Int, columns: Int)? {
        position.flatMap { table(at: $0.firstLine) }.map { ($0.table.contentRows.count, $0.table.columnCount) }
    }

    func goToNextCell(placing caret: Caret = .end, addsRow: Bool = true) {
        guard var next = position, let size else { return }
        next.column += 1
        if next.column == size.columns {
            next.column = 0
            next.row += 1
        }
        if next.row < size.rows {
            begin(next, placing: caret)
        } else if addsRow, host.isEditable {
            rewrite(next, placing: .end) { $0.insertRow(at: size.rows) }
        } else {
            leave(.after)
        }
    }

    func goToPreviousCell() {
        guard var previous = position, let size else { return }
        previous.column -= 1
        if previous.column < 0 {
            previous.column = size.columns - 1
            previous.row -= 1
        }
        if previous.row >= 0 { begin(previous, placing: .end) } else { leave(.before) }
    }

    func moveVertically(by step: Int) {
        guard var target = position, let size else { return }
        target.row += step
        if target.row < 0 { leave(.before) } else if target.row >= size.rows { leave(.after) } else { begin(target, placing: .end) }
    }

    /// Return on the last row adds another one. If that row is still empty, it is removed and the table is done.
    func goToRowBelow() {
        guard var target = position, let size, host.isEditable else { return }
        target.row += 1
        if target.row < size.rows {
            begin(target, placing: .end)
        } else if target.row > 2, isRowEmpty(target.row - 1) {
            rewrite(Position(firstLine: target.firstLine, row: target.row - 2, column: target.column), placing: .end) {
                $0.removeRow(at: target.row - 1)
            }
            leave(.after)
        } else {
            rewrite(target, placing: .end) { $0.insertRow(at: size.rows) }
        }
    }

    private func isRowEmpty(_ row: Int) -> Bool {
        position.flatMap { table(at: $0.firstLine) }.map { TableContent($0.table, in: host.units).rows[row].allSatisfy(\.isEmpty) } ?? false
    }

    func removeEmptyRow() -> Bool {
        guard let position, host.isEditable, position.row > 0, isRowEmpty(position.row) else { return false }
        rewrite(Position(firstLine: position.firstLine, row: position.row - 1, column: position.column), placing: .end) {
            $0.removeRow(at: position.row)
        }
        return true
    }

    // MARK: Changing the table

    /// Changes the whole table as one edit, and goes to a cell of the result.
    private func rewrite(_ target: Position, placing caret: Caret?, _ change: (inout TableContent) -> Void) {
        guard let (firstLine, table) = table(at: target.firstLine) else { return }
        var content = TableContent(table, in: host.units)
        change(&content)
        let start = host.lines[firstLine].range.lowerBound
        let end = host.lines[firstLine + table.contentRows.count].range.upperBound
        let row = min(target.row, content.rows.count - 1), column = min(target.column, content.columnCount - 1)
        host.replaceQuietly(
            start..<end, with: content.lines.joined(separator: "\n"),
            caret: start + content.offset(row: row, column: column) + content.rows[row][column].utf16.count)
        if let caret { begin(Position(firstLine: firstLine, row: row, column: column), placing: caret) }
    }

    func perform(_ action: TableAction) {
        guard host.isEditable, let position, let size else {
            NSSound.beep()
            return
        }
        var target = position
        func rewrite(_ change: (inout TableContent) -> Void) { self.rewrite(target, placing: .end, change) }
        switch action {
        case .insertRowAbove:
            // Above the header there is nothing, so the new row becomes the header.
            rewrite { $0.insertRow(at: position.row) }
        case .insertRowBelow:
            target.row += 1
            rewrite { $0.insertRow(at: target.row) }
        case .insertColumnBefore:
            rewrite { $0.insertColumn(at: position.column) }
        case .insertColumnAfter:
            target.column += 1
            rewrite { $0.insertColumn(at: target.column) }
        case .moveRowUp, .moveRowDown:
            target.row += action == .moveRowUp ? -1 : 1
            guard (0..<size.rows).contains(target.row) else { return NSSound.beep() }
            rewrite { $0.swapRows(position.row, target.row) }
        case .moveColumnLeft, .moveColumnRight:
            target.column += action == .moveColumnLeft ? -1 : 1
            guard (0..<size.columns).contains(target.column) else { return NSSound.beep() }
            rewrite { $0.swapColumns(position.column, target.column) }
        case .alignLeft: rewrite { $0.align(column: position.column, .left) }
        case .alignCenter: rewrite { $0.align(column: position.column, .center) }
        case .alignRight: rewrite { $0.align(column: position.column, .right) }
        case .sortAscending: rewrite { $0.sort(by: position.column, ascending: true) }
        case .sortDescending: rewrite { $0.sort(by: position.column, ascending: false) }
        case .deleteRow where size.rows > 1: rewrite { $0.removeRow(at: position.row) }
        case .deleteColumn where size.columns > 1: rewrite { $0.removeColumn(at: position.column) }
        case .deleteRow, .deleteColumn, .deleteTable: deleteTable()
        }
    }

    private func deleteTable() {
        guard let position, let (firstLine, table) = table(at: position.firstLine) else { return }
        let start = host.lines[firstLine].range.lowerBound
        let end = host.lines[firstLine + table.contentRows.count].range.upperBound
        self.end()
        host.window?.makeFirstResponder(host)
        host.replaceQuietly(start..<end, with: "", caret: start)
    }

    /// Pastes several cells starting at this one, making the table bigger if they do not fit.
    func fill(with cells: TableContent) {
        guard let position, host.isEditable else { return }
        let last = Position(
            firstLine: position.firstLine, row: position.row + cells.rows.count - 1, column: position.column + cells.columnCount - 1)
        rewrite(last, placing: .end) { content in
            for (row, values) in cells.rows.enumerated() {
                for (column, value) in values.enumerated() {
                    content.set(value, row: position.row + row, column: position.column + column)
                }
            }
        }
    }

    func menu(addedTo menu: NSMenu?) -> NSMenu? {
        guard host.isEditable, position != nil else { return menu }
        let menu = menu ?? NSMenu()
        let tableMenu = NSMenu(title: "Table")
        for (index, group) in TableAction.menuGroups.enumerated() {
            if index > 0 { tableMenu.addItem(.separator()) }
            for action in group {
                let item = NSMenuItem(title: action.title, action: #selector(performMenuAction), keyEquivalent: "")
                item.target = self
                item.representedObject = action
                item.image = NSImage(systemSymbolName: action.systemImage, accessibilityDescription: nil)
                tableMenu.addItem(item)
            }
        }
        // The most used ones are directly in the menu, and all of them under "Table".
        var index = 0
        for action in [TableAction.insertRowBelow, .insertColumnAfter, .deleteRow, .deleteColumn] {
            let item = NSMenuItem(title: action.title, action: #selector(performMenuAction), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            menu.insertItem(item, at: index)
            index += 1
        }
        let submenu = NSMenuItem(title: "Table", action: nil, keyEquivalent: "")
        submenu.submenu = tableMenu
        menu.insertItem(submenu, at: index)
        menu.insertItem(.separator(), at: index + 1)
        return menu
    }

    @objc private func performMenuAction(_ item: NSMenuItem) {
        if let action = item.representedObject as? TableAction { perform(action) }
    }

    // MARK: Layout

    private func restyle(_ line: Int) { host.restyleTable(at: line) }

    /// Puts the editor over its cell and the buttons around the table.
    func layout() {
        if let position, let (layout, frame) = rowFrame(line: line(of: position)), position.column < layout.columnEdges.count - 1 {
            let text = layout.textFrame(row: position.row, column: position.column).offsetBy(dx: frame.minX, dy: frame.minY)
            editor.frame = text
            outline.frame = NSRect(
                x: frame.minX + layout.columnEdges[position.column], y: frame.minY,
                width: layout.columnEdges[position.column + 1] - layout.columnEdges[position.column] + 1, height: frame.height + 1)
            host.markdownLayout.hiddenCell = (host.lines[line(of: position)].range.lowerBound, position.column)
        }
        let shown = hoveredTable ?? position?.firstLine
        guard host.isEditable, let shown, let (firstLine, table) = table(at: shown), let first = rowFrame(line: firstLine),
              let last = rowFrame(line: firstLine + table.contentRows.count) ?? rowFrame(line: firstLine) else {
            controls.hide()
            return
        }
        controls.show(around: first.frame.union(table.body.isEmpty ? first.frame : last.frame), in: host, firstLine: firstLine)
    }

    func mouseMoved(to point: NSPoint) {
        // The buttons are outside of the table, so its area is a little bigger than what is drawn.
        let line = [0, -20].lazy.compactMap { offset in
            self.host.characterIndex(at: NSPoint(x: point.x, y: point.y + CGFloat(offset))).map(self.host.lineIndex)
        }.first { self.host.lines[$0].kind == .tableRow }
        var hovered = line.flatMap { table(at: $0)?.firstLine }
        if let line = hovered, let (_, frame) = rowFrame(line: line), point.x > frame.maxX + 30 || point.x < frame.minX - 10 { hovered = nil }
        guard hovered != hoveredTable else { return }
        hoveredTable = hovered
        layout()
    }

    @objc private func addRow() {
        guard let line = controls.firstLine, let (firstLine, table) = table(at: line) else { return }
        let count = table.contentRows.count
        rewrite(Position(firstLine: firstLine, row: count, column: 0), placing: .end) { $0.insertRow(at: count) }
    }

    @objc private func addColumn() {
        guard let line = controls.firstLine, let (firstLine, table) = table(at: line) else { return }
        let count = table.columnCount
        rewrite(Position(firstLine: firstLine, row: 0, column: count), placing: .end) { $0.insertColumn(at: count) }
    }
}

/// Frame around the cell being edited. It also hides the grid behind the editor.
private final class CellOutline: NSView {
    var isHeader = false {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        (isHeader ? Palette.block : Palette.page).setFill()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
        path.fill()
        path.lineWidth = 2
        Palette.link.setStroke()
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Buttons next to a table that add a row or a column.
@MainActor
private final class TableControls {
    private static let thickness: CGFloat = 14

    private let rowButton: NSButton
    private let columnButton: NSButton
    private(set) var firstLine: Int?

    init(target: AnyObject, addRow: Selector, addColumn: Selector) {
        func button(_ label: String, _ action: Selector) -> NSButton {
            let button = AddButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: label) ?? NSImage(), target: target, action: action)
            button.isBordered = false
            button.symbolConfiguration = .init(pointSize: 9, weight: .bold)
            button.contentTintColor = Palette.mutedText
            button.refusesFirstResponder = true
            button.toolTip = label
            button.setAccessibilityLabel(label)
            return button
        }
        rowButton = button("Add Row", addRow)
        columnButton = button("Add Column", addColumn)
    }

    func show(around table: NSRect, in view: NSView, firstLine: Int) {
        self.firstLine = firstLine
        for button in [rowButton, columnButton] where button.superview !== view { view.addSubview(button) }
        rowButton.frame = NSRect(x: table.minX, y: table.maxY + 3, width: table.width, height: Self.thickness)
        columnButton.frame = NSRect(x: table.maxX + 3, y: table.minY, width: Self.thickness, height: table.height)
    }

    func hide() {
        firstLine = nil
        rowButton.removeFromSuperview()
        columnButton.removeFromSuperview()
    }

    private final class AddButton: NSButton {
        override func draw(_ dirtyRect: NSRect) {
            Palette.block.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
            super.draw(dirtyRect)
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    }
}
