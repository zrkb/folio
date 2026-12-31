import Foundation

/// A table as its cells, which are easier to change than its lines.
struct TableContent: Equatable, Sendable {
    private(set) var alignments: [MarkdownTable.Alignment]
    /// Markdown of every cell. The first row is the header, and all rows have the same number of cells.
    private(set) var rows: [[String]]

    var columnCount: Int { alignments.count }

    init(rows: [[String]], alignments: [MarkdownTable.Alignment] = []) {
        let count = max(1, rows.map(\.count).max() ?? 0)
        self.rows = rows.map { $0 + Array(repeating: "", count: count - $0.count) }
        self.alignments = Array(alignments.prefix(count)) + Array(repeating: .natural, count: max(0, count - alignments.count))
    }

    init(_ table: MarkdownTable, in text: [UInt16]) {
        self.init(
            rows: table.contentRows.map { row in
                (0..<row.cellCount).map { String(decoding: text[row.cell($0, in: text)], as: UTF16.self) }
            },
            alignments: table.alignments(in: text))
    }

    // MARK: Markdown

    var lines: [String] {
        let delimiter = "|" + alignments.map(\.delimiter).joined(separator: "|") + "|"
        return [Self.line(rows[0]), delimiter] + rows.dropFirst().map(Self.line)
    }

    static func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }

    /// Offset of a cell in `lines`, once they are joined with line breaks.
    func offset(row: Int, column: Int) -> Int {
        let line = row == 0 ? 0 : row + 1
        return lines.prefix(line).reduce(0) { $0 + $1.utf16.count + 1 }
            + 2 + rows[row].prefix(column).reduce(0) { $0 + $1.utf16.count + 3 }
    }

    // MARK: Changes

    mutating func set(_ cell: String, row: Int, column: Int) {
        while rows.count <= row { insertRow(at: rows.count) }
        while columnCount <= column { insertColumn(at: columnCount) }
        rows[row][column] = cell
    }

    mutating func insertRow(at index: Int) { rows.insert(Array(repeating: "", count: columnCount), at: index) }

    mutating func insertColumn(at index: Int) {
        for row in rows.indices { rows[row].insert("", at: index) }
        alignments.insert(.natural, at: index)
    }

    mutating func removeRow(at index: Int) { rows.remove(at: index) }

    mutating func removeColumn(at index: Int) {
        for row in rows.indices { rows[row].remove(at: index) }
        alignments.remove(at: index)
    }

    mutating func swapRows(_ first: Int, _ second: Int) { rows.swapAt(first, second) }

    mutating func swapColumns(_ first: Int, _ second: Int) {
        for row in rows.indices { rows[row].swapAt(first, second) }
        alignments.swapAt(first, second)
    }

    mutating func align(column: Int, _ alignment: MarkdownTable.Alignment) { alignments[column] = alignment }

    /// Sorts the rows under the header. Numbers go by value, and empty cells always go last.
    mutating func sort(by column: Int, ascending: Bool) {
        let sorted = rows.dropFirst().enumerated().sorted { first, second in
            let (a, b) = (Self.plain(first.element[column]), Self.plain(second.element[column]))
            if a.isEmpty != b.isEmpty { return b.isEmpty }
            let order = a.localizedStandardCompare(b)
            return order == .orderedSame ? first.offset < second.offset : (order == .orderedAscending) == ascending
        }
        rows = [rows[0]] + sorted.map(\.element)
    }

    private static func plain(_ cell: String) -> String {
        let text = Array(cell.utf16)
        return MarkdownBlockBuilder(text: text).runs(in: 0..<text.count, isCell: true).map(\.text).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Cells

    /// Text of a cell while it is edited: with real line breaks and pipes.
    static func text(ofCell markdown: String) -> String { MarkdownTable.visibleText(of: markdown) }

    static func markdown(ofCell text: String) -> String {
        var result = ""
        var backslashes = 0
        for character in text {
            switch character {
            // A pipe that is already escaped would become a real one with another backslash.
            case "|": result += backslashes.isMultiple(of: 2) ? "\\|" : "|"
            case _ where character.isNewline: result += "<br>"
            case "\t": result += " "
            default: result.append(character)
            }
            backslashes = character == "\\" ? backslashes + 1 : 0
        }
        return result
    }

    // MARK: Spreadsheets

    /// Reads cells separated by tabs or commas, as spreadsheets write them. Fails if it does not look like a table.
    init?(separated text: String, by separator: Character) {
        var rows: [[String]] = [[""]]
        var isQuoted = false
        var characters = Array(text.replacing("\r\n", with: "\n"))
        while characters.last?.isNewline == true { characters.removeLast() }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            index += 1
            if isQuoted {
                if character != "\"" {
                    rows[rows.count - 1][rows[rows.count - 1].count - 1].append(character)
                } else if index < characters.count, characters[index] == "\"" {
                    rows[rows.count - 1][rows[rows.count - 1].count - 1].append("\"")
                    index += 1
                } else {
                    isQuoted = false
                }
            } else if character == "\"", rows[rows.count - 1].last == "" {
                isQuoted = true
            } else if character == separator {
                rows[rows.count - 1].append("")
            } else if character.isNewline {
                rows.append([""])
            } else {
                rows[rows.count - 1][rows[rows.count - 1].count - 1].append(character)
            }
        }
        guard !isQuoted, let count = rows.first?.count, count > 1, rows.allSatisfy({ $0.count == count }) else { return nil }
        self.init(rows: rows.map { $0.map { Self.markdown(ofCell: $0.trimmingCharacters(in: .whitespaces)) } })
    }
}

private extension MarkdownTable.Alignment {
    var delimiter: String {
        switch self {
        case .natural: "---"
        case .left: ":--"
        case .center: ":-:"
        case .right: "--:"
        }
    }
}
