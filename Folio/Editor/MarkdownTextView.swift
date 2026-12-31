import AppKit
import UniformTypeIdentifiers

/// Plain-text Markdown editor. The first line is the note's title and the rest is its body, both stored
/// literally: what the text storage holds is what gets saved.
class MarkdownTextView: NSTextView, NSTextStorageDelegate {
    var theme = EditorTheme() {
        didSet {
            guard theme != oldValue else { return }
            updateMargins()
            restyleEverything()
            if allowsBlocks { tables.reopen() }
        }
    }
    var options = EditorOptions() {
        didSet {
            guard options != oldValue else { return }
            if options.checksSpelling != isContinuousSpellCheckingEnabled { isContinuousSpellCheckingEnabled = options.checksSpelling }
            if options.accent != oldValue.accent {
                applyColors()
                restyleEverything()
            }
            updateActiveLine()
        }
    }
    override var isEditable: Bool {
        didSet {
            guard isEditable != oldValue else { return }
            // The system stops checking a text that cannot be edited, but leaves the marks it already made.
            if !isEditable { setSpellingState(0, range: NSRange(location: 0, length: units.count)) }
            updateActiveLine()
            if allowsBlocks { tables.close() }
        }
    }
    /// Checkboxes also work while reading, but not in the trash.
    var allowsCheckingTasks = true
    var onExit: (() -> Void)?
    var onFilesReceived: (([URL]) -> [String])?
    var onImageReceived: ((Data, String) -> String?)?

    /// Called when the caret enters or leaves a table.
    var onTableFocus: ((Bool) -> Void)?

    let images: ImageCache
    let markdownLayout: MarkdownLayoutManager
    private(set) var units: [UInt16] = []
    private(set) var lines: [MarkdownLine] = []
    private var pendingEdits: [NSRange] = []
    private var styledFenceCount = 0
    private let cellCache = TableCellCache()
    private lazy var tableEditing = TableEditing(host: self)
    /// Set when focus was requested before the view was in a window.
    private var isWaitingForFocus = false
    private var styledColumnWidth: CGFloat = 0
    private var isTrackingMouse = false
    /// Selection and length of the text before the edit in progress.
    private(set) var stateBeforeEdit: (selection: NSRange, length: Int)?
    private var typingRun: TypingRun?

    init(images: ImageCache) {
        self.images = images
        markdownLayout = MarkdownLayoutManager()
        let storage = NSTextStorage()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        storage.addLayoutManager(markdownLayout)
        markdownLayout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        retainedStorage = storage

        markdownLayout.imageProvider = { [images] url in MainActor.assumeIsolated { images.image(at: url) } }
        storage.delegate = self
        configure()
    }

    /// A manually built text stack is owned from the storage down, so the view has to keep it alive.
    private var retainedStorage: NSTextStorage?

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configure() {
        isRichText = false
        importsGraphics = false
        // The history belongs to the library, so it also covers what happens outside the editor.
        allowsUndo = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = .width
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        drawsBackground = false
        applyColors()
        // Substitutions would rewrite Markdown syntax and pasted commands.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = true
        setAccessibilityLabel("Note")
        registerForDraggedTypes(readablePasteboardTypes)
    }

