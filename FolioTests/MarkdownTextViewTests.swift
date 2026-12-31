import AppKit
import Testing
@testable import Folio

/// Drives the real editor in an offscreen window, through the same methods the keyboard uses.
@MainActor
struct MarkdownTextViewTests {
    private let library: TemporaryLibrary
    private let window: NSWindow
    private let coordinator: MarkdownEditor.Coordinator
    private let editor: MarkdownTextView
    private let recorder = EditRecorder()

    /// Keeps what the editor reported.
    private final class EditRecorder { var edits: [TextEdit] = [] }

    init() throws {
        library = try TemporaryLibrary()
        let images = ImageCache(store: library.attachments)
        editor = MarkdownTextView(images: images)
        coordinator = MarkdownEditor.Coordinator(parent: MarkdownEditor(
            noteID: "1", title: "", text: "", isEditable: true, theme: EditorTheme(), highlightedTerms: [],
            images: images, proxy: EditorProxy(), onChange: { [recorder] _, _, edit in recorder.edits.append(edit) },
            onError: { _ in }))
        editor.delegate = coordinator
        editor.onImageReceived = { [coordinator] in coordinator.storeImage($0, fileExtension: $1) }
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        editor.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView?.addSubview(editor)
        window.makeFirstResponder(editor)
    }

    /// Loads a note body with the caret or selection marked by `|`.
    private func load(_ marked: String, title: String = "") {
        let parts = marked.components(separatedBy: "|")
        editor.load(title: title, body: parts.joined())
        let length = parts.count == 3 ? parts[1].utf16.count : 0
        select(parts[0].utf16.count, length: length)
    }

    private var bodyStart: Int { editor.noteTitle.utf16.count + 1 }

    private func select(_ bodyOffset: Int, length: Int = 0) {
        editor.setSelectedRange(NSRange(location: bodyStart + bodyOffset, length: length))
    }

    private var bodyLines: [MarkdownLine] { Array(editor.lines.dropFirst()) }

    private func attribute(_ key: NSAttributedString.Key, at bodyOffset: Int) -> Any? {
        editor.textStorage?.attribute(key, at: bodyStart + bodyOffset, effectiveRange: nil)
    }

    private var marked: String {
        let text = NSMutableString(string: editor.string)
        let selection = editor.selectedRange()
        if selection.length > 0 { text.insert("|", at: NSMaxRange(selection)) }
        text.insert("|", at: selection.location)
        return text.substring(from: bodyStart)
    }

