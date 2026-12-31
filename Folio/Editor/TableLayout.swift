import AppKit

/// Measures of a table drawn as a grid. Every row of the table keeps a reference to it.
final class TableLayout: NSObject {
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 7

    /// Position of the vertical lines, starting with 0.
    let columnEdges: [CGFloat]
    let rows: [Row]

    struct Row {
        let height: CGFloat
        /// Text of each cell as it is drawn, without syntax.
        let cells: [NSAttributedString]
    }

    init(columnEdges: [CGFloat], rows: [Row]) {
        self.columnEdges = columnEdges
        self.rows = rows
    }

    var width: CGFloat { columnEdges.last ?? 0 }

    /// Area of the text of a cell, relative to the top left corner of its row.
    func textFrame(row: Int, column: Int) -> NSRect {
        NSRect(
            x: columnEdges[column] + Self.horizontalPadding, y: Self.verticalPadding,
            width: columnEdges[column + 1] - columnEdges[column] - Self.horizontalPadding * 2,
            height: rows[row].height - Self.verticalPadding * 2)
    }

    /// Splits the available width among the columns. Text wraps only if there is no room for every column.
    static func widths(natural: [CGFloat], minimum: [CGFloat], available: CGFloat) -> [CGFloat] {
        let total = natural.reduce(0, +), needed = minimum.reduce(0, +)
        if total <= available { return natural }
        if needed >= available { return minimum.map { ($0 * available / needed).rounded(.down) } }
        // Each column gets what it needs, and the rest goes to the ones with more text.
        let share = (available - needed) / (total - needed)
        return zip(natural, minimum).map { ($1 + ($0 - $1) * share).rounded(.down) }
    }
}

/// Text and size of the cells drawn before, so typing in a cell does not measure the whole table again.
@MainActor
final class TableCellCache {
    struct Key: Hashable {
        let markdown: String
        let isHeader: Bool
        let alignment: MarkdownTable.Alignment
        let showsSyntax: Bool
    }

    final class Cell {
        let text: NSAttributedString
        let naturalWidth: CGFloat
        let minimumWidth: CGFloat
        /// Look of the text when there is none.
        private let base: [NSAttributedString.Key: Any]
        private var heights: [CGFloat: CGFloat] = [:]

        private static let smallestWidth: CGFloat = 36
        /// Longer words are broken instead of making the column wider.
        private static let longestWord: CGFloat = 150

        init(text: NSAttributedString, base: [NSAttributedString.Key: Any]) {
            self.text = text
            self.base = base
            // One extra point, because text that fits exactly may wrap.
            naturalWidth = max(Self.smallestWidth, text.size().width.rounded(.up) + 1)
            var word: CGFloat = 0
            var start = 0
            let string = text.string as NSString
            for index in 0...string.length where index == string.length || UInt16(string.character(at: index)).isWhitespace {
                if index > start {
                    word = max(word, text.attributedSubstring(from: NSRange(start..<index)).size().width.rounded(.up) + 1)
                }
                start = index + 1
            }
            minimumWidth = min(naturalWidth, max(Self.smallestWidth, min(word, Self.longestWord)))
        }

        func height(width: CGFloat) -> CGFloat {
            if let height = heights[width] { return height }
            // Text that ends with a line break has one more line.
            let measured = NSMutableAttributedString(attributedString: text)
            if text.length == 0 || text.string.last?.isNewline == true { measured.append(NSAttributedString(string: " ", attributes: base)) }
            let height = measured.boundingRect(
                with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]
            ).height.rounded(.up)
            heights[width] = height
            return height
        }

    }

    private var cells: [Key: Cell] = [:]
    private var theme: EditorTheme?

    func cell(_ key: Key, theme: EditorTheme, make: () -> Cell) -> Cell {
        if theme != self.theme || cells.count > 4000 {
            cells = [:]
            self.theme = theme
        }
        if let cell = cells[key] { return cell }
        let cell = make()
        cells[key] = cell
        return cell
    }
}