    private func applyColors() {
        insertionPointColor = Palette.accent
        linkTextAttributes = [
            .foregroundColor: Palette.link,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
    }

    /// Remembers the choice when it is made from the menu of the system.
    override func toggleContinuousSpellChecking(_ sender: Any?) {
        super.toggleContinuousSpellChecking(sender)
        UserDefaults.standard.set(isContinuousSpellCheckingEnabled, forKey: EditorOptions.checksSpellingKey)
    }

    // MARK: Document

    /// The note's title: everything before the first line break.
    var noteTitle: String { text(in: lines.first?.range ?? 0..<0) }

    /// The note's Markdown: everything after the first line break.
    var noteBody: String { lines.count > 1 ? text(in: lines[1].range.lowerBound..<units.count) : "" }

    nonisolated static func singleLine(_ title: String) -> String {
        title.components(separatedBy: .newlines).joined(separator: " ")
    }

    nonisolated static func document(title: String, body: String) -> String { singleLine(title) + "\n" + body }

    func load(title: String, body: String) {
        tables.reset()
        typingRun = nil
        stateBeforeEdit = nil
        let document = Self.document(title: title, body: body)
        textStorage?.setAttributedString(NSAttributedString(string: document, attributes: styler.baseAttributes))
        restyleEverything()
        setSelectedRange(NSRange(location: 0, length: 0))
        scroll(.zero)
    }

    /// Shows text that changed outside the editor, such as after an undo. Replaces only what is different, so the
    /// note does not jump, and the selection and the table cell being edited stay where they were.
    func update(title: String, body: String) {
        let document = Array(Self.document(title: title, body: body).utf16)
        let difference = TextDifference(from: units, to: document)
        let selection = selectedRange()
        let cellStart = tables.cellStart.map(difference.moved)
        textStorage?.replaceCharacters(
            in: NSRange(difference.removed), with: String(decoding: document[difference.inserted], as: UTF16.self))
        didChangeText()
        let start = difference.moved(selection.location)
        setSelectedRange(NSRange(location: start, length: difference.moved(NSMaxRange(selection)) - start))
        typingRun = nil
        tables.noteDidChange(cellStart: cellStart)
    }

    func reveal(_ range: NSRange, selecting selection: NSRange) {
        if selection.length == 0, tables.reveal(selection.location) { return }
        let everything = NSRange(location: 0, length: units.count)
        setSelectedRange(selection.intersection(everything) ?? NSRange(location: everything.length, length: 0))
        let visible = range.intersection(everything) ?? selectedRange()
        // A view that was just created has no size to scroll in yet.
        if window == nil {
            DispatchQueue.main.async { [weak self] in self?.scrollRangeToVisible(visible) }
        } else {
            scrollRangeToVisible(visible)
        }
    }

    /// Moves the keyboard focus here, now or as soon as the view is on screen.
    func requestFocus() {
        if let window { window.makeFirstResponder(self) } else { isWaitingForFocus = true }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard isWaitingForFocus, window != nil else { return }
        isWaitingForFocus = false
        DispatchQueue.main.async { [weak self] in self?.requestFocus() }
    }

    // MARK: Styling

    private var columnWidth: CGFloat { max(100, bounds.width - textContainerInset.width * 2) }

    var styler: MarkdownStyler {
        MarkdownStyler(
            theme: theme, images: images, cells: cellCache, availableWidth: columnWidth,
            editedCell: allowsBlocks ? tables.editedPipe : nil)
    }

    // MARK: Table cells

    /// Edits the tables of the note. The editor of a cell answers with the one it belongs to.
    var tables: TableEditing { tableEditing }

    /// Whether the text can have lists, tables and other blocks. Table cells cannot.
    var allowsBlocks: Bool { true }

    func parse(_ text: [UInt16]) -> [MarkdownLine] { MarkdownLineParser.parseDocument(text) }

    func restyleTable(at line: Int) {
        guard let textStorage, lines.indices.contains(line) else { return }
        let rows = tableLines(around: line...line)
        styler.style(textStorage, text: units, lines: lines[rows])
        needsDisplay = true
    }

    /// Adds the rest of the table to some lines, because its rows depend on each other.
    private func tableLines(around range: ClosedRange<Int>) -> ClosedRange<Int> {
        var first = range.lowerBound, last = range.upperBound
        while first > 0, lines[first - 1].kind == .tableRow { first -= 1 }
        while last + 1 < lines.count, lines[last + 1].kind == .tableRow { last += 1 }
        return first...last
    }

    /// Changes the text while another view has the focus, leaving the caret where it belongs.
    func replaceQuietly(_ range: Range<Int>, with text: String, caret: Int) {
        let replacement = Array(text.utf16)
        let difference = TextDifference(from: Array(units[range]), to: replacement)
        let selection = NSRange(location: caret, length: 0)
        guard !difference.removed.isEmpty || !difference.inserted.isEmpty else { return setSelectedRange(selection) }
        let removed = NSRange(
            location: range.lowerBound + difference.removed.lowerBound, length: difference.removed.count)
        let inserted = String(decoding: replacement[difference.inserted], as: UTF16.self)
        guard shouldChangeText(in: removed, replacementString: inserted) else { return }
        textStorage?.replaceCharacters(in: removed, with: inserted)
        setSelectedRange(selection)
        didChangeText()
    }

    /// Puts the caret at the start of a line, adding the line if the note ends before it.
    func moveCaret(toLine index: Int) {
        if index >= lines.count {
            replace(NSRange(location: units.count, length: 0), with: "\n", selecting: NSRange(location: units.count + 1, length: 0))
        } else {
            setSelectedRange(NSRange(location: lines[index].prefix.upperBound, length: 0))
        }
    }

    func restyleEverything() {
        guard let textStorage else { return }
        pendingEdits = []
        styledFenceCount = fenceCount
        styledColumnWidth = columnWidth
        styler.style(textStorage, text: units, lines: lines[...])
        updateTypingAttributes()
        updateActiveLine()
        if allowsBlocks { tables.layout() }
        needsDisplay = true
    }

    private var fenceCount: Int { lines.count { $0.kind == .fence } }

    /// An empty line has no text to take attributes from, so the caret needs them from here.
    private func updateTypingAttributes() {
        typingAttributes = currentLine?.kind == .title ? styler.titleAttributes : styler.baseAttributes
    }

    nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            // Parsed right away so caret movement never sees outdated lines. Styling waits for the edit to end.
            units = Array(self.string.utf16)
            lines = parse(units)
            pendingEdits.append(editedRange)
        }
    }

    override func didChangeText() {
        if !hasMarkedText() { styleEditedLines() }
        super.didChangeText()
    }

    private func styleEditedLines() {
        guard let textStorage else { return }
        guard pendingEdits.count == 1, let edit = pendingEdits.first, fenceCount == styledFenceCount else {
            restyleEverything()
            return
        }
        pendingEdits = []
        let touched = tableLines(around: lineIndex(at: edit.location)...lineIndex(at: NSMaxRange(edit)))
        // Fences change the meaning of the lines below.
        if lines[touched].contains(where: { $0.kind == .fence }) {
            restyleEverything()
        } else {
            styler.style(textStorage, text: units, lines: lines[touched])
            updateTypingAttributes()
            updateActiveLine()
            if allowsBlocks { tables.layout() }
        }
    }

    func lineIndex(at location: Int) -> Int {
        var low = 0, high = lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lines[middle].range.lowerBound <= location { low = middle } else { high = middle - 1 }
        }
        return max(low, 0)
    }

    private var currentLine: MarkdownLine? {
        lines.isEmpty ? nil : lines[lineIndex(at: selectedRange().location)]
    }

    private var selectedLines: ArraySlice<MarkdownLine> {
        guard !lines.isEmpty else { return [] }
        let selection = selectedRange()
        let last = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        return lines[lineIndex(at: selection.location)...lineIndex(at: last)]
    }

    // MARK: Active line

    func selectionDidChange() {
        updateTypingAttributes()
        updateActiveLine()
    }

    /// Whether there is a caret. A note that is only being read never shows its syntax.
    private var isEditing: Bool { isEditable && window?.firstResponder === self }

    func updateActiveLine() {
        guard !isTrackingMouse else { return }
        let selection = selectedRange()
        if isEditing, selection.length == 0, currentLine?.kind == .tableRow {
            // Later, because the focus cannot change in the middle of an edit.
            DispatchQueue.main.async { [weak self] in
                if let self, isEditing { tables.enterAtCaret() }
            }
        }
        if options.showsAllSyntax, isEditable {
            // Longer than any note, so it does not change while typing.
            markdownLayout.setActiveRange(NSRange(location: 0, length: Int.max / 2))
            return
        }
        guard isEditing, let line = currentLine, NSMaxRange(selection) <= line.range.upperBound else {
            markdownLayout.setActiveRange(nil)
            return
        }
        // The line break is included so that an empty line still counts as active.
        markdownLayout.setActiveRange(NSRange(line.range.lowerBound..<min(line.range.upperBound + 1, units.count)))
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.updateActiveLine() } }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            if !options.showsAllSyntax { markdownLayout.setActiveRange(nil) }
            DispatchQueue.main.async { [weak self] in self?.updateActiveLine() }
        }
        return accepted
    }

    /// Moves a caret that would land inside a bullet, checkbox or image to the nearest visible position.
    func visibleCaretLocation(_ proposed: Int, movingFrom old: Int) -> Int {
        guard !lines.isEmpty else { return proposed }
        let line = lines[lineIndex(at: proposed)]
        switch line.kind {
        case .bullet, .task:
            guard line.prefix.contains(proposed) else { return proposed }
            let isMovingLeft = old == line.prefix.upperBound && proposed < old
            return isMovingLeft && line.range.lowerBound > 0 ? line.range.lowerBound - 1 : line.prefix.upperBound
        case .image:
            guard proposed > line.range.lowerBound, proposed < line.range.upperBound else { return proposed }
            return old >= line.range.upperBound ? line.range.lowerBound : line.range.upperBound
        default:
            return proposed
        }
    }

    override func moveToLeftEndOfLine(_ sender: Any?) {
        if isAtListContentStart { return }
        super.moveToLeftEndOfLine(sender)
    }

    override func moveToBeginningOfLine(_ sender: Any?) {
        if isAtListContentStart { return }
        super.moveToBeginningOfLine(sender)
    }

    private var isAtListContentStart: Bool {
        guard let line = currentLine, selectedRange().length == 0, line.isListItem else { return false }
        return selectedRange().location == line.prefix.upperBound
    }

    // MARK: Layout

    func updateMargins(for width: CGFloat? = nil) {
        let margin = max(EditorTheme.minimumMargin, (((width ?? frame.width) - theme.columnWidth) / 2).rounded(.down))
        if textContainerInset.width != margin { textContainerInset = NSSize(width: margin, height: 24) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        // Text that wraps differently moves the scroll position, even in a note that is still at the top.
        let isAtTop = (enclosingScrollView?.contentView.bounds.minY ?? 0) <= 0
        defer { if isAtTop, let clip = enclosingScrollView?.contentView, clip.bounds.minY > 0 { scroll(.zero) } }
        updateMargins(for: newSize.width)
        super.setFrameSize(newSize)

        let dependsOnWidth = lines.contains {
            switch $0.kind {
            case .image, .tableRow: true
            default: false
            }
        }
        if dependsOnWidth, abs(columnWidth - styledColumnWidth) > 0.5 { restyleEverything() }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard allowsBlocks, isEditable, lines.first?.range.isEmpty ?? true else { return }
        "Title".draw(at: textContainerOrigin, withAttributes: [.font: theme.titleFont, .foregroundColor: Palette.faint])
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = checkboxLineIndex(at: point) {
            setTasksDone(nil, lineIndexes: [index])
            return
        }
        if let block = codeBlock(atCopyButton: point) {
            copyCode(of: block)
            return
        }
        if allowsBlocks, !event.modifierFlags.contains(.shift) {
            if let position = tables.position(at: point) {
                tables.begin(position, placing: .mouse(event))
                return
            }
            // Under a table that ends the note there is no line to click on.
            if isEditable, let last = lines.last, last.kind == .tableRow, tables.position(atCharacter: last.range.lowerBound) != nil,
               let index = characterIndex(at: point), lineIndex(at: index) == lines.count - 1 {
                window?.makeFirstResponder(self)
                moveCaret(toLine: lines.count)
                return
            }
        }
        isTrackingMouse = true
        super.mouseDown(with: event)
        isTrackingMouse = false
        updateActiveLine()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if allowsBlocks, let position = tables.position(at: point) {
            tables.begin(position, placing: .end)
            return tables.menu(addedTo: super.menu(for: event))
        }
        let menu = super.menu(for: event)
        if selectedRange().length > 0, let menu {
            let copy = menu.items.firstIndex { $0.action == #selector(NSText.copy(_:)) } ?? 0
            menu.insertItem(NSMenuItem(title: "Copy as Markdown", action: #selector(copyAsMarkdown), keyEquivalent: ""), at: copy + 1)
        }
        return menu
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard allowsBlocks else { return }
        let point = convert(event.locationInWindow, from: nil)
        tables.mouseMoved(to: point)
        if checkboxLineIndex(at: point) != nil || codeBlock(atCopyButton: point) != nil { NSCursor.pointingHand.set() }
    }

    /// Index of the character at a point of the view, even if it is past the end of its line.
    func characterIndex(at point: NSPoint) -> Int? {
        guard let textContainer, !units.isEmpty else { return nil }
        let location = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        return markdownLayout.characterIndexForGlyph(at: markdownLayout.glyphIndex(for: location, in: textContainer))
    }

    private func checkboxLineIndex(at point: NSPoint) -> Int? {
        guard allowsCheckingTasks, let textContainer, !lines.isEmpty else { return nil }
        let location = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = markdownLayout.glyphIndex(for: location, in: textContainer)
        let index = lineIndex(at: markdownLayout.characterIndexForGlyph(at: glyph))
        guard case .task = lines[index].kind else { return nil }
        var isHit = false
        let marker = NSRange(location: lines[index].markerStart, length: 1)
        markdownLayout.enumerateDecorations(in: marker) { decoration, character in
            isHit = markdownLayout.frame(of: decoration, at: character).insetBy(dx: -4, dy: -4).contains(location)
        }
        return isHit ? index : nil
    }

    // MARK: Copy

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.folioMarkdown, .string, .html] }

    override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let copied = copiedText else { return false }
        copied.write(to: pasteboard, asMarkdown: CopyFormat.current == .markdown)
        return true
    }

    private var copiedText: CopiedText? {
        guard let selection = Range(selectedRange()), !selection.isEmpty else { return nil }
        // Unlike the lines of a formatting command, a line break at the end counts.
        return CopiedText(selection, of: lines[lineIndex(at: selection.lowerBound)...lineIndex(at: selection.upperBound)], in: units)
    }

    @objc func copyAsMarkdown(_ sender: Any?) {
        guard let copiedText else {
            NSSound.beep()
            return
        }
        copiedText.write(to: .general, asMarkdown: true)
    }

    /// Characters of the code block whose copy button is at a point.
    private func codeBlock(atCopyButton point: NSPoint) -> NSRange? {
        guard let index = characterIndex(at: point), let block = markdownLayout.codeBlock(at: index) else { return nil }
        let location = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        return markdownLayout.copyButtonFrame(of: block).insetBy(dx: -6, dy: -6).contains(location) ? block : nil
    }

    private func copyCode(of block: NSRange) {
        guard let range = Range(block) else { return }
        let code = lines[lineIndex(at: range.lowerBound)...lineIndex(at: range.upperBound - 1)].filter { $0.kind == .code }
        guard let first = code.first, let last = code.last else { return }
        CopiedText(first.range.lowerBound..<last.range.upperBound, of: code[...], in: units).write(to: .general, asMarkdown: false)
        markdownLayout.copiedBlock = block.location
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            self?.markdownLayout.copiedBlock = nil
        }
    }

    // MARK: Undo

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        let isAllowed = super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        if isAllowed, stateBeforeEdit == nil { stateBeforeEdit = (selectedRange(), units.count) }
        return isAllowed
    }

    /// Describes the edit that just ended, for the undo history.
    func finishEdit() -> TextEdit {
        guard let before = stateBeforeEdit else { return TextEdit() }
        stateBeforeEdit = nil
        let previous = typingRun
        typingRun = keystroke(from: before.selection, change: units.count - before.length)
        return TextEdit(
            selection: before.selection, isTyping: typingRun != nil,
            continuesTyping: typingRun?.continues(previous, from: before.selection) ?? false)
    }

    /// Recognizes an edit that typed or deleted one character.
    private func keystroke(from selection: NSRange, change: Int) -> TypingRun? {
        let caret = selectedRange()
        guard caret.length == 0 else { return nil }
        if selection.length == 0, change < 0, caret.location == selection.location + change {
            return TypingRun(kind: .deleting, caret: caret.location)
        }
        let typedLength = change + selection.length
        guard typedLength > 0, caret.location == selection.location + typedLength else { return nil }
        let typed = text(in: selection.location..<caret.location)
        return typed.count == 1 ? TypingRun(kind: typed == "\n" ? .startingLine : .typing, caret: caret.location) : nil
    }

    // MARK: Spelling

    override func setSpellingState(_ value: Int, range: NSRange) {
        super.setSpellingState(isCode(at: range.location) ? 0 : value, range: range)
    }

    private func isCode(at index: Int) -> Bool {
        guard let textStorage, index < textStorage.length else { return false }
        let attributes = textStorage.attributes(at: index, effectiveRange: nil)
        return attributes[.markdownBackground] as? Int == BlockBackground.code.rawValue
            || attributes[.markdownInlineBackground] as? Int == InlineBackground.code.rawValue
    }

    // MARK: Editing

    override func cancelOperation(_ sender: Any?) {
        if let onExit { onExit() } else { super.cancelOperation(sender) }
    }

    private func replace(_ range: NSRange, with text: String, selecting selection: NSRange? = nil) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
        if let selection { setSelectedRange(selection) }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        // Text typed next to an image goes on its own line, otherwise the image would stop being one.
        guard allowsBlocks else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        if let line = currentLine, case .image = line.kind, selectedRange().length == 0, !hasMarkedText() {
            if selectedRange().location == line.range.upperBound {
                super.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
            } else if selectedRange().location == line.range.lowerBound {
                replace(selectedRange(), with: "\n", selecting: selectedRange())
            }
        }
        super.insertText(string, replacementRange: replacementRange)

        // "[] " at the start of a line is a shortcut for a checkbox.
        if string as? String == " ", let line = currentLine, line.kind == .paragraph {
            let caret = selectedRange().location
            let typed = String(decoding: units[line.range.lowerBound..<caret], as: UTF16.self)
            if typed == "[] " {
                replace(
                    NSRange(line.range.lowerBound..<caret), with: "- [ ] ",
                    selecting: NSRange(location: line.range.lowerBound + 6, length: 0))
            }
        }
    }

    override func insertNewline(_ sender: Any?) {
        // Return at the end of the title goes to the body. It adds a line only if the first one is taken.
        if lines.count > 1, lines[1].isBlankOrEmptyItem,
           selectedRange() == NSRange(location: lines[0].range.upperBound, length: 0) {
            setSelectedRange(NSRange(location: lines[1].range.upperBound, length: 0))
            return
        }
        guard let line = currentLine, selectedRange().location >= line.prefix.upperBound else {
            super.insertNewline(sender)
            return
        }
        if startTable(with: line) { return }
        let indent = text(in: line.range.lowerBound..<line.markerStart)
        let marker: String
        switch line.kind {
        case .bullet: marker = text(in: line.markerStart..<line.prefix.upperBound)
        case .task: marker = "- [ ] "
        case .ordered(_, let number):
            if !line.content.isEmpty {
                splitOrderedItem(line, number: number)
                return
            }
            marker = ""
        case .quote: marker = "> "
        case .code:
            let leading = units[line.range].prefix { $0.isBlank }
            super.insertText("\n" + String(decoding: leading, as: UTF16.self), replacementRange: selectedRange())
            return
        default:
            super.insertNewline(sender)
            return
        }
        if line.content.isEmpty {
            removeOneLevel(from: line)
        } else {
            super.insertText("\n" + indent + marker, replacementRange: selectedRange())
        }
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length == 0, let line = currentLine else {
            super.deleteBackward(sender)
            return
        }
        if line.isListItem, selection.location == line.prefix.upperBound {
            removeOneLevel(from: line)
        } else if case .image = line.kind, selection.location == line.range.upperBound {
            replace(NSRange(line.range), with: "", selecting: NSRange(location: line.range.lowerBound, length: 0))
        } else if selection.location == line.range.lowerBound, let previous = tables.position(atCharacter: max(0, selection.location - 1)) {
            // Joining the line with the table would break its last row.
            if line.range.isEmpty { replace(NSRange(location: selection.location - 1, length: 1), with: "") }
            tables.begin(.init(firstLine: previous.firstLine, row: .max, column: .max), placing: .end)
        } else if selection.location == line.range.lowerBound, selection.location > 0, isJoiningAnImage(with: line) {
            setSelectedRange(NSRange(location: selection.location - 1, length: 0))
        } else {
            super.deleteBackward(sender)
        }
    }

    override func deleteForward(_ sender: Any?) {
        let selection = selectedRange()
        if allowsBlocks, selection.length == 0, let line = currentLine, selection.location == line.range.upperBound,
           let next = tables.position(atCharacter: min(selection.location + 1, units.count)) {
            if line.range.isEmpty, line.kind != .title { replace(NSRange(location: selection.location, length: 1), with: "") }
            tables.begin(.init(firstLine: line.range.isEmpty && line.kind != .title ? next.firstLine - 1 : next.firstLine, row: 0, column: 0), placing: .start)
            return
        }
        super.deleteForward(sender)
    }

    /// Return after typing `| Name | Price |` turns that line into the header of a table.
    private func startTable(with line: MarkdownLine) -> Bool {
        let index = lineIndex(at: line.range.lowerBound)
        guard line.kind == .tableRow, selectedRange() == NSRange(location: line.range.upperBound, length: 0),
              index == 0 || lines[index - 1].kind != .tableRow, index + 1 == lines.count || lines[index + 1].kind != .tableRow,
              let row = MarkdownTable.row(line, in: units), !row.isDelimiter(in: units) else { return false }
        let cells = (0..<row.cellCount).map { text(in: row.cell($0, in: units)) }
        let content = TableContent(rows: [cells, cells.map { _ in "" }])
        replace(NSRange(line.range), with: content.lines.joined(separator: "\n"))
        tables.begin(.init(firstLine: index, row: 1, column: 0), placing: .start)
        return true
    }

    /// Whether removing the line break before a line would put an image and other text on the same line.
    private func isJoiningAnImage(with line: MarkdownLine) -> Bool {
        let previous = lines[lineIndex(at: line.range.lowerBound - 1)]
        guard !line.range.isEmpty, !previous.range.isEmpty else { return false }
        return [line, previous].contains { if case .image = $0.kind { true } else { false } }
    }

    override func insertTab(_ sender: Any?) {
        if selectedLines.contains(where: \.isListItem) {
            changeIndentation { "\t" + $0 }
        } else {
            super.insertTab(sender)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        changeIndentation(Self.outdented)
    }

    private static func outdented(_ line: String) -> String {
        if line.hasPrefix("\t") { return String(line.dropFirst()) }
        return String(line.dropFirst(min(2, line.prefix { $0 == " " }.count)))
    }

    private func changeIndentation(_ transform: (String) -> String) {
        rewriteSelectedLines { transform(text(in: $0.range)) }
    }

    private func removeOneLevel(from line: MarkdownLine) {
        let indent = text(in: line.range.lowerBound..<line.markerStart)
        if indent.isEmpty {
            replace(NSRange(line.prefix), with: "", selecting: NSRange(location: line.range.lowerBound, length: 0))
        } else {
            let shorter = Self.outdented(indent)
            replace(
                NSRange(line.range.lowerBound..<line.markerStart), with: shorter,
                selecting: NSRange(location: line.prefix.upperBound - (indent.utf16.count - shorter.utf16.count), length: 0))
        }
    }

    func text(in range: Range<Int>) -> String {
        String(decoding: units[range], as: UTF16.self)
    }

    /// Rewrites every selected line as a single undoable edit.
    private func rewriteSelectedLines(_ transform: (MarkdownLine) -> String) {
        rewrite(selectedLines, transform)
    }

    private func rewrite(_ target: ArraySlice<MarkdownLine>, _ transform: (MarkdownLine) -> String) {
        guard let first = target.first, let last = target.last else { return }
        let selection = selectedRange()
        let range = NSRange(first.range.lowerBound..<last.range.upperBound)
        let result = target.map(transform).joined(separator: "\n")
        guard result != text(in: first.range.lowerBound..<last.range.upperBound) else { return }
        let change = result.utf16.count - range.length
        let newSelection = if selection.length == 0 {
            NSRange(location: max(range.location, selection.location + change), length: 0)
        } else {
            NSRange(location: range.location, length: result.utf16.count)
        }
        replace(range, with: result, selecting: newSelection)
    }

    // MARK: Moving lines

    @objc func moveLinesUp(_ sender: Any?) { moveSelectedLines(up: true) }
    @objc func moveLinesDown(_ sender: Any?) { moveSelectedLines(up: false) }

    private func moveSelectedLines(up isUp: Bool) {
        let target = selectedLines
        // The first line is the title, which stays where it is.
        guard target.startIndex > 0, !target.isEmpty,
              let neighbors = neighborLines(of: target.startIndex..<target.endIndex, before: isUp) else {
            NSSound.beep()
            return
        }
        let selection = selectedRange()
        let moved = target.map { text(in: $0.range) }, skipped = lines[neighbors].map { text(in: $0.range) }
        let region = min(neighbors.lowerBound, target.startIndex)..<max(neighbors.upperBound, target.endIndex)
        let distance = skipped.reduce(0) { $0 + $1.utf16.count + 1 }
        rewriteLines(
            region, with: isUp ? moved + skipped : skipped + moved,
            selecting: NSRange(location: selection.location + (isUp ? -distance : distance), length: selection.length))
    }

    /// Lines to jump over. Tables and code blocks are jumped as a whole, so nothing ends up inside them.
    private func neighborLines(of target: Range<Int>, before isUp: Bool) -> Range<Int>? {
        let index = isUp ? target.lowerBound - 1 : target.upperBound
        guard index > 0, index < lines.count else { return nil }
        let kind = lines[index].kind
        func isPart(_ line: MarkdownLine) -> Bool {
            kind == .tableRow ? line.kind == .tableRow : line.kind == .code || line.kind == .fence
        }
        if lines[target].contains(where: isPart) {
            // Inside a block, lines move one by one and stay in it.
            return kind == .code || kind == .tableRow ? index..<(index + 1) : nil
        }
        guard kind == .tableRow || kind == .code || kind == .fence else { return index..<(index + 1) }
        if isUp {
            return ((lines[..<index].lastIndex { !isPart($0) }.map { $0 + 1 }) ?? 0)..<(index + 1)
        }
        return index..<(lines[index...].firstIndex { !isPart($0) } ?? lines.count)
    }

    /// Return in the middle of a numbered list: the items below move one number up.
    private func splitOrderedItem(_ line: MarkdownLine, number: Int) {
        let selection = selectedRange()
        guard NSMaxRange(selection) <= line.range.upperBound else {
            super.insertText("\n", replacementRange: selection)
            return
        }
        let index = lineIndex(at: line.range.lowerBound)
        let first = text(in: line.range.lowerBound..<selection.location)
        let marker = text(in: line.range.lowerBound..<line.markerStart) + "\(number + 1). "
        rewriteLines(
            index..<(index + 1), with: [first, marker + text(in: NSMaxRange(selection)..<line.range.upperBound)],
            selecting: NSRange(location: selection.location + 1 + marker.utf16.count, length: 0))
    }

    /// Replaces some lines and fixes the numbers of the list they are in, as a single edit.
    private func rewriteLines(_ region: Range<Int>, with replacement: [String], selecting selection: NSRange) {
        let start = lines[..<region.lowerBound].lastIndex { !$0.isListItem }.map { $0 + 1 } ?? 0
        let end = lines[region.upperBound...].firstIndex { !$0.isListItem } ?? lines.count
        let before = lines[start..<region.lowerBound].map { text(in: $0.range) }
        let after = lines[region.upperBound..<end].map { text(in: $0.range) }
        let old = before + replacement + after
        let new = OrderedList.renumbered(old)

        // Longer or shorter numbers above the selection move it.
        var shift = 0
        var offset = lines[start].range.lowerBound
        for (oldLine, newLine) in zip(old, new) where offset <= selection.location {
            shift += newLine.utf16.count - oldLine.utf16.count
            offset += oldLine.utf16.count + 1
        }
        let range = lines[start].range.lowerBound..<lines[end - 1].range.upperBound
        let result = Array(new.joined(separator: "\n").utf16)
        let difference = TextDifference(from: Array(units[range]), to: result)
        guard !difference.removed.isEmpty || !difference.inserted.isEmpty else { return }
        replace(
            NSRange((range.lowerBound + difference.removed.lowerBound)..<(range.lowerBound + difference.removed.upperBound)),
            with: String(decoding: result[difference.inserted], as: UTF16.self),
            selecting: NSRange(location: selection.location + shift, length: selection.length))
    }

    // MARK: Tasks

    /// - Parameter isDone: `nil` toggles each task.
    private func setTasksDone(_ isDone: Bool?, lineIndexes: [Int]) {
        for index in lineIndexes {
            guard case .task(_, let wasDone) = lines[index].kind else { continue }
            let box = NSRange(location: lines[index].markerStart + 3, length: 1)
            // A note that is being read can still have its tasks checked.
            let wasEditable = isEditable
            isEditable = true
            replace(box, with: isDone ?? !wasDone ? "x" : " ", selecting: selectedRange())
            isEditable = wasEditable
        }
    }

    // MARK: Formatting commands

    @objc func toggleBoldface(_ sender: Any?) { toggleWrapping("**", "**") }
    @objc func toggleItalics(_ sender: Any?) { toggleWrapping("_", "_") }
    @objc func toggleStrikethrough(_ sender: Any?) { toggleWrapping("~~", "~~") }
    @objc func toggleHighlight(_ sender: Any?) { toggleWrapping("==", "==") }
    @objc func toggleInlineCode(_ sender: Any?) { toggleWrapping("`", "`") }
    @objc func toggleUnderlining(_ sender: Any?) { toggleWrapping("<u>", "</u>") }

    /// The title is plain text, so inline formatting does not apply to it.
    private func isTitleSelected() -> Bool {
        guard selectedLines.contains(where: { $0.kind == .title }) else { return false }
        NSSound.beep()
        return true
    }

    @objc func insertMarkdownLink(_ sender: Any?) {
        guard !isTitleSelected() else { return }
        let selection = selectedRange()
        let label = text(in: selection.location..<NSMaxRange(selection))
        let clipboard = NSPasteboard.general.string(forType: .string).flatMap(Self.webLink) ?? ""
        let link = "[\(label)](\(clipboard))"
        let caret = label.isEmpty ? selection.location + 1 : selection.location + link.utf16.count - (clipboard.isEmpty ? 1 : 0)
        replace(selection, with: link, selecting: NSRange(location: caret, length: 0))
    }

    @objc func makeBodyText(_ sender: Any?) {
        rewriteSelectedLines { $0.isRewritable ? text(in: $0.content) : text(in: $0.range) }
    }

    @objc func makeHeading1(_ sender: Any?) { togglePrefix("# ") { $0 == .heading(level: 1) } }
    @objc func makeHeading2(_ sender: Any?) { togglePrefix("## ") { $0 == .heading(level: 2) } }
    @objc func makeHeading3(_ sender: Any?) { togglePrefix("### ") { $0 == .heading(level: 3) } }
    @objc func toggleQuote(_ sender: Any?) { togglePrefix("> ") { $0 == .quote } }

    @objc func insertDivider(_ sender: Any?) { insertBlocks(["---"]) }

    @objc func insertTable(_ sender: Any?) {
        let selection = selectedRange()
        let selected = text(in: selection.location..<NSMaxRange(selection))
        // Lines separated by tabs or commas become the cells.
        let content = TableContent(separated: selected, by: "\t") ?? TableContent(separated: selected, by: ",")
        insertTable(content ?? TableContent(rows: Array(repeating: ["", "", ""], count: 3)))
    }

    private func insertTable(_ content: TableContent) {
        guard allowsBlocks else { return NSSound.beep() }
        insertBlocks([content.lines.joined(separator: "\n")])
        // The caret is after the table, so the table is the one before it.
        guard let position = tables.position(atCharacter: max(0, selectedRange().location - 1)) else { return }
        window?.makeFirstResponder(self)
        tables.begin(.init(firstLine: position.firstLine, row: 0, column: 0), placing: .end)
    }

    @objc func insertCodeBlock(_ sender: Any?) {
        guard allowsBlocks else { return NSSound.beep() }
        insertBlocks(["```", "", "```"])
        // Back over the closing fence and its line break, to the empty line inside.
        setSelectedRange(NSRange(location: selectedRange().location - 5, length: 0))
    }

    @objc func insertAttachments(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        insertBlocks(onFilesReceived?(panel.urls) ?? [])
    }

    @objc func toggleBulletedList(_ sender: Any?) {
        togglePrefix("- ") { if case .bullet = $0 { true } else { false } }
    }

    @objc func toggleChecklist(_ sender: Any?) {
        togglePrefix("- [ ] ") { if case .task = $0 { true } else { false } }
    }

    @objc func toggleNumberedList(_ sender: Any?) {
        var number = 0
        togglePrefix({ number += 1; return "\(number). " }) { if case .ordered = $0 { true } else { false } }
    }

    @objc func toggleTaskDone(_ sender: Any?) {
        let target = selectedLines
        let hasOpenTask = target.contains { if case .task(_, false) = $0.kind { true } else { false } }
        setTasksDone(hasOpenTask, lineIndexes: Array(target.indices))
    }

    private func togglePrefix(_ prefix: @autoclosure @escaping () -> String, matches: (MarkdownLineKind) -> Bool) {
        togglePrefix(prefix, matches: matches)
    }

    private func togglePrefix(_ prefix: () -> String, matches: (MarkdownLineKind) -> Bool) {
        guard allowsBlocks else { return NSSound.beep() }
        let target = selectedLines
        let isMultiline = target.count > 1
        let written = target.filter { !$0.range.isEmpty }
        let removes = !written.isEmpty && written.allSatisfy { matches($0.kind) }
        rewrite(target) { line in
            guard line.isRewritable, !(isMultiline && line.range.isEmpty) else { return text(in: line.range) }
            let indent = line.isListItem ? text(in: line.range.lowerBound..<line.markerStart) : ""
            return removes ? indent + text(in: line.content) : indent + prefix() + text(in: line.content)
        }
    }

    private func toggleWrapping(_ opening: String, _ closing: String) {
        guard !isTitleSelected() else { return }
        var selection = selectedRange()
        if selection.length == 0 {
            let word = selectionRange(forProposedRange: selection, granularity: .selectByWord)
            let isWord = word.length > 0 && units[word.location..<NSMaxRange(word)].allSatisfy(\.isWordCharacter)
            if isWord { selection = word }
        }
        if selectedLines.count > 1 {
            rewriteSelectedLines { line in
                guard line.isRewritable || line.kind == .paragraph, !line.content.isEmpty else { return text(in: line.range) }
                return text(in: line.prefix) + opening + text(in: line.content) + closing
            }
            return
        }

        let start = selection.location, end = NSMaxRange(selection)
        let openLength = opening.utf16.count, closeLength = closing.utf16.count
        let selected = text(in: start..<end)
        let isWrappedOutside = start >= openLength && end + closeLength <= units.count
            && text(in: (start - openLength)..<start) == opening && text(in: end..<(end + closeLength)) == closing
        if isWrappedOutside {
            replace(
                NSRange((start - openLength)..<(end + closeLength)), with: selected,
                selecting: NSRange(location: start - openLength, length: selection.length))
        } else if selected.hasPrefix(opening), selected.hasSuffix(closing), selection.length >= openLength + closeLength {
            let inner = String(selected.dropFirst(opening.count).dropLast(closing.count))
            replace(selection, with: inner, selecting: NSRange(location: start, length: inner.utf16.count))
        } else {
            replace(
                selection, with: opening + selected + closing,
                selecting: NSRange(location: start + openLength, length: selection.length))
        }
    }

    // MARK: Paste and drop

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.folioMarkdown, .fileURL, .string, .png, .tiff] }

    override func paste(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length > 0, let url = NSPasteboard.general.string(forType: .string).flatMap(Self.webLink) {
            let label = text(in: selection.location..<NSMaxRange(selection))
            if !label.contains("\n"), Self.webLink(label) == nil {
                super.insertText("[\(label)](\(url))", replacementRange: selection)
                return
            }
        }
        super.paste(sender)
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        switch type {
        case .folioMarkdown:
            // Code is literal, so what goes in it is the text without syntax.
            let sources: [NSPasteboard.PasteboardType] = currentLine?.kind == .code ? [.folioCode, .string] : [type]
            guard let copied = sources.lazy.compactMap({ pasteboard.string(forType: $0) }).first else { return false }
            super.insertText(copied, replacementRange: selectedRange())
            return true
        case .fileURL:
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            let references = onFilesReceived?(urls ?? []) ?? []
            insertBlocks(references)
            return !references.isEmpty
        case .png, .tiff:
            guard let data = pasteboard.data(forType: type),
                  let png = type == .png ? data : NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]),
                  let reference = onImageReceived?(png, "png")
            else { return false }
            insertBlocks([reference])
            return true
        default:
            if allowsBlocks, currentLine?.kind != .code, pasteboard.hasTable,
               let content = pasteboard.string(forType: .string).flatMap({ TableContent(separated: $0, by: "\t") }) {
                insertTable(content)
                return true
            }
            return super.readSelection(from: pasteboard, type: type)
        }
    }

    /// Inserts attachment references, giving each one its own line.
    func insertBlocks(_ blocks: [String]) {
        guard !blocks.isEmpty else { return }
        guard allowsBlocks else { return NSSound.beep() }
        if currentLine?.kind == .title {
            // Attachments go in the body, even when the caret is still in the title.
            if lines.count == 1 { super.insertText("\n", replacementRange: NSRange(location: units.count, length: 0)) }
            setSelectedRange(NSRange(location: lines[1].range.lowerBound, length: 0))
        }
        guard let line = currentLine else { return }
        let selection = selectedRange()
        var before = selection.location > line.range.lowerBound ? "\n" : ""
        // Two tables without a line between them would be one.
        if before.isEmpty, blocks.first?.hasPrefix("|") == true, tables.position(atCharacter: max(0, selection.location - 1)) != nil {
            before = "\n"
        }
        super.insertText(before + blocks.joined(separator: "\n") + "\n", replacementRange: selection)
    }

    private static func webLink(_ text: String) -> String? {
        let candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.hasPrefix("http://") || candidate.hasPrefix("https://"),
              !candidate.contains(where: \.isWhitespace), URL(string: candidate) != nil
        else { return nil }
        return candidate.replacing("(", with: "%28").replacing(")", with: "%29")
    }

    // MARK: Search highlights

    /// Marks the words of a library search and scrolls to the first one.
    func highlight(_ terms: [String], scrollsToFirst: Bool) {
        let everything = NSRange(location: 0, length: units.count)
        markdownLayout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: everything)
        markdownLayout.highlightedTerms = terms
        needsDisplay = true
        let matches = terms.flatMap { string.ranges(ofTerm: $0) }
        for match in matches {
            markdownLayout.addTemporaryAttribute(.backgroundColor, value: Palette.highlight, forCharacterRange: match)
        }
        let first = matches.min { $0.location < $1.location }
        if scrollsToFirst, let first { scrollRangeToVisible(first) }
    }
}

