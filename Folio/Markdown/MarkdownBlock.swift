import Foundation

/// A piece of text with the same formatting, without Markdown syntax.
struct InlineRun: Equatable, Sendable {
    struct Style: OptionSet, Hashable, Sendable {
        let rawValue: Int

        static let bold = Style(rawValue: 1)
        static let italic = Style(rawValue: 2)
        static let strikethrough = Style(rawValue: 4)
        static let underline = Style(rawValue: 8)
        static let highlight = Style(rawValue: 16)
        static let code = Style(rawValue: 32)
        static let tag = Style(rawValue: 64)
    }

    var text: String
    var style: Style = []
    var link: String?
}

/// Structure of a note, shared by everything that turns Markdown into another format.
enum MarkdownBlock: Equatable, Sendable {
    enum ListMarker: Equatable, Sendable {
        case bullet
        case number(Int)
        case task(isDone: Bool)
    }

    struct ListItem: Equatable, Sendable {
        var marker: ListMarker
        var level: Int
        var runs: [InlineRun]
    }

    case heading(level: Int, runs: [InlineRun])
    /// Lines that follow each other without a blank line.
    case paragraph(lines: [[InlineRun]])
    case quote(lines: [[InlineRun]])
    case list(items: [ListItem])
    case code(language: String, text: String)
    case image(alt: String, destination: String)
    /// Every row has as many cells as the header.
    case table(alignments: [MarkdownTable.Alignment], header: [[InlineRun]], rows: [[[InlineRun]]])
    case rule

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        let text = Array(markdown.utf16)
        return MarkdownBlockBuilder(text: text).build(MarkdownLineParser.parse(text)[...])
    }
}

struct MarkdownBlockBuilder {
    let text: [UInt16]
    /// Leaves out everything outside this range.
    var selection: Range<Int>?

    func build(_ lines: ArraySlice<MarkdownLine>) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var index = lines.startIndex
        // Whether the next line of text belongs to the block before it.
        var continues = false

        while index < lines.endIndex {
            let line = lines[index]
            var next = index + 1
            var staysOpen = false
            switch line.kind {
            case .title:
                blocks.append(.heading(level: 1, runs: runs(in: line)))
            case .paragraph:
                if line.range.allSatisfy({ text[$0].isWhitespace }) { break }
                staysOpen = true
                if continues, case .paragraph(let previous) = blocks.last {
                    blocks[blocks.count - 1] = .paragraph(lines: previous + [runs(in: line.content)])
                } else {
                    blocks.append(.paragraph(lines: [runs(in: line.content)]))
                }
            case .heading(let level):
                blocks.append(.heading(level: level, runs: runs(in: line.content)))
            case .quote:
                staysOpen = true
                if continues, case .quote(let previous) = blocks.last {
                    blocks[blocks.count - 1] = .quote(lines: previous + [runs(in: line.content)])
                } else {
                    blocks.append(.quote(lines: [runs(in: line.content)]))
                }
            case .bullet(let level): append(.init(marker: .bullet, level: level, runs: runs(in: line.content)))
            case .task(let level, let isDone):
                append(.init(marker: .task(isDone: isDone), level: level, runs: runs(in: line.content)))
            case .ordered(let level, let number):
                append(.init(marker: .number(number), level: level, runs: runs(in: line.content)))
            case .rule:
                blocks.append(.rule)
            case .image(let alt, let destination):
                blocks.append(.image(alt: alt, destination: destination))
            case .fence:
                let info = string(line.range).trimmingCharacters(in: CharacterSet(charactersIn: "`").union(.whitespaces))
                let end = lines[next...].firstIndex { $0.kind != .code } ?? lines.endIndex
                blocks.append(.code(
                    language: info.split(separator: " ").first.map(String.init) ?? "",
                    text: lines[next..<end].map { string(selected($0.range)) }.joined(separator: "\n")))
                // The closing fence, unless the note ends before it.
                next = min(end + 1, lines.endIndex)
            case .code:
                let end = lines[index...].firstIndex { $0.kind != .code } ?? lines.endIndex
                blocks.append(.code(
                    language: "", text: lines[index..<end].map { string(selected($0.range)) }.joined(separator: "\n")))
                next = min(end + 1, lines.endIndex)
            case .tableRow:
                next = lines[index...].firstIndex { $0.kind != .tableRow } ?? lines.endIndex
                if let table = MarkdownTable(lines: lines[index..<next], in: text) {
                    blocks.append(block(for: table))
                } else {
                    blocks.append(.paragraph(lines: lines[index..<next].map { runs(in: $0.range) }))
                }
            }
            continues = staysOpen
            index = next
        }
        return blocks

