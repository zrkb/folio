import Foundation

/// Cells of a run of table rows. Exists only if the table is complete enough to be drawn as a grid.
struct MarkdownTable {
    enum Alignment: String, Sendable {
        case natural
        case left
        case center
        case right
    }

    struct Row {
        /// Offsets of the `|` characters.
        var pipes: [Int]
        var range: Range<Int>

        /// Text between two pipes, without the spaces around it.
        func cell(_ index: Int, in text: [UInt16]) -> Range<Int> {
            var start = pipes[index] + 1, end = pipes[index + 1]
            while start < end, text[start].isBlank { start += 1 }
            while end > start, text[end - 1].isBlank { end -= 1 }
            return start..<end
        }

        var cellCount: Int { pipes.count - 1 }

        /// Whether every cell is made of dashes, with optional colons.
        func isDelimiter(in text: [UInt16]) -> Bool {
            (0..<cellCount).allSatisfy { index in
                let cell = text[cell(index, in: text)]
                return cell.contains(.dash) && cell.allSatisfy { $0 == .dash || $0 == .colon }
            }
        }
    }

    let header: Row
    let delimiter: Row
    let body: [Row]

    var contentRows: [Row] { [header] + body }
    var columnCount: Int { contentRows.map(\.cellCount).max() ?? 0 }

    /// Alignment of every column, set by the colons of the delimiter row.
    func alignments(in text: [UInt16]) -> [Alignment] {
        (0..<columnCount).map { column in
            guard column < delimiter.cellCount else { return .natural }
            let cell = text[delimiter.cell(column, in: text)]
            return switch (cell.first == .colon, cell.last == .colon) {
            case (true, true): .center
            case (true, false): .left
            case (false, true): .right
            case (false, false): .natural
            }
        }
    }

    /// A cell is always one line of Markdown, so line breaks are written as `<br>` and pipes are escaped, even in code.
    static func visibleText(of cell: String) -> String {
        cell.replacing(/\ ?<br ?\/?> ?/.ignoresCase(), with: "\n").replacing("\\|", with: "|")
    }

    init?(lines: ArraySlice<MarkdownLine>, in text: [UInt16]) {
        let rows = lines.compactMap { Self.row($0, in: text) }
        guard rows.count == lines.count, rows.count >= 2, rows[1].isDelimiter(in: text) else { return nil }
        header = rows[0]
        delimiter = rows[1]
        body = Array(rows.dropFirst(2))
    }

    static func row(_ line: MarkdownLine, in text: [UInt16]) -> Row? {
        var pipes: [Int] = []
        var index = line.range.lowerBound
        while index < line.range.upperBound {
            if text[index] == .backslash { index += 1 } else if text[index] == .pipe { pipes.append(index) }
            index += 1
        }
        guard let last = pipes.last, pipes.count >= 2, line.markerStart == pipes[0],
              text[(last + 1)..<line.range.upperBound].allSatisfy(\.isBlank) else { return nil }
        return Row(pipes: pipes, range: line.range)
    }
}