private extension NSPasteboard {
    /// Whether the text was copied from a spreadsheet or a table of another app.
    var hasTable: Bool {
        availableType(from: [.tabularText]) != nil
            || string(forType: .html)?.range(of: "<table", options: .caseInsensitive) != nil
    }
}

/// The last of a series of keystrokes that are undone together, instead of letter by letter.
private struct TypingRun {
    enum Kind { case typing, startingLine, deleting }

    private static let longestPause = Duration.seconds(2)

    let kind: Kind
    let caret: Int
    private let time = ContinuousClock.now

    init(kind: Kind, caret: Int) {
        self.kind = kind
        self.caret = caret
    }

    func continues(_ previous: TypingRun?, from selection: NSRange) -> Bool {
        guard let previous, kind != .startingLine, (kind == .deleting) == (previous.kind == .deleting) else { return false }
        return selection == NSRange(location: previous.caret, length: 0) && time - previous.time < Self.longestPause
    }
}

private extension MarkdownLine {
    /// Lines whose prefix can be swapped for another one.
    var isRewritable: Bool {
        switch kind {
        case .paragraph, .heading, .bullet, .task, .ordered, .quote: true
        default: false
        }
    }
}

private extension MarkdownLine {
    /// Whether the line has no text yet: an empty paragraph, or a list item with only its marker.
    var isBlankOrEmptyItem: Bool {
        switch kind {
        case .paragraph: range.isEmpty
        case .bullet, .task, .ordered: content.isEmpty
        default: false
        }
    }
}