        func append(_ item: MarkdownBlock.ListItem) {
            if case .list(let items) = blocks.last, index > lines.startIndex, lines[index - 1].isListItem {
                blocks[blocks.count - 1] = .list(items: items + [item])
            } else {
                blocks.append(.list(items: [item]))
            }
        }
    }

    private func block(for table: MarkdownTable) -> MarkdownBlock {
        func cells(of row: MarkdownTable.Row) -> [[InlineRun]] {
            (0..<table.columnCount).map { $0 < row.cellCount ? runs(in: row.cell($0, in: text), isCell: true) : [] }
        }
        return .table(alignments: table.alignments(in: text), header: cells(of: table.header), rows: table.body.map(cells))
    }

    /// Formatted text of a line. Code and titles have no formatting: they are literal.
    func runs(in line: MarkdownLine) -> [InlineRun] {
        switch line.kind {
        case .fence, .rule, .image: return []
        case .title, .code:
            let literal = string(selected(line.range))
            return literal.isEmpty ? [] : [InlineRun(text: literal)]
        default: return runs(in: line.content)
        }
    }

    /// Cells of a table row, or of what looks like one.
    func cells(of line: MarkdownLine) -> [[InlineRun]] {
        guard let row = MarkdownTable.row(line, in: text) else { return [runs(in: line.range)] }
        return (0..<row.cellCount).map { row.cell($0, in: text) }
            .filter { cell in selection.map { $0.lowerBound <= cell.upperBound && cell.lowerBound <= $0.upperBound } ?? true }
            .map { runs(in: $0, isCell: true) }
    }

    /// Whether a line is the one that separates the header of a table from its rows.
    func isTableDelimiter(_ line: MarkdownLine, at index: Int, in lines: ArraySlice<MarkdownLine>) -> Bool {
        guard line.kind == .tableRow, index > lines.startIndex, lines[index - 1].kind == .tableRow else { return false }
        return index == lines.startIndex + 1 || lines[index - 2].kind != .tableRow
            ? MarkdownTable.row(line, in: text)?.isDelimiter(in: text) ?? false : false
    }

    private func selected(_ range: Range<Int>) -> Range<Int> {
        selection.map { range.clamped(to: $0) } ?? range
    }

    /// Splits a range of one line into pieces that share the same formatting.
    func runs(in range: Range<Int>, isCell: Bool = false) -> [InlineRun] {
        struct Look: Equatable {
            var style: InlineRun.Style = []
            var link: String?
        }
        var looks = Array(repeating: Look(), count: range.count)
        var isHidden = Array(repeating: false, count: range.count)
        for span in MarkdownInlineParser(text).parse(range) {
            for marker in span.markers { for index in marker { isHidden[index - range.lowerBound] = true } }
            for index in span.content {
                let offset = index - range.lowerBound
                switch span.kind {
                case .link(let destination), .autolink(let destination): looks[offset].link = destination
                default: looks[offset].style.formUnion(span.kind.style)
                }
            }
        }

        var runs: [InlineRun] = []
        var pending: [UInt16] = []
        var current = Look()
        func flush() {
            guard !pending.isEmpty else { return }
            let content = String(decoding: pending, as: UTF16.self)
            runs.append(InlineRun(
                text: isCell ? MarkdownTable.visibleText(of: content) : content, style: current.style, link: current.link))
            pending = []
        }
        for index in selected(range) where !isHidden[index - range.lowerBound] {
            let look = looks[index - range.lowerBound]
            if look != current {
                flush()
                current = look
            }
            pending.append(text[index])
        }
        flush()
        return runs
    }

    private func string(_ range: Range<Int>) -> String { String(decoding: text[range], as: UTF16.self) }
}

private extension MarkdownInlineSpan.Kind {
    var style: InlineRun.Style {
        switch self {
        case .bold: .bold
        case .italic: .italic
        case .strikethrough: .strikethrough
        case .highlight: .highlight
        case .underline: .underline
        case .code: .code
        case .tag: .tag
        case .link, .autolink, .escape: []
        }
    }
}

extension MarkdownLine {
    var isListItem: Bool {
        switch kind {
        case .bullet, .task, .ordered: true
        default: false
        }
    }
}
