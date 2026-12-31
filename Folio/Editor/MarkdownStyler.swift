import AppKit

extension NSAttributedString.Key {
    /// Inline syntax that is hidden unless the caret is on its line.
    static let markdownMarker = NSAttributedString.Key("folio.marker")
    /// Characters that are always hidden, such as the text behind a checkbox or image.
    static let markdownConcealed = NSAttributedString.Key("folio.concealed")
    /// First character of an element drawn by the layout manager. Holds a `BlockDecoration`.
    static let markdownDecoration = NSAttributedString.Key("folio.decoration")
    /// Paragraph background. Holds a `BlockBackground` raw value.
    static let markdownBackground = NSAttributedString.Key("folio.background")
    /// Rounded shape behind some words. Holds an `InlineBackground` raw value.
    static let markdownInlineBackground = NSAttributedString.Key("folio.inlineBackground")
}

enum BlockBackground: Int {
    case code
    case quote
}

enum InlineBackground: Int {
    case code
    case highlight
    case tag

    var color: NSColor {
        switch self {
        case .code: Palette.block
        case .highlight: Palette.highlight
        case .tag: Palette.pill
        }
    }

    /// How far the shape extends past the text on each side.
    var padding: CGFloat { self == .tag ? 7 : 3 }
}

/// Element drawn in place of its Markdown source.
final class BlockDecoration: NSObject {
    enum Kind: Equatable {
        case bullet(level: Int)
        case checkbox(isDone: Bool)
        case image(url: URL, size: CGSize)
        case rule
        case fence
        case tableRow(TableLayout, index: Int)
        /// Nothing, in place of the line under the header of a table.
        case spacer
    }

    let kind: Kind
    let width: CGFloat

    init(kind: Kind, width: CGFloat) {
        self.kind = kind
        self.width = width
    }

    /// Rules and fences show their source while the caret is on them.
    var isRevealedOnActiveLine: Bool { kind == .rule || kind == .fence }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? BlockDecoration else { return false }
        return other.kind == kind && other.width == width
    }

    override var hash: Int { width.hashValue }
}

/// Applies display attributes to Markdown text. It never changes a character.
@MainActor
struct MarkdownStyler {
    static let maximumImageHeight: CGFloat = 640
    nonisolated static let imagePadding: CGFloat = 8
    private static let minimumTableFontSize: CGFloat = 10

    var theme: EditorTheme
    let images: ImageCache
    let cells: TableCellCache
    let availableWidth: CGFloat
    /// Offset of the `|` before the table cell being edited, which shows its syntax.
    var editedCell: Int?

