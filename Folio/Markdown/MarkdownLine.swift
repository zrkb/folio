import Foundation

enum MarkdownLineKind: Equatable, Sendable {
    /// First line of the editor. It is stored as the note's title, not as Markdown.
    case title
    case paragraph
    case heading(level: Int)
    case bullet(level: Int)
    case task(level: Int, isDone: Bool)
    case ordered(level: Int, number: Int)
    case quote
    case rule
    case image(alt: String, destination: String)
    case tableRow
    case fence
    case code
}

/// One line of a Markdown document. All ranges are UTF-16 offsets into the whole document.
struct MarkdownLine: Equatable, Sendable {
    var kind: MarkdownLineKind
    /// The line without its line break.
    var range: Range<Int>
    /// Leading whitespace plus the list, heading or quote marker, including the space after it.
    var prefix: Range<Int>
    /// Offset of the marker's first character inside `prefix`.
    var markerStart: Int

    var content: Range<Int> { prefix.upperBound..<range.upperBound }
}

enum MarkdownLineParser {
    /// Parses an editor document, where the first line is the title and the rest is Markdown.
    static func parseDocument(_ text: [UInt16]) -> [MarkdownLine] {
        let end = text.firstIndex(where: isLineBreak) ?? text.count
        let title = MarkdownLine(kind: .title, range: 0..<end, prefix: 0..<0, markerStart: 0)
        return end < text.count ? [title] + parse(text, from: startOfLine(after: end, in: text)) : [title]
    }

    /// Lines of a table cell, which can only have inline formatting.
    static func parseCell(_ text: [UInt16]) -> [MarkdownLine] {
        var lines: [MarkdownLine] = []
        var start = 0
        while true {
            let end = text[start...].firstIndex(where: isLineBreak) ?? text.count
            lines.append(MarkdownLine(kind: .paragraph, range: start..<end, prefix: start..<start, markerStart: start))
            guard end < text.count else { return lines }
            start = startOfLine(after: end, in: text)
        }
    }

    static func parse(_ text: [UInt16], from offset: Int = 0) -> [MarkdownLine] {
        var lines: [MarkdownLine] = []
        var isInsideFence = false
        var start = offset
        while start <= text.count {
            var end = start
            while end < text.count, !isLineBreak(text[end]) { end += 1 }

            var line = classify(text, start..<end)
            if isInsideFence {
                if line.kind == .fence, isClosingFence(text, start..<end) {
                    isInsideFence = false
                } else {
                    line = MarkdownLine(kind: .code, range: start..<end, prefix: start..<start, markerStart: start)
                }
            } else if line.kind == .fence {
                isInsideFence = true
            }
            lines.append(line)

            guard end < text.count else { break }
            start = startOfLine(after: end, in: text)
        }
        return lines
    }

    private static func startOfLine(after lineBreak: Int, in text: [UInt16]) -> Int {
        let isPair = text[lineBreak] == .carriageReturn && lineBreak + 1 < text.count && text[lineBreak + 1] == .newline
        return lineBreak + (isPair ? 2 : 1)
    }

    static func isLineBreak(_ unit: UInt16) -> Bool {
        unit == .newline || unit == .carriageReturn || unit == 0x2028 || unit == 0x2029
    }

