import AppKit

/// Hides Markdown syntax at the glyph level and draws the elements that replace it.
final class MarkdownLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    /// Paragraph being edited, where inline syntax stays visible.
    private(set) var activeRange: NSRange?
    var imageProvider: ((URL) -> NSImage?)?
    /// Words to mark inside tables, whose text is drawn here instead of by AppKit.
    var highlightedTerms: [String] = []
    /// Cell covered by the editor, which is not drawn.
    var hiddenCell: (row: Int, column: Int)?

    override init() {
        super.init()
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setActiveRange(_ range: NSRange?) {
        guard range != activeRange else { return }
        let length = textStorage?.length ?? 0
        let changed = [activeRange, range].compactMap(\.self).map { $0.intersection(NSRange(0..<length)) ?? NSRange(0..<0) }
        activeRange = range
        for range in changed where range.length > 0 && hasRevealableSyntax(in: range) {
            invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            invalidateDisplay(forCharacterRange: range)
        }
    }

    private func hasRevealableSyntax(in range: NSRange) -> Bool {
        var found = false
        textStorage?.enumerateAttribute(.markdownMarker, in: range) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private func isActive(_ characterIndex: Int) -> Bool {
        activeRange.map { NSLocationInRange(characterIndex, $0) } ?? false
    }

    func decoration(at characterIndex: Int) -> BlockDecoration? {
        guard let storage = textStorage, characterIndex < storage.length,
              let decoration = storage.attribute(.markdownDecoration, at: characterIndex, effectiveRange: nil) as? BlockDecoration
        else { return nil }
        return decoration.isRevealedOnActiveLine && isActive(characterIndex) ? nil : decoration
    }

    // MARK: Glyph generation

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes: UnsafePointer<Int>,
        font: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard let storage = textStorage else { return 0 }
        var updated = Array(UnsafeBufferPointer(start: properties, count: glyphRange.length))
        var hasChanges = false
        var attributes: [NSAttributedString.Key: Any] = [:]
        var effective = NSRange(location: 0, length: 0)
        var isLeading = glyphRange.length > 0 && isPrecededOnlyByHiddenText(characterIndexes[0], in: storage)

        for offset in 0..<glyphRange.length {
            let index = characterIndexes[offset]
            guard index < storage.length else { continue }
            if index > 0, Self.isLineBreak(at: index - 1, in: storage) { isLeading = true }
            if !NSLocationInRange(index, effective) {
                attributes = storage.attributes(at: index, effectiveRange: &effective)
            }
            if attributes[.markdownDecoration] != nil, decoration(at: index) != nil {
                updated[offset] = .controlCharacter
                hasChanges = true
                isLeading = false
            } else if isHidden(attributes, at: index) {
                // Null glyphs that start a paragraph are laid out at the end of the previous line, which breaks
                // indents and spacing. Zero-width control glyphs stay in their own line.
                updated[offset] = isLeading ? .controlCharacter : .null
                hasChanges = true
            } else {
                isLeading = false
            }
        }
        guard hasChanges else { return 0 }
        updated.withUnsafeBufferPointer {
            setGlyphs(glyphs, properties: $0.baseAddress!, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
        }
        return glyphRange.length
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldUse action: NSLayoutManager.ControlCharacterAction,
        forControlCharacterAt characterIndex: Int
    ) -> NSLayoutManager.ControlCharacterAction {
        guard let storage = textStorage, characterIndex < storage.length else { return action }
        if decoration(at: characterIndex) != nil { return .whitespace }
        let attributes = storage.attributes(at: characterIndex, effectiveRange: nil)
        return isHidden(attributes, at: characterIndex) ? .zeroAdvancement : action
    }

    private func isHidden(_ attributes: [NSAttributedString.Key: Any], at characterIndex: Int) -> Bool {
        attributes[.markdownConcealed] != nil || (attributes[.markdownMarker] != nil && !isActive(characterIndex))
    }

    private static func isLineBreak(at index: Int, in storage: NSTextStorage) -> Bool {
        MarkdownLineParser.isLineBreak((storage.string as NSString).character(at: index))
    }

    /// Whether everything between the start of the paragraph and a character is hidden.
    private func isPrecededOnlyByHiddenText(_ characterIndex: Int, in storage: NSTextStorage) -> Bool {
        var index = min(characterIndex, storage.length)
        while index > 0, !Self.isLineBreak(at: index - 1, in: storage) {
            index -= 1
            guard decoration(at: index) == nil,
                  isHidden(storage.attributes(at: index, effectiveRange: nil), at: index) else { return false }
        }
        return true
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        boundingBoxForControlGlyphAt glyphIndex: Int,
        for textContainer: NSTextContainer,
        proposedLineFragment proposedRect: NSRect,
        glyphPosition: NSPoint,
        characterIndex: Int
    ) -> NSRect {
        let width = decoration(at: characterIndex)?.width ?? 0
        return NSRect(x: glyphPosition.x, y: glyphPosition.y, width: width, height: proposedRect.height)
    }

    // MARK: Drawing

    /// Area covered by a decoration, in text container coordinates.
    func frame(of decoration: BlockDecoration, at characterIndex: Int) -> NSRect {
        let glyph = glyphIndexForCharacter(at: characterIndex)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let position = location(forGlyphAt: glyph)
        let x = line.minX + position.x
        let font = textStorage?.attribute(.font, at: characterIndex, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 15)
        let middle = line.minY + position.y - font.capHeight / 2

        switch decoration.kind {
        case .checkbox:
            let side = (font.pointSize * 1.05).rounded()
            return NSRect(x: x, y: (middle - side / 2).rounded(), width: side, height: side)
        case .bullet:
            let side = (font.pointSize * 0.34).rounded()
            let inset = (font.pointSize * 1.05 - side) / 2
            return NSRect(x: x + inset, y: middle - side / 2, width: side, height: side)
        case .image(_, let size):
            return NSRect(x: x, y: line.minY + MarkdownStyler.imagePadding, width: size.width, height: size.height)
        case .rule:
            return NSRect(x: line.minX, y: line.midY.rounded(), width: line.width, height: 1)
        case .tableRow(let layout, let index):
            return NSRect(x: line.minX, y: line.minY, width: layout.width, height: layout.rows[index].height)
        case .fence, .spacer:
            return .zero
        }
    }

    // MARK: Code blocks

    private static let copyButtonSide: CGFloat = 14
    /// First character of the block that was just copied, whose button shows a check mark.
    var copiedBlock: Int? {
        didSet { invalidateDisplay(forCharacterRange: NSRange(location: 0, length: textStorage?.length ?? 0)) }
    }

    /// Characters of the code block around an index, with its fences.
    func codeBlock(at characterIndex: Int) -> NSRange? {
        guard let storage = textStorage, characterIndex < storage.length else { return nil }
        var block = NSRange()
        let value = storage.attribute(
            .markdownBackground, at: characterIndex, longestEffectiveRange: &block, in: NSRange(location: 0, length: storage.length))
        return value as? Int == BlockBackground.code.rawValue ? block : nil
    }

    /// The button is on the line of the opening fence, so it never covers code. In text container coordinates.
    func copyButtonFrame(of block: NSRange) -> NSRect {
        guard let container = textContainers.first else { return .zero }
        let line = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: block.location), effectiveRange: nil)
        let side = Self.copyButtonSide
        return NSRect(x: container.size.width - side - 12, y: (line.midY - side / 2).rounded() + 2, width: side, height: side)
    }

    private func drawCodeHeader(of block: NSRange, at origin: NSPoint) {
        guard let storage = textStorage else { return }
        let button = copyButtonFrame(of: block).offsetBy(dx: origin.x, dy: origin.y)
        let wasCopied = copiedBlock == block.location
        let color = wasCopied ? Palette.accent : Palette.mutedText
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let symbol = NSImage(systemSymbolName: wasCopied ? "checkmark" : "square.on.square", accessibilityDescription: "Copy code")
        // There is nothing to click on a page.
        if NSGraphicsContext.currentContextDrawingToScreen(), let image = symbol?.withSymbolConfiguration(configuration) {
            let size = image.size
            let frame = NSRect(x: button.midX - size.width / 2, y: button.midY - size.height / 2, width: size.width, height: size.height)
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        // The language takes the place of the fence, unless the caret is there and the fence is visible.
        guard decoration(at: block.location)?.kind == .fence else { return }
        let text = storage.string as NSString
        let fence = text.substring(with: text.lineRange(for: NSRange(location: block.location, length: 0)))
        let language = fence.trimmingCharacters(in: CharacterSet(charactersIn: "`").union(.whitespacesAndNewlines))
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: Palette.mutedText]
        let height = language.size(withAttributes: attributes).height
        language.draw(at: NSPoint(x: origin.x + 14, y: button.midY - height / 2), withAttributes: attributes)
    }

    // MARK: Drawing decorations

    func enumerateDecorations(in range: NSRange, _ body: (BlockDecoration, Int) -> Void) {
        textStorage?.enumerateAttribute(.markdownDecoration, in: range) { value, subrange, _ in
            if value != nil, let decoration = decoration(at: subrange.location) { body(decoration, subrange.location) }
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        drawBlockBackgrounds(in: characters, at: origin)
        enumerateDecorations(in: characters) { decoration, index in
            guard case .tableRow(let layout, let row) = decoration.kind else { return }
            drawGrid(layout, row: row, in: frame(of: decoration, at: index).offsetBy(dx: origin.x, dy: origin.y))
        }
        drawInlineBackgrounds(in: characters, at: origin)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        enumerateDecorations(in: characters) { decoration, index in
            let rect = frame(of: decoration, at: index).offsetBy(dx: origin.x, dy: origin.y)
            if case .tableRow(let layout, let row) = decoration.kind {
                drawCells(of: layout, row: row, at: rect.origin, hiding: hiddenCell?.row == index ? hiddenCell?.column : nil)
            } else {
                draw(decoration, in: rect)
            }
        }
    }

    /// Calls `body` with each full run of an attribute that touches the range, even if it starts before it.
    private func enumerateRuns(of key: NSAttributedString.Key, in range: NSRange, _ body: (Any, NSRange) -> Void) {
        guard let storage = textStorage else { return }
        let everything = NSRange(location: 0, length: storage.length)
        var index = range.location
        while index < min(NSMaxRange(range), storage.length) {
            var run = NSRange()
            if let value = storage.attribute(key, at: index, longestEffectiveRange: &run, in: everything) { body(value, run) }
            index = NSMaxRange(run)
        }
    }

    private func lineRects(of range: NSRange) -> [NSRect] {
        var rects: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { rect, _, _, _, _ in
            rects.append(rect)
        }
        return rects
    }

    private func drawBlockBackgrounds(in range: NSRange, at origin: NSPoint) {
        guard let container = textContainers.first else { return }
        enumerateRuns(of: .markdownBackground, in: range) { value, block in
            guard let kind = (value as? Int).flatMap(BlockBackground.init) else { return }
            var area = lineRects(of: block).reduce(NSRect.null) { $0.union($1) }
            area.origin.x = 0
            area.size.width = container.size.width
            area = area.offsetBy(dx: origin.x, dy: origin.y)
            switch kind {
            case .code:
                Palette.block.setFill()
                NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8).fill()
                drawCodeHeader(of: block, at: origin)
            case .quote:
                Palette.mutedText.setFill()
                let bar = NSRect(x: area.minX, y: area.minY, width: 3, height: area.height)
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
    }

    /// Baseline segment under some words in each line they span, in text container coordinates.
    func inlineFrames(of range: NSRange) -> [NSRect] {
        guard let storage = textStorage, range.length > 0 else { return [] }
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let kern = storage.attribute(.kern, at: NSMaxRange(range) - 1, effectiveRange: nil) as? CGFloat ?? 0
        var frames: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, lineGlyphs, _ in
            guard let visible = glyphs.intersection(lineGlyphs), visible.length > 0 else { return }
            // Not `boundingRect(forGlyphRange:in:)`: it can be empty in lines that wrap at hidden syntax.
            let start = line.minX + self.location(forGlyphAt: visible.location).x
            let end = NSMaxRange(visible)
            var maxX = end < NSMaxRange(lineGlyphs) ? line.minX + self.location(forGlyphAt: end).x : used.maxX
            if end == NSMaxRange(glyphs) { maxX -= kern }
            let baseline = line.minY + self.location(forGlyphAt: visible.location).y
            frames.append(NSRect(x: start, y: baseline, width: max(0, maxX - start), height: 0))
        }
        return frames
    }

    private func drawInlineBackgrounds(in range: NSRange, at origin: NSPoint) {
        enumerateRuns(of: .markdownInlineBackground, in: range) { value, run in
            guard let kind = (value as? Int).flatMap(InlineBackground.init),
                  let font = textStorage?.attribute(.font, at: run.location, effectiveRange: nil) as? NSFont else { return }
            kind.color.setFill()
            for frame in inlineFrames(of: run) {
                let rect = NSRect(
                    x: frame.minX - kind.padding, y: frame.minY - font.ascender - 1,
                    width: frame.width + kind.padding * 2, height: font.ascender - font.descender + 2
                ).offsetBy(dx: origin.x, dy: origin.y)
                let radius = kind == .tag ? rect.height / 2 : 4
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            }
        }
    }

    // MARK: Tables

    /// Background and lines of one row. Every row draws its share of the outline.
    private func drawGrid(_ layout: TableLayout, row: Int, in rect: NSRect) {
        let isFirst = row == 0, isLast = row == layout.rows.count - 1
        let radius: CGFloat = 6
        let outline = NSBezierPath()
        let frame = rect.insetBy(dx: 0.5, dy: 0)
        let top = isFirst ? frame.minY + 0.5 : frame.minY, bottom = isLast ? frame.maxY - 0.5 : frame.maxY
        outline.move(to: NSPoint(x: frame.minX, y: isLast ? bottom - radius : bottom))
        outline.line(to: NSPoint(x: frame.minX, y: isFirst ? top + radius : top))
        if isFirst {
            outline.appendArc(from: NSPoint(x: frame.minX, y: top), to: NSPoint(x: frame.minX + radius, y: top), radius: radius)
            outline.line(to: NSPoint(x: frame.maxX - radius, y: top))
            outline.appendArc(from: NSPoint(x: frame.maxX, y: top), to: NSPoint(x: frame.maxX, y: top + radius), radius: radius)
        } else {
            outline.move(to: NSPoint(x: frame.maxX, y: top))
        }
        outline.line(to: NSPoint(x: frame.maxX, y: isLast ? bottom - radius : bottom))
        if isLast {
            outline.appendArc(from: NSPoint(x: frame.maxX, y: bottom), to: NSPoint(x: frame.maxX - radius, y: bottom), radius: radius)
            outline.line(to: NSPoint(x: frame.minX + radius, y: bottom))
            outline.appendArc(from: NSPoint(x: frame.minX, y: bottom), to: NSPoint(x: frame.minX, y: bottom - radius), radius: radius)
        }

        if isFirst {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: rect).addClip()
            Palette.block.setFill()
            // Taller than the row, so only the corners on top are round.
            let area = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + (isLast ? 0 : radius * 2))
            NSBezierPath(roundedRect: area, xRadius: radius, yRadius: radius).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        Palette.separator.set()
        for edge in layout.columnEdges.dropFirst().dropLast() {
            NSRect(x: (rect.minX + edge).rounded(), y: rect.minY, width: 1, height: rect.height).fill()
        }
        if !isFirst { NSRect(x: rect.minX, y: rect.minY.rounded(), width: rect.width, height: 1).fill() }
        outline.stroke()
    }

    private func drawCells(of layout: TableLayout, row: Int, at origin: NSPoint, hiding hiddenColumn: Int?) {
        for (column, text) in layout.rows[row].cells.enumerated() where column != hiddenColumn && text.length > 0 {
            highlighted(text).draw(
                with: layout.textFrame(row: row, column: column).offsetBy(dx: origin.x, dy: origin.y),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    private func highlighted(_ text: NSAttributedString) -> NSAttributedString {
        let ranges = highlightedTerms.flatMap { text.string.ranges(ofTerm: $0) }
        guard !ranges.isEmpty else { return text }
        let marked = NSMutableAttributedString(attributedString: text)
        for range in ranges { marked.addAttribute(.backgroundColor, value: Palette.highlight, range: range) }
        return marked
    }

    private func draw(_ decoration: BlockDecoration, in rect: NSRect) {
        switch decoration.kind {
        case .bullet(let level):
            let color = Palette.text
            let path = NSBezierPath(ovalIn: level.isMultiple(of: 2) ? rect : rect.insetBy(dx: 0.5, dy: 0.5))
            if level.isMultiple(of: 2) {
                color.setFill()
                path.fill()
            } else {
                color.setStroke()
                path.lineWidth = 1.2
                path.stroke()
            }
        case .checkbox(let isDone):
            let radius = rect.width * 0.28
            guard isDone else {
                let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: radius, yRadius: radius)
                outline.lineWidth = 1.5
                Palette.faint.setStroke()
                outline.stroke()
                return
            }
            Palette.link.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            let check = NSBezierPath()
            check.move(to: NSPoint(x: rect.minX + rect.width * 0.27, y: rect.minY + rect.height * 0.53))
            check.line(to: NSPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.69))
            check.line(to: NSPoint(x: rect.minX + rect.width * 0.74, y: rect.minY + rect.height * 0.33))
            check.lineWidth = max(1.5, rect.width * 0.11)
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            Palette.page.setStroke()
            check.stroke()
        case .image(let url, _):
            guard let image = imageProvider?(url) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
        case .rule:
            Palette.separator.setFill()
            rect.fill()
        case .tableRow, .fence, .spacer:
            break
        }
    }
}

extension String {
    /// Every place where a word of a search is, ignoring case and accents.
    func ranges(ofTerm term: String) -> [NSRange] {
        guard term.count > 1 else { return [] }
        let text = self as NSString
        var ranges: [NSRange] = []
        var remaining = NSRange(location: 0, length: text.length)
        while true {
            let match = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: remaining)
            guard match.location != NSNotFound, match.length > 0 else { return ranges }
            ranges.append(match)
            remaining = NSRange(NSMaxRange(match)..<text.length)
        }
    }
}
