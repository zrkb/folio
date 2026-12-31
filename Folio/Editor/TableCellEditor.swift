import AppKit

/// Editor of one table cell, placed over the grid. It shows the cell's text with real line breaks.
final class TableCellEditor: MarkdownTextView {
    unowned let owner: TableEditing

    init(owner: TableEditing, images: ImageCache) {
        self.owner = owner
        super.init(images: images)
        isVerticallyResizable = false
        autoresizingMask = []
        usesFindBar = false
        setAccessibilityLabel("Table cell")
    }

    override var allowsBlocks: Bool { false }
    override var tables: TableEditing { owner }
    override func parse(_ text: [UInt16]) -> [MarkdownLine] { MarkdownLineParser.parseCell(text) }
    override func updateMargins(for width: CGFloat? = nil) {}

    /// The whole cell shows its syntax while it is edited, so its size does not depend on the caret.
    override func updateActiveLine() {
        markdownLayout.setActiveRange(isEditable ? NSRange(location: 0, length: units.count) : nil)
    }

    func load(cell text: String) {
        _ = finishEdit()
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: styler.baseAttributes))
        restyleEverything()
    }

    /// Whether the text is changing, so the selection is not meaningful yet.
    var isChangingText: Bool { stateBeforeEdit != nil }

    // MARK: Focus

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.owner.editorMayHaveLostFocus() } }
        return accepted
    }

    override func cancelOperation(_ sender: Any?) { owner.leave(.after) }

    // MARK: Keys

    override func insertTab(_ sender: Any?) { owner.goToNextCell() }
    override func insertBacktab(_ sender: Any?) { owner.goToPreviousCell() }

    override func insertNewline(_ sender: Any?) {
        // Shift adds a line to the cell. Return alone moves down, like in a spreadsheet.
        if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            insertLineBreak(sender)
        } else {
            owner.goToRowBelow()
        }
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertLineBreak(sender) }
    override func insertLineBreak(_ sender: Any?) { insertText("\n", replacementRange: selectedRange()) }

    override func moveUp(_ sender: Any?) {
        if isCaretOnEdge(top: true) { owner.moveVertically(by: -1) } else { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        if isCaretOnEdge(top: false) { owner.moveVertically(by: 1) } else { super.moveDown(sender) }
    }

    override func moveLeft(_ sender: Any?) {
        if selectedRange() == NSRange(location: 0, length: 0) { owner.goToPreviousCell() } else { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        if selectedRange() == NSRange(location: units.count, length: 0) {
            owner.goToNextCell(placing: .start, addsRow: false)
        } else {
            super.moveRight(sender)
        }
    }

    override func deleteBackward(_ sender: Any?) {
        if units.isEmpty, owner.removeEmptyRow() { return }
        if selectedRange() == NSRange(location: 0, length: 0) { return }
        super.deleteBackward(sender)
    }

    override func moveLinesUp(_ sender: Any?) { owner.perform(.moveRowUp) }
    override func moveLinesDown(_ sender: Any?) { owner.perform(.moveRowDown) }

    /// The first time selects the cell, and the second one the whole note.
    override func selectAll(_ sender: Any?) {
        if selectedRange().length == units.count { owner.selectWholeNote() } else { super.selectAll(sender) }
    }

    private func isCaretOnEdge(top: Bool) -> Bool {
        guard selectedRange().length == 0, !units.isEmpty else { return selectedRange().length == 0 }
        let caret = selectedRange().location
        if caret == units.count, markdownLayout.extraLineFragmentTextContainer != nil { return !top }
        let glyph = markdownLayout.glyphIndexForCharacter(at: min(caret, units.count - 1))
        var line = NSRange()
        markdownLayout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        return top ? line.location == 0
            : NSMaxRange(line) >= markdownLayout.numberOfGlyphs && markdownLayout.extraLineFragmentTextContainer == nil
    }

    /// Searching is about the whole note.
    override func performTextFinderAction(_ sender: Any?) { owner.find(sender) }

    // MARK: Paste

    /// A cell has only text.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.folioMarkdown, .string] }

    override func paste(_ sender: Any?) {
        if let cells = NSPasteboard.general.string(forType: .string).flatMap({ TableContent(separated: $0, by: "\t") }) {
            owner.fill(with: cells)
        } else {
            super.paste(sender)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { owner.menu(addedTo: super.menu(for: event)) }
}