    /// Classifies a line on its own, without knowing whether it sits inside a code fence.
    static func classify(_ text: [UInt16], _ range: Range<Int>) -> MarkdownLine {
        var cursor = range.lowerBound
        var columns = 0
        while cursor < range.upperBound, text[cursor].isBlank {
            columns += text[cursor] == .tab ? 2 : 1
            cursor += 1
        }
        let marker = cursor
        let level = columns / 2

        func line(_ kind: MarkdownLineKind, prefixEnd: Int) -> MarkdownLine {
            MarkdownLine(kind: kind, range: range, prefix: range.lowerBound..<prefixEnd, markerStart: marker)
        }
        let plain = MarkdownLine(
            kind: .paragraph, range: range, prefix: range.lowerBound..<range.lowerBound, markerStart: range.lowerBound)
        guard marker < range.upperBound else { return plain }

        func isBlank(at index: Int) -> Bool { index < range.upperBound && text[index].isBlank }
        func runLength(of unit: UInt16, from index: Int) -> Int {
            var end = index
            while end < range.upperBound, text[end] == unit { end += 1 }
            return end - index
        }

        let first = text[marker]
        switch first {
        case .hash:
            let count = runLength(of: .hash, from: marker)
            if count <= 6, isBlank(at: marker + count) {
                return line(.heading(level: count), prefixEnd: marker + count + 1)
            }
        case .backtick where runLength(of: .backtick, from: marker) >= 3:
            let infoStart = marker + runLength(of: .backtick, from: marker)
            if !text[infoStart..<range.upperBound].contains(.backtick) { return line(.fence, prefixEnd: range.lowerBound) }
        case .greaterThan:
            return line(.quote, prefixEnd: marker + (isBlank(at: marker + 1) ? 2 : 1))
        case .pipe where runLength(of: .pipe, from: marker) == 1:
            if text[(marker + 1)..<range.upperBound].contains(.pipe) { return line(.tableRow, prefixEnd: range.lowerBound) }
        case .exclamation:
            if let image = MarkdownInlineParser(text).link(at: marker + 1, limit: range.upperBound, isImage: true),
               text[image.end..<range.upperBound].allSatisfy(\.isBlank) {
                let alt = String(decoding: text[image.content], as: UTF16.self)
                return line(.image(alt: alt, destination: image.destination), prefixEnd: range.lowerBound)
            }
        default:
            break
        }

        if first == .dash || first == .asterisk || first == .underscore,
           text[marker..<range.upperBound].allSatisfy({ $0 == first || $0.isBlank }),
           text[marker..<range.upperBound].count(where: { $0 == first }) >= 3 {
            return line(.rule, prefixEnd: range.lowerBound)
        }

        if first == .dash || first == .asterisk || first == .plus, isBlank(at: marker + 1) {
            let box = marker + 2
            if box + 2 < range.upperBound, text[box] == .openBracket, text[box + 2] == .closeBracket,
               [.space, .lowercaseX, .uppercaseX].contains(text[box + 1]),
               box + 3 == range.upperBound || isBlank(at: box + 3) {
                return line(
                    .task(level: level, isDone: text[box + 1] != .space),
                    prefixEnd: min(box + 4, range.upperBound))
            }
            return line(.bullet(level: level), prefixEnd: marker + 2)
        }

        var digitsEnd = marker
        while digitsEnd < range.upperBound, digitsEnd - marker < 9, text[digitsEnd].isDigit { digitsEnd += 1 }
        if digitsEnd > marker, digitsEnd < range.upperBound, [.period, .closeParenthesis].contains(text[digitsEnd]),
           isBlank(at: digitsEnd + 1) {
            let number = Int(String(decoding: text[marker..<digitsEnd], as: UTF16.self)) ?? 1
            return line(.ordered(level: level, number: number), prefixEnd: digitsEnd + 2)
        }
        return plain
    }

    private static func isClosingFence(_ text: [UInt16], _ range: Range<Int>) -> Bool {
        text[range].allSatisfy { $0 == .backtick || $0.isBlank }
    }
}

extension UInt16 {
    static let newline: UInt16 = 0x0A
    static let carriageReturn: UInt16 = 0x0D
    static let tab: UInt16 = 0x09
    static let space: UInt16 = 0x20
    static let exclamation: UInt16 = 0x21
    static let hash: UInt16 = 0x23
    static let openParenthesis: UInt16 = 0x28
    static let closeParenthesis: UInt16 = 0x29
    static let asterisk: UInt16 = 0x2A
    static let plus: UInt16 = 0x2B
    static let dash: UInt16 = 0x2D
    static let period: UInt16 = 0x2E
    static let slash: UInt16 = 0x2F
    static let colon: UInt16 = 0x3A
    static let lessThan: UInt16 = 0x3C
    static let equals: UInt16 = 0x3D
    static let greaterThan: UInt16 = 0x3E
    static let at: UInt16 = 0x40
    static let openBracket: UInt16 = 0x5B
    static let backslash: UInt16 = 0x5C
    static let closeBracket: UInt16 = 0x5D
    static let underscore: UInt16 = 0x5F
    static let backtick: UInt16 = 0x60
    static let lowercaseX: UInt16 = 0x78
    static let uppercaseX: UInt16 = 0x58
    static let pipe: UInt16 = 0x7C
    static let tilde: UInt16 = 0x7E

    var isBlank: Bool { self == .space || self == .tab }
    var isWhitespace: Bool { isBlank || MarkdownLineParser.isLineBreak(self) || self == 0xA0 }
    var isDigit: Bool { (0x30...0x39).contains(self) }

    var isASCIIPunctuation: Bool {
        (0x21...0x2F).contains(self) || (0x3A...0x40).contains(self)
            || (0x5B...0x60).contains(self) || (0x7B...0x7E).contains(self)
    }

    /// Letters and digits of any script. Surrogates (emoji) count as symbols.
    var isWordCharacter: Bool {
        guard let scalar = Unicode.Scalar(self) else { return false }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }
}
