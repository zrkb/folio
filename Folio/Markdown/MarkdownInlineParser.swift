import Foundation

struct MarkdownInlineSpan: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case bold
        case italic
        case strikethrough
        case highlight
        case underline
        case code
        case link(destination: String)
        /// A bare URL or email address.
        case autolink(destination: String)
        case tag(name: String)
        /// A backslash that makes the next character literal.
        case escape
    }

    var kind: Kind
    var content: Range<Int>
    /// Syntax characters that the editor hides.
    var markers: [Range<Int>]
}

/// Finds inline formatting inside one line. Links, code and URLs are resolved first, so symbols inside
/// them are never read as emphasis.
struct MarkdownInlineParser {
    struct Link {
        var content: Range<Int>
        var destination: String
        var end: Int
    }

    private let text: [UInt16]

    init(_ text: [UInt16]) {
        self.text = text
    }

    func parse(_ range: Range<Int>) -> [MarkdownInlineSpan] {
        parse(range, allowsLinks: true)
    }

    private func parse(_ range: Range<Int>, allowsLinks: Bool) -> [MarkdownInlineSpan] {
        var spans: [MarkdownInlineSpan] = []
        var opaque = Set<Int>()
        let emails = allowsLinks ? emailRanges(in: range) : [:]
        var index = range.lowerBound

        while index < range.upperBound {
            let unit = text[index]
            let previous = index > range.lowerBound ? text[index - 1] : nil
            let isAtWordStart = previous.map { !$0.isWordCharacter } ?? true
            var end = index + 1

            if unit == .backslash, index + 1 < range.upperBound, text[index + 1].isASCIIPunctuation {
                end = index + 2
                spans.append(.init(kind: .escape, content: (index + 1)..<end, markers: [index..<(index + 1)]))
                opaque.formUnion(index..<end)
            } else if unit == .backtick {
                let length = runLength(at: index, limit: range.upperBound)
                end = index + length
                if let closing = closingBackticks(from: end, length: length, limit: range.upperBound) {
                    spans.append(.init(
                        kind: .code, content: end..<closing, markers: [index..<end, closing..<(closing + length)]))
                    end = closing + length
                }
                opaque.formUnion(index..<end)
            } else if unit == .openBracket, allowsLinks,
                      let link = link(at: index, limit: range.upperBound, isImage: false) {
                end = link.end
                spans.append(.init(
                    kind: .link(destination: link.destination), content: link.content,
                    markers: [index..<link.content.lowerBound, link.content.upperBound..<end]))
                spans += parse(link.content, allowsLinks: false)
                opaque.formUnion(index..<end)
            } else if unit == .lessThan, let underline = underline(at: index, limit: range.upperBound) {
                end = underline.markers[1].upperBound
                spans.append(underline)
                spans += parse(underline.content, allowsLinks: allowsLinks)
                opaque.formUnion(index..<end)
            } else if let email = emails[index] {
                end = email.upperBound
                spans.append(.init(kind: .autolink(destination: "mailto:" + string(email)), content: email, markers: []))
                opaque.formUnion(email)
            } else if allowsLinks, isAtWordStart, let url = urlRange(at: index, limit: range.upperBound) {
                end = url.upperBound
                spans.append(.init(kind: .autolink(destination: string(url)), content: url, markers: []))
                opaque.formUnion(url)
            } else if unit == .hash, previous.map(\.isWhitespace) ?? true, let tag = tagRange(at: index, limit: range.upperBound) {
                end = tag.upperBound
                spans.append(.init(kind: .tag(name: string((index + 1)..<end)), content: tag, markers: []))
                opaque.formUnion(tag)
            }
            index = end
        }

        spans += emphasis(in: range, opaque: opaque)
        return spans
    }

    // MARK: Emphasis

    private func emphasis(in range: Range<Int>, opaque: Set<Int>) -> [MarkdownInlineSpan] {
        var spans: [MarkdownInlineSpan] = []
        var index = range.lowerBound
        while index < range.upperBound {
            guard !opaque.contains(index), let kinds = delimiterKinds(at: index, in: range, opaque: opaque) else {
                index += 1
                continue
            }
            let length = kinds.length
            guard canOpen(at: index, length: length, in: range),
                  let closing = closingDelimiter(from: index + length, length: length, in: range, opaque: opaque) else {
                index += delimiterRun(at: index, in: range, opaque: opaque)
                continue
            }
            let content = (index + length)..<closing
            let markers = [index..<(index + length), closing..<(closing + length)]
            spans += kinds.kinds.map { MarkdownInlineSpan(kind: $0, content: content, markers: markers) }
            spans += emphasis(in: content, opaque: opaque)
            index = closing + length
        }
        return spans
    }

    private func delimiterKinds(
        at index: Int, in range: Range<Int>, opaque: Set<Int>
    ) -> (kinds: [MarkdownInlineSpan.Kind], length: Int)? {
        let run = delimiterRun(at: index, in: range, opaque: opaque)
        switch (text[index], run) {
        case (.asterisk, 1), (.underscore, 1): return ([.italic], 1)
        case (.asterisk, 2): return ([.bold], 2)
        case (.asterisk, 3): return ([.bold, .italic], 3)
        case (.tilde, 2): return ([.strikethrough], 2)
        case (.equals, 2): return ([.highlight], 2)
        default: return nil
        }
    }

    private func delimiterRun(at index: Int, in range: Range<Int>, opaque: Set<Int>) -> Int {
        var end = index + 1
        while end < range.upperBound, text[end] == text[index], !opaque.contains(end) { end += 1 }
        return end - index
    }