    /// The Undo menu sends its action to the focused view, and from there it has to reach the history of the window.
    @Test func undoMenuReachesTheHistoryOfTheWindow() throws {
        let history = try #require(window.undoManager)
        let target = NSObject()
        var undoneCount = 0
        func undo(from view: NSView) {
            history.registerUndo(withTarget: target) { _ in undoneCount += 1 }
            let item = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
            #expect(!view.responds(to: item.action) && window.validateMenuItem(item))
            view.tryToPerform(Selector(("undo:")), with: nil)
        }
        undo(from: editor)
        #expect(undoneCount == 1)

        editor.load(title: "", body: "| a | b |\n| - | - |\n| 1 | 2 |")
        editor.tables.begin(try #require(editor.tables.position(atCharacter: bodyStart + 2)), placing: .end)
        undo(from: try #require(editor.tables.activeEditor))
        #expect(undoneCount == 2)
        #expect(!history.canUndo, "The editor adds nothing of its own")
    }

    private func type(_ text: String) {
        for character in text {
            if character == "\n" { editor.insertNewline(nil) } else {
                editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
    }

    private func isHidden(_ index: Int) throws -> Bool {
        let layout = try #require(editor.layoutManager)
        let property = layout.propertyForGlyph(at: layout.glyphIndexForCharacter(at: bodyStart + index))
        // Syntax that starts a paragraph is hidden with zero-width control glyphs.
        return property.contains(.null) || (property.contains(.controlCharacter) && attribute(.markdownDecoration, at: index) == nil)
    }

    @Test func typingContinuesLists() {
        load("|")
        type("- a\nb\n\nplain")
        #expect(marked == "- a\n- b\nplain|")
        load("|")
        type("1. a\nb")
        #expect(marked == "1. a\n2. b|")
        load("- [x] done|")
        type("\nnext")
        #expect(marked == "- [x] done\n- [ ] next|")
    }

    @Test func numbersFollowWhenAnItemIsAddedInTheMiddle() {
        load("1. a|\n2. b\n\t1. x\n3. c\ntext")
        type("\nnew")
        #expect(marked == "1. a\n2. new|\n3. b\n\t1. x\n4. c\ntext")
        load("1. one| two\n2. b")
        type("\n")
        #expect(marked == "1. one\n2. | two\n3. b")
    }

    @Test func linesMoveUpAndDown() {
        load("a\nb|\nc", title: "Title")
        editor.moveLinesUp(nil)
        #expect(marked == "b|\na\nc")
        editor.moveLinesUp(nil)
        #expect(marked == "b|\na\nc", "The title stays on top")
        editor.moveLinesDown(nil)
        editor.moveLinesDown(nil)
        #expect(marked == "a\nc\nb|")

        load("1. a\n2. b\n3. |c|")
        editor.moveLinesUp(nil)
        #expect(marked == "1. a\n2. |c|\n3. b")
        editor.moveLinesUp(nil)
        #expect(marked == "1. |c|\n2. a\n3. b")

        editor.load(title: "", body: "x\n| A | B |\n|---|---|\n| 1 | 2 |\ny")
        select(1)
        editor.moveLinesDown(nil)
        #expect(editor.noteBody == "| A | B |\n|---|---|\n| 1 | 2 |\nx\ny", "Tables are jumped as a whole")
    }

    @Test func copyLeavesTheSyntaxOut() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        load("Run |`npm test` **now**| ok")
        #expect(editor.writeSelection(to: pasteboard, types: editor.writablePasteboardTypes))
        #expect(pasteboard.string(forType: .string) == "npm test now")
        #expect(pasteboard.string(forType: .html)?.contains("<strong>now</strong>") == true)

        load("Go: |")
        #expect(editor.readSelection(from: pasteboard))
        #expect(marked == "Go: `npm test` **now**|", "Inside Folio nothing is lost")
        load("```\n|\n```")
        #expect(editor.readSelection(from: pasteboard))
        #expect(marked == "```\nnpm test now|\n```", "Code is literal")
    }

    @Test func promptsAreOnlyLeftOutOutsideFolio() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        load("```\n|$ ls\n$ pwd|\n```")
        #expect(editor.writeSelection(to: pasteboard, types: editor.writablePasteboardTypes))
        #expect(pasteboard.string(forType: .string) == "ls\npwd")
        load("```\n|\n```")
        #expect(editor.readSelection(from: pasteboard))
        #expect(marked == "```\n$ ls\n$ pwd|\n```", "Moving code around changes nothing")
    }

    @Test func readingHidesAllSyntaxAndStillChecksTasks() throws {
        load("a **b|old**".replacingOccurrences(of: "|", with: ""))
        select(3)
        editor.selectionDidChange()
        #expect(try !isHidden(2))
        editor.isEditable = false
        #expect(try isHidden(2))
        editor.isEditable = true
        editor.selectionDidChange()
        #expect(try !isHidden(2))
    }

    @Test func shortcutCreatesCheckbox() {
        load("|")
        type("[] milk")
        #expect(marked == "- [ ] milk|")
    }

    @Test func backspaceRemovesTheWholeMarker() {
        load("- [ ] |milk")
        editor.deleteBackward(nil)
        #expect(marked == "|milk")
        load("\t- |a")
        editor.deleteBackward(nil)
        #expect(marked == "- |a")
    }

    @Test func tabChangesListLevel() {
        load("- a\n- b|")
        editor.insertTab(nil)
        #expect(marked == "- a\n\t- b|")
        editor.insertBacktab(nil)
        #expect(marked == "- a\n- b|")
    }

    @Test func formattingTogglesOnAndOff() {
        load("a |word| b")
        editor.toggleBoldface(nil)
        #expect(marked == "a **|word|** b")
        editor.toggleBoldface(nil)
        #expect(marked == "a |word| b")
    }

    @Test func listCommandsConvertLines() {
        load("|a\n\nb|")
        editor.toggleChecklist(nil)
        #expect(editor.noteBody == "- [ ] a\n\n- [ ] b")
        editor.toggleNumberedList(nil)
        #expect(editor.noteBody == "1. a\n\n2. b")
        editor.toggleNumberedList(nil)
        #expect(editor.noteBody == "a\n\nb")
    }

    @Test func outsideChangesUpdateTextAndStyles() throws {
        load("# Title\n\nsecond 👍 line|")
        editor.update(title: "", body: "Title\n\nsecond 👎 line")
        #expect(editor.noteBody == "Title\n\nsecond 👎 line")
        editor.update(title: "New", body: "# Title\n\nsecond 👍 line")
        #expect(editor.noteTitle == "New" && editor.noteBody == "# Title\n\nsecond 👍 line")
        let font = try #require(attribute(.font, at: 3) as? NSFont)
        #expect(font == EditorTheme().headingFont(level: 1))
        editor.update(title: "", body: "")
        #expect(editor.string == "\n")
    }

    @Test func outsideChangesLeaveTheCaretInPlace() {
        load("one two| three")
        editor.update(title: "", body: "zero one two three")
        #expect(marked == "zero one two| three")
        editor.update(title: "", body: "zero one two three\n\nfour")
        #expect(marked == "zero one two| three\n\nfour")
        load("one|")
        editor.update(title: "", body: "one\n\ntwo")
        #expect(marked == "one|\n\ntwo", "What is added at the end goes after the caret")
        load("a |b c| d")
        editor.update(title: "New", body: "x a b c d")
        #expect(marked == "x a |b c| d")
    }

    /// Whether each reported edit starts a new step in the undo history.
    private var startsStep: [Bool] { recorder.edits.map { !$0.continuesTyping } }

    @Test func keystrokesAreUndoneTogether() {
        load("a|")
        type("bcd")
        #expect(startsStep == [true, false, false])
        #expect(recorder.edits.first?.selection == NSRange(location: 2, length: 0))
        recorder.edits = []
        type("\nxy")
        #expect(startsStep == [true, false, false], "A new line starts another step")
        recorder.edits = []
        editor.deleteBackward(nil)
        editor.deleteBackward(nil)
        #expect(startsStep == [true, false], "Deleting is not part of typing")
        recorder.edits = []
        select(0)
        type("z")
        #expect(startsStep == [true], "Moving the caret starts another step")
    }

    @Test func formattingIsItsOwnStep() {
        load("a |word| b")
        editor.toggleBoldface(nil)
        editor.toggleChecklist(nil)
        #expect(startsStep == [true, true] && recorder.edits.allSatisfy { !$0.isTyping })
        #expect(recorder.edits.first?.selection == NSRange(location: 3, length: 4), "Undoing selects the word again")
    }

    @Test func typingOverASelectionIsOneStep() {
        load("a |word| b")
        type("new")
        #expect(marked == "a new| b")
        #expect(startsStep == [true, false, false])
    }

    @Test func composedCharactersContinueTheWord() {
        load("canci|")
        type("x")
        recorder.edits = []
        let nothing = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: nothing)
        editor.insertText("ó", replacementRange: nothing)
        type("n")
        #expect(marked == "cancixón|")
        #expect(startsStep == [false, false])
    }

    @Test func syntaxIsVisibleOnlyOnTheActiveLine() throws {
        load("**a**\n|b")
        #expect(try isHidden(0) && isHidden(1) && !isHidden(2))
        select(2)
        #expect(try !isHidden(0) && !isHidden(1))
        window.makeFirstResponder(nil)
        #expect(try isHidden(0))
    }

    @Test func caretNeverEntersMarkers() {
        load("a\n- [ ] b|")
        select(4)
        #expect(marked == "a\n- [ ] |b")
        editor.moveLeft(nil)
        #expect(marked == "a|\n- [ ] b")
        editor.moveRight(nil)
        #expect(marked == "a\n- [ ] |b")
        editor.moveToBeginningOfLine(nil)
        #expect(marked == "a\n- [ ] |b")
    }

    @Test func clickingCheckboxTogglesTask() throws {
        load("- [ ] a\n- [ ] b|")
        editor.layoutManager?.ensureLayout(for: try #require(editor.textContainer))
        let origin = editor.textContainerOrigin
        let glyph = try #require(editor.layoutManager).glyphIndexForCharacter(at: bodyStart)
        let line = try #require(editor.layoutManager).lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let location = editor.convert(NSPoint(x: origin.x + 8, y: origin.y + line.minY + 12), to: nil)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        editor.mouseDown(with: event)
        #expect(marked == "- [x] a\n- [ ] b|")
        editor.mouseDown(with: event)
        #expect(marked == "- [ ] a\n- [ ] b|")
    }

    @Test func pastedImageGetsItsOwnLine() throws {
        load("before| after")
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let pasteboard = NSPasteboard(name: .init("folio-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(bitmap.representation(using: .png, properties: [:]), forType: .png)
        #expect(editor.readSelection(from: pasteboard, type: .png))

        #expect(bodyLines.count == 3)
        guard case .image(_, let destination) = bodyLines[1].kind else {
            Issue.record("Expected an image line")
            return
        }
        let url = try #require(library.attachments.url(forMarkdownPath: destination))
        #expect(FileManager.default.fileExists(atPath: url.path))

        // Typing at the end of the image must not break it.
        editor.setSelectedRange(NSRange(location: bodyLines[1].range.upperBound, length: 0))
        type("x")
        #expect(bodyLines.count == 4)
        if case .image = bodyLines[1].kind {} else { Issue.record("The image line was broken") }
    }

    @Test func editingInsideFencesRestylesTheRest() throws {
        load("|a\n# b")
        type("```\n")
        #expect(bodyLines.map(\.kind) == [.fence, .code, .code])
        #expect(attribute(.markdownBackground, at: 7) != nil)
    }

    @Test func titleIsTheFirstLine() {
        editor.load(title: "Plan", body: "text")
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        type("s")
        #expect(editor.noteTitle == "Plans" && editor.noteBody == "text")
        type("\n")
        #expect(editor.noteTitle == "Plans" && editor.noteBody == "\ntext")
        editor.deleteBackward(nil)
        editor.deleteForward(nil)
        #expect(editor.noteTitle == "Planstext" && editor.noteBody.isEmpty)
    }

    @Test func returnMovesFromTitleToEmptyBody() {
        editor.load(title: "", body: "")
        type("Plan\nfirst")
        #expect(editor.noteTitle == "Plan" && editor.noteBody == "first")
        editor.load(title: "", body: "- [ ] ")
        type("List\nmilk")
        #expect(editor.noteTitle == "List" && editor.noteBody == "- [ ] milk")
    }

    @Test func titleIgnoresFormatting() {
        editor.load(title: "# *Plan*", body: "")
        editor.setSelectedRange(NSRange(location: 0, length: 8))
        editor.makeHeading1(nil)
        editor.toggleChecklist(nil)
        #expect(editor.noteTitle == "# *Plan*")
        #expect(editor.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == EditorTheme().titleFont)
    }

    @Test func attachmentsNeverLandInTheTitle() {
        editor.load(title: "Plan", body: "")
        editor.insertBlocks(["![a](attachments/a.png)"])
        #expect(editor.noteTitle == "Plan")
        #expect(editor.noteBody == "![a](attachments/a.png)\n")
        select(0)
        editor.deleteBackward(nil)
        #expect(editor.noteTitle == "Plan", "Backspace must not pull the image into the title")
    }

    @Test func symbolsCanStayVisible() throws {
        editor.load(title: "T", body: "**bold**\nother")
        select(10)
        #expect(try isHidden(0))
        editor.options.showsAllSyntax = true
        #expect(try !isHidden(0))
        editor.isEditable = false
        #expect(try isHidden(0), "The reading view never shows them")
    }

    @Test func insertCommandsAddBlocks() {
        load("a|")
        editor.insertCodeBlock(nil)
        type("x")
        #expect(marked == "a\n```\nx|\n```\n")
        load("|")
        editor.insertDivider(nil)
        #expect(marked == "---\n|")
    }

    @Test func hiddenSyntaxKeepsIndentsAndSpacing() throws {
        load("a|\n\n> quote\n- one\n  - two\n    - three")
        let layout = try #require(editor.layoutManager)
        layout.ensureLayout(for: try #require(editor.textContainer))
        func line(_ word: String) -> NSRect {
            let index = (editor.string as NSString).range(of: word).location
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil)
        }
        func x(_ word: String) -> CGFloat {
            let index = (editor.string as NSString).range(of: word).location
            return layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: index)).x
        }
        let indent = EditorTheme().indentWidth
        #expect(x("one") == indent && x("two") == indent * 2 && x("three") == indent * 3)
        #expect(line("> ") == line("quote"), "Hidden syntax must not end up on the line above")
        #expect(line("one").height == line("two").height, "Every item keeps its paragraph spacing")
    }

    @Test func tagShapeSurroundsItsText() throws {
        // The hidden `**` falls right where the line wraps.
        load("|My latest #hobby/printing rabbit hole: turning questionable ideas into plastic with my new **3D printer**. See #work too.")
        let layout = try #require(editor.layoutManager as? MarkdownLayoutManager)
        layout.ensureLayout(for: try #require(editor.textContainer))
        let range = (editor.string as NSString).range(of: "#work")
        let frames = layout.inlineFrames(of: range)
        #expect(frames.count == 1)
        let first = layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: range.location)).x
        #expect(frames.first?.minX == first)
        #expect((20...60).contains(frames.first?.width ?? 0))
    }

    @Test func typographyChangesApplyRightAway() throws {
        load("text|")
        var theme = EditorTheme()
        theme.textFont = .newYork
        theme.fontSize = 20
        theme.lineHeight = 2
        editor.theme = theme
        let font = try #require(attribute(.font, at: 0) as? NSFont)
        #expect(font.pointSize == 20)
        #expect(font == FontChoice.newYork.font(size: 20))
        let style = try #require(attribute(.paragraphStyle, at: 0) as? NSParagraphStyle)
        #expect(style.lineSpacing > 15)
    }

    @Test func missingFontFallsBack() {
        #expect(FontChoice(rawValue: "No Such Font").font(size: 15) == .systemFont(ofSize: 15, weight: .regular))
        #expect(FontChoice(rawValue: "Avenir Next").font(size: 15, weight: .bold).familyName == "Avenir Next")
    }

    @Test func deadKeyCompositionIsKept() {
        load("a|")
        let none = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        #expect(editor.hasMarkedText())
        editor.insertText("é", replacementRange: none)
        #expect(marked == "aé|")
    }
}
