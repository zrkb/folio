import Foundation

enum OrderedList {
    /// Makes the numbers of each list consecutive again after its lines were moved or split.
    static func renumbered(_ lines: [String]) -> [String] {
        let parsed = lines.map { line in
            let units = Array(line.utf16)
            return MarkdownLineParser.classify(units, 0..<units.count)
        }
        /// Next number of the list open at each level.
        var next: [Int: Int] = [:]
        return zip(lines, parsed).enumerated().map { index, pair in
            let (text, line) = pair
            guard case .ordered(let level, let number) = line.kind else {
                switch line.kind {
                // An item without number ends the lists at its level and deeper.
                case .bullet(let level), .task(let level, _): next = next.filter { $0.key < level }
                default: next = [:]
                }
                return text
            }
            next = next.filter { $0.key <= level }
            let expected = next[level] ?? firstNumber(of: parsed[index...], level: level)
            next[level] = expected + 1
            guard number != expected else { return text }
            let units = Array(text.utf16)
            let digits = units[line.markerStart...].prefix(while: \.isDigit)
            return String(decoding: units[..<digits.startIndex], as: UTF16.self) + "\(expected)"
                + String(decoding: units[digits.endIndex...], as: UTF16.self)
        }
    }

    /// A list starts with its lowest number, which may not be on top after moving lines.
    private static func firstNumber(of lines: ArraySlice<MarkdownLine>, level: Int) -> Int {
        var lowest = Int.max
        for line in lines {
            switch line.kind {
            case .ordered(level, let number): lowest = min(lowest, number)
            case .ordered(let other, _), .bullet(let other), .task(let other, _):
                if other < level || (other == level && !line.isOrdered) { return lowest }
            default: return lowest
            }
        }
        return lowest
    }
}

private extension MarkdownLine {
    var isOrdered: Bool { if case .ordered = kind { true } else { false } }
}