    private func canOpen(at index: Int, length: Int, in range: Range<Int>) -> Bool {
        let next = index + length
        guard next < range.upperBound, !text[next].isWhitespace else { return false }
        return length == 2 || index == range.lowerBound || !text[index - 1].isWordCharacter
    }

    private func closingDelimiter(from start: Int, length: Int, in range: Range<Int>, opaque: Set<Int>) -> Int? {
        let delimiter = text[start - 1]
        var index = start
        while index < range.upperBound {
            guard text[index] == delimiter, !opaque.contains(index) else {
                index += 1
                continue
            }
            let run = delimiterRun(at: index, in: range, opaque: opaque)
            let end = index + run
            // `**bold *italic***` ends with a run of three that closes both spans.
            let isUsableRun = run == length || (delimiter == .asterisk && run == 3)
            if isUsableRun, index > start, !text[index - 1].isWhitespace,
               length == 2 || end == range.upperBound || !text[end].isWordCharacter {
                return end - length
            }
            index = end
        }
        return nil
    }

    // MARK: Links, URLs, code and tags

    /// Parses `[text](destination)` whose opening bracket is at `index`.
    func link(at index: Int, limit: Int, isImage: Bool) -> Link? {
        guard index < limit, text[index] == .openBracket else { return nil }
        var depth = 0
        var cursor = index
        while cursor < limit {
            switch text[cursor] {
            case .backslash: cursor += 1
            case .openBracket: depth += 1
            case .closeBracket: depth -= 1
            default: break
            }
            if depth == 0 { break }
            cursor += 1
        }
        guard cursor + 1 < limit, text[cursor + 1] == .openParenthesis else { return nil }
        let content = (index + 1)..<cursor
        guard isImage || !content.isEmpty else { return nil }

        let start = cursor + 2
        depth = 1
        cursor = start
        while cursor < limit {
            if text[cursor].isWhitespace { return nil }
            if text[cursor] == .openParenthesis { depth += 1 }
            if text[cursor] == .closeParenthesis { depth -= 1 }
            if depth == 0 { break }
            cursor += 1
        }
        guard cursor < limit, cursor > start else { return nil }
        return Link(content: content, destination: string(start..<cursor), end: cursor + 1)
    }

    private func underline(at index: Int, limit: Int) -> MarkdownInlineSpan? {
        let opening = Array("<u>".utf16), closing = Array("</u>".utf16)
        guard matches(opening, at: index, limit: limit) else { return nil }
        let start = index + opening.count
        var cursor = start
        while cursor < limit {
            if text[cursor] == .lessThan, matches(closing, at: cursor, limit: limit) {
                guard cursor > start else { return nil }
                return .init(
                    kind: .underline, content: start..<cursor,
                    markers: [index..<start, cursor..<(cursor + closing.count)])
            }
            cursor += 1
        }
        return nil
    }

    private static let urlPrefixes = ["https://", "http://", "mailto:"].map { Array($0.utf16) }

    private func urlRange(at index: Int, limit: Int) -> Range<Int>? {
        guard let prefix = Self.urlPrefixes.first(where: { matches($0, at: index, limit: limit) }) else { return nil }
        var end = index + prefix.count
        while end < limit, !text[end].isWhitespace, ![.lessThan, .greaterThan, 0x22].contains(text[end]) { end += 1 }

        // Punctuation at the end belongs to the sentence, not to the address.
        while end > index + prefix.count {
            let last = text[end - 1]
            if last == .closeParenthesis {
                let address = text[index..<end]
                guard address.count(where: { $0 == .closeParenthesis }) > address.count(where: { $0 == .openParenthesis })
                else { break }
            } else if !Array(".,;:!?*_~='`]".utf16).contains(last) {
                break
            }
            end -= 1
        }
        return end > index + prefix.count ? index..<end : nil
    }

    private static let emailExpression = try! NSRegularExpression(
        pattern: #"(?<![\w.+-])[A-Za-z0-9][A-Za-z0-9._%+-]*@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(?![\w-])"#)

    private func emailRanges(in range: Range<Int>) -> [Int: Range<Int>] {
        guard text[range].contains(.at) else { return [:] }
        let line = string(range)
        let matches = Self.emailExpression.matches(in: line, range: NSRange(location: 0, length: line.utf16.count))
        return Dictionary(uniqueKeysWithValues: matches.map {
            let start = range.lowerBound + $0.range.location
            return (start, start..<(start + $0.range.length))
        })
    }

    private func tagRange(at index: Int, limit: Int) -> Range<Int>? {
        guard index + 1 < limit, let first = Unicode.Scalar(text[index + 1]), first.properties.isAlphabetic else { return nil }
        var end = index + 1
        while end < limit, text[end].isWordCharacter || [.underscore, .dash, .slash].contains(text[end]) { end += 1 }
        while text[end - 1] == .slash || text[end - 1] == .dash { end -= 1 }
        return index..<end
    }

    private func closingBackticks(from start: Int, length: Int, limit: Int) -> Int? {
        var index = start
        while index < limit {
            guard text[index] == .backtick else {
                index += 1
                continue
            }
            let run = runLength(at: index, limit: limit)
            if run == length, index > start { return index }
            index += run
        }
        return nil
    }

    private func runLength(at index: Int, limit: Int) -> Int {
        var end = index
        while end < limit, text[end] == text[index] { end += 1 }
        return end - index
    }

    private func matches(_ pattern: [UInt16], at index: Int, limit: Int) -> Bool {
        index + pattern.count <= limit && text[index..<(index + pattern.count)].elementsEqual(pattern)
    }

    private func string(_ range: Range<Int>) -> String {
        String(decoding: text[range], as: UTF16.self)
    }
}