    var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: theme.bodyFont,
            .foregroundColor: Palette.text,
            .paragraphStyle: paragraphStyle(),
        ]
    }

    /// Tables have to be complete: all their lines are needed to know the width of each column.
    func style(_ storage: NSTextStorage, text: [UInt16], lines: ArraySlice<MarkdownLine>) {
        storage.beginEditing()
        var index = lines.startIndex
        while index < lines.endIndex {
            guard lines[index].kind == .tableRow else {
                style(lines[index], in: storage, text: text)
                index += 1
                continue
            }
            let end = lines[index...].firstIndex { $0.kind != .tableRow } ?? lines.endIndex
            let rows = lines[index..<end]
            if let table = MarkdownTable(lines: rows, in: text) {
                styleGrid(table, in: storage, text: text)
            } else {
                styleTableSource(rows, in: storage, text: text)
            }
            index = end
        }
        storage.endEditing()
    }

    /// Range of a line including its line break, which carries the paragraph style too.
    private func fullRange(_ line: MarkdownLine, in storage: NSTextStorage) -> NSRange {
        NSRange(line.range.lowerBound..<min(line.range.upperBound + 1, storage.length))
    }

    private func style(_ line: MarkdownLine, in storage: NSTextStorage, text: [UInt16]) {
        let full = fullRange(line, in: storage)
        storage.setAttributes(baseAttributes, range: full)
        if line.kind == .title {
            storage.addAttributes(titleAttributes, range: full)
            return
        }
        guard !line.range.isEmpty else {
            if line.kind == .code { styleCode(full, in: storage) }
            return
        }

        switch line.kind {
        case .title, .tableRow:
            break
        case .paragraph:
            styleInline(line, in: storage, text: text, font: theme.bodyFont)
        case .heading(let level):
            let font = theme.headingFont(level: level)
            let style = paragraphStyle(font: font, spacingBefore: theme.fontSize * (level <= 2 ? 0.7 : 0.4))
            storage.addAttributes([.font: font, .paragraphStyle: style], range: full)
            if !line.content.isEmpty { hide(line.prefix, in: storage) }
            styleInline(line, in: storage, text: text, font: font)
        case .bullet(let level):
            decoratePrefix(line, level: level, kind: .bullet(level: level), in: storage, full: full)
            styleInline(line, in: storage, text: text, font: theme.bodyFont)
        case .task(let level, let isDone):
            decoratePrefix(line, level: level, kind: .checkbox(isDone: isDone), in: storage, full: full)
            if isDone {
                storage.addAttributes([
                    .foregroundColor: Palette.mutedText,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                ], range: NSRange(line.content))
            }
            styleInline(line, in: storage, text: text, font: theme.bodyFont)
        case .ordered(let level, _):
            let indent = CGFloat(level) * theme.indentWidth
            let marker = NSRange(line.markerStart..<line.prefix.upperBound)
            let markerWidth = (storage.string as NSString).substring(with: marker).size(withAttributes: [.font: theme.bodyFont]).width
            storage.addAttribute(
                .paragraphStyle, value: paragraphStyle(firstIndent: indent, indent: indent + markerWidth.rounded(.up)), range: full)
            conceal(line.prefix.lowerBound..<line.markerStart, in: storage)
            storage.addAttribute(.foregroundColor, value: Palette.text, range: marker)
            styleInline(line, in: storage, text: text, font: theme.bodyFont)
        case .quote:
            storage.addAttributes([
                .paragraphStyle: paragraphStyle(firstIndent: 16, indent: 16),
                .foregroundColor: Palette.mutedText,
                .markdownBackground: BlockBackground.quote.rawValue,
            ], range: full)
            if !line.content.isEmpty { hide(line.prefix, in: storage) }
            styleInline(line, in: storage, text: text, font: theme.bodyFont)
        case .rule:
            decorate(line.range, kind: .rule, width: 1, in: storage)
            storage.addAttribute(.foregroundColor, value: Palette.faint, range: NSRange(line.range))
        case .image(_, let destination):
            styleImage(line, destination: destination, in: storage, full: full)
        case .fence:
            styleCode(full, in: storage)
            storage.addAttribute(.foregroundColor, value: Palette.faint, range: full)
            decorate(line.range, kind: .fence, width: 1, in: storage)
        case .code:
            styleCode(full, in: storage)
        }
    }

    // MARK: Blocks

    var titleAttributes: [NSAttributedString.Key: Any] {
        let style = paragraphStyle(font: theme.titleFont)
        style.paragraphSpacing = (theme.fontSize * 0.5).rounded()
        return [.font: theme.titleFont, .foregroundColor: Palette.text, .paragraphStyle: style]
    }

    private func styleCode(_ range: NSRange, in storage: NSTextStorage) {
        let font = theme.blockCodeFont
        let style = paragraphStyle(font: font, firstIndent: 14, indent: 14, tailIndent: -14)
        style.paragraphSpacing = 0
        storage.addAttributes([
            .font: font,
            .paragraphStyle: style,
            .markdownBackground: BlockBackground.code.rawValue,
        ], range: range)
    }

    private func decoratePrefix(
        _ line: MarkdownLine, level: Int, kind: BlockDecoration.Kind, in storage: NSTextStorage, full: NSRange
    ) {
        let indent = CGFloat(level) * theme.indentWidth
        storage.addAttribute(
            .paragraphStyle, value: paragraphStyle(firstIndent: indent, indent: indent + theme.indentWidth), range: full)
        conceal(line.prefix.lowerBound..<line.markerStart, in: storage)
        decorate(line.markerStart..<line.prefix.upperBound, kind: kind, width: theme.indentWidth, in: storage)
    }

    private func styleImage(_ line: MarkdownLine, destination: String, in storage: NSTextStorage, full: NSRange) {
        guard let url = images.store.url(forMarkdownPath: destination), let natural = images.size(of: url) else {
            storage.addAttribute(.foregroundColor, value: Palette.faint, range: full)
            return
        }
        let scale = min(1, availableWidth / natural.width, Self.maximumImageHeight / natural.height)
        let size = CGSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = size.height + Self.imagePadding * 2
        storage.addAttribute(.paragraphStyle, value: style, range: full)
        // One point narrower than the column, so the line never wraps.
        decorate(line.range, kind: .image(url: url, size: size), width: max(1, size.width - 1), in: storage)
    }

    private func decorate(_ range: Range<Int>, kind: BlockDecoration.Kind, width: CGFloat, in storage: NSTextStorage) {
        let decoration = BlockDecoration(kind: kind, width: width)
        storage.addAttribute(.markdownDecoration, value: decoration, range: NSRange(location: range.lowerBound, length: 1))
        let key: NSAttributedString.Key = decoration.isRevealedOnActiveLine ? .markdownMarker : .markdownConcealed
        let rest = NSRange((range.lowerBound + 1)..<range.upperBound)
        if rest.length > 0 { storage.addAttribute(key, value: true, range: rest) }
    }

    private func conceal(_ range: Range<Int>, in storage: NSTextStorage) {
        if !range.isEmpty { storage.addAttribute(.markdownConcealed, value: true, range: NSRange(range)) }
    }

    private func hide(_ range: Range<Int>, in storage: NSTextStorage) {
        storage.addAttributes([.markdownMarker: true, .foregroundColor: Palette.faint], range: NSRange(range))
    }

    private func paragraphStyle(
        font: NSFont? = nil, firstIndent: CGFloat = 0, indent: CGFloat = 0, tailIndent: CGFloat = 0, spacingBefore: CGFloat = 0
    ) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = theme.lineSpacing(for: font ?? theme.bodyFont)
        style.paragraphSpacing = (theme.fontSize * theme.paragraphSpacing).rounded()
        style.paragraphSpacingBefore = spacingBefore.rounded()
        style.alignment = theme.alignment
        style.firstLineHeadIndent = firstIndent
        style.headIndent = indent
        style.tailIndent = tailIndent
        style.tabStops = []
        style.defaultTabInterval = theme.indentWidth
        return style
    }

    // MARK: Tables

    /// Lines that do not make up a table yet, as text. Shrunk so that they fit the column instead of wrapping.
    private func styleTableSource(_ lines: ArraySlice<MarkdownLine>, in storage: NSTextStorage, text: [UInt16]) {
        var font = theme.blockCodeFont
        let characterWidth = "0".size(withAttributes: [.font: font]).width
        let rowWidth = CGFloat(lines.map(\.range.count).max() ?? 0) * characterWidth
        if rowWidth > availableWidth {
            let size = (font.pointSize * availableWidth / rowWidth * 2).rounded(.down) / 2
            font = theme.codeFont.font(size: max(Self.minimumTableFontSize - 1, size))
        }
        for line in lines {
            let full = fullRange(line, in: storage)
            storage.setAttributes(baseAttributes, range: full)
            storage.addAttribute(.font, value: font, range: full)
            styleInline(line, in: storage, text: text, font: font, hidesMarkers: false)
        }
    }

    /// Turns the lines of a table into rows drawn by the layout manager. The text itself is hidden.
    private func styleGrid(_ table: MarkdownTable, in storage: NSTextStorage, text: [UInt16]) {
        let layout = layout(of: table, in: text)
        for (index, row) in table.contentRows.enumerated() {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = layout.rows[index].height
            style.maximumLineHeight = layout.rows[index].height
            // Leaves room for the button that adds a row.
            if index == table.contentRows.count - 1 { style.paragraphSpacing = 18 }
            let full = NSRange(row.range.lowerBound..<min(row.range.upperBound + 1, storage.length))
            storage.setAttributes(baseAttributes, range: full)
            storage.addAttribute(.paragraphStyle, value: style, range: full)
            // Narrower than the column, so the line never wraps.
            decorate(
                row.range, kind: .tableRow(layout, index: index), width: max(1, min(layout.width, availableWidth) - 1), in: storage)
        }

        let delimiter = NSRange(table.delimiter.range.lowerBound..<min(table.delimiter.range.upperBound + 1, storage.length))
        let collapsed = NSMutableParagraphStyle()
        collapsed.maximumLineHeight = 1
        storage.setAttributes(baseAttributes, range: delimiter)
        storage.addAttribute(.paragraphStyle, value: collapsed, range: delimiter)
        decorate(table.delimiter.range, kind: .spacer, width: 1, in: storage)
    }

    private func layout(of table: MarkdownTable, in text: [UInt16]) -> TableLayout {
        let alignments = table.alignments(in: text)
        let cells = table.contentRows.enumerated().map { index, row in
            alignments.indices.map { column in
                let range = column < row.cellCount ? row.cell(column, in: text) : row.range.upperBound..<row.range.upperBound
                let isEdited = column < row.cellCount && row.pipes[column] == editedCell
                return cell(TableCellCache.Key(
                    markdown: String(decoding: text[range], as: UTF16.self), isHeader: index == 0,
                    alignment: alignments[column], showsSyntax: isEdited))
            }
        }
        let widths = TableLayout.widths(
            natural: alignments.indices.map { column in cells.map { $0[column].naturalWidth }.max() ?? 0 },
            minimum: alignments.indices.map { column in cells.map { $0[column].minimumWidth }.max() ?? 0 },
            available: availableWidth - TableLayout.horizontalPadding * 2 * CGFloat(alignments.count))
        return TableLayout(
            columnEdges: widths.reduce(into: [0]) { $0.append($0.last! + $1 + TableLayout.horizontalPadding * 2) },
            rows: cells.map { row in
                TableLayout.Row(
                    height: (zip(row, widths).map { $0.height(width: $1) }.max() ?? 0) + TableLayout.verticalPadding * 2,
                    cells: row.map(\.text))
            })
    }

    private func cell(_ key: TableCellCache.Key) -> TableCellCache.Cell {
        cells.cell(key, theme: theme) {
            var styler = self
            styler.theme = theme.forCell(isHeader: key.isHeader, alignment: key.alignment)
            return TableCellCache.Cell(
                text: styler.cellText(TableContent.text(ofCell: key.markdown), showsSyntax: key.showsSyntax),
                base: styler.baseAttributes)
        }
    }

    /// Text of a cell with its formatting applied, looking the same as in the editor.
    private func cellText(_ text: String, showsSyntax: Bool) -> NSAttributedString {
        let storage = NSTextStorage(string: text)
        let units = Array(text.utf16)
        style(storage, text: units, lines: MarkdownLineParser.parseCell(units)[...])
        let result = NSMutableAttributedString(attributedString: storage)
        let everything = NSRange(location: 0, length: result.length)
        result.enumerateAttribute(.markdownInlineBackground, in: everything) { value, range, _ in
            guard let kind = (value as? Int).flatMap(InlineBackground.init) else { return }
            result.addAttribute(.backgroundColor, value: kind.color, range: range)
        }
        result.enumerateAttribute(.link, in: everything) { value, range, _ in
            guard value != nil else { return }
            result.removeAttribute(.link, range: range)
            result.addAttributes(
                [.foregroundColor: Palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        }
        if !showsSyntax {
            var hidden: [NSRange] = []
            result.enumerateAttribute(.markdownMarker, in: everything) { value, range, _ in if value != nil { hidden.append(range) } }
            for range in hidden.reversed() { result.deleteCharacters(in: range) }
        }
        return result
    }

    // MARK: Inline

    private func styleInline(
        _ line: MarkdownLine, in storage: NSTextStorage, text: [UInt16], font: NSFont, hidesMarkers: Bool = true
    ) {
        styleInline(line.content, in: storage, text: text, font: font, hidesMarkers: hidesMarkers)
    }

    private func styleInline(
        _ range: Range<Int>, in storage: NSTextStorage, text: [UInt16], font: NSFont, hidesMarkers: Bool = true
    ) {
        for span in MarkdownInlineParser(text).parse(range) {
            let content = NSRange(span.content)
            switch span.kind {
            case .bold: addTrait(.bold, to: content, in: storage)
            case .italic: addTrait(.italic, to: content, in: storage)
            case .strikethrough:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: content)
            case .underline:
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: content)
            case .highlight:
                storage.addAttribute(.markdownInlineBackground, value: InlineBackground.highlight.rawValue, range: content)
            case .code:
                storage.addAttributes([
                    .font: theme.codeFont.font(size: (font.pointSize * 0.88).rounded()),
                    .markdownInlineBackground: InlineBackground.code.rawValue,
                ], range: content)
            case .link(let destination), .autolink(let destination):
                storage.addAttribute(.link, value: destination, range: content)
            case .tag:
                storage.addAttributes([
                    .foregroundColor: Palette.mutedText,
                    .markdownInlineBackground: InlineBackground.tag.rawValue,
                ], range: content)
            case .escape:
                break
            }
            if let shape = Self.inlineBackground(of: span.kind) {
                // Moves the neighboring words away, so the shape does not touch them.
                let start = min(span.content.lowerBound, span.markers.first?.lowerBound ?? .max)
                if start > range.lowerBound {
                    storage.addAttribute(.kern, value: shape.padding, range: NSRange(location: start - 1, length: 1))
                }
                if !span.content.isEmpty {
                    let last = NSRange(location: span.content.upperBound - 1, length: 1)
                    storage.addAttribute(.kern, value: shape.padding, range: last)
                }
            }
            for marker in span.markers {
                if hidesMarkers {
                    hide(marker, in: storage)
                } else {
                    storage.addAttribute(.foregroundColor, value: Palette.faint, range: NSRange(marker))
                }
            }
        }
    }

    private static func inlineBackground(of kind: MarkdownInlineSpan.Kind) -> InlineBackground? {
        switch kind {
        case .highlight: .highlight
        case .code: .code
        case .tag: .tag
        default: nil
        }
    }

    private func addTrait(_ trait: NSFontDescriptor.SymbolicTraits, to range: NSRange, in storage: NSTextStorage) {
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            guard let font = value as? NSFont else { return }
            let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait))
            if let styled = NSFont(descriptor: descriptor, size: font.pointSize) {
                storage.addAttribute(.font, value: styled, range: subrange)
            }
        }
    }
}
