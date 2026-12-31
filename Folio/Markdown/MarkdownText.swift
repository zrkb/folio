import Foundation

enum MarkdownText {
    /// Text of a line as the reader sees it, without syntax characters.
    static func visibleText(of line: MarkdownLine, in text: [UInt16]) -> String {
        switch line.kind {
        case .rule, .fence, .image:
            return ""
        case .code:
            return String(decoding: text[line.range], as: UTF16.self)
        case .tableRow:
            guard let row = MarkdownTable.row(line, in: text) else { return visibleText(in: line.content, of: text) }
            guard !row.isDelimiter(in: text) else { return "" }
            return (0..<row.cellCount).map { index in
                MarkdownTable.visibleText(of: visibleText(in: row.cell(index, in: text), of: text)).replacing("\n", with: " ")
            }.filter { !$0.isEmpty }.joined(separator: " · ")
        default:
            return visibleText(in: line.content, of: text)
        }
    }

    private static func visibleText(in range: Range<Int>, of text: [UInt16]) -> String {
        var hidden = Set<Int>()
        for span in MarkdownInlineParser(text).parse(range) {
            for marker in span.markers { hidden.formUnion(marker) }
        }
        return String(decoding: range.filter { !hidden.contains($0) }.map { text[$0] }, as: UTF16.self)
    }

    /// The whole text without Markdown syntax.
    static func plainText(_ markdown: String) -> String {
        let text = Array(markdown.utf16)
        return MarkdownLineParser.parse(text).map { visibleText(of: $0, in: text) }.joined(separator: "\n")
    }

    /// Adds the backslashes needed for a literal inline text to be shown exactly as written.
    static func escapingInline(_ literal: String) -> String {
        var units: [UInt16] = []
        let source = Array(literal.utf16)
        for (index, unit) in source.enumerated() {
            units.append(unit)
            if unit == .backslash, index + 1 < source.count, source[index + 1].isASCIIPunctuation {
                units.append(.backslash)
            }
        }

        // Escaping one marker can expose another, so repeat until nothing is read as formatting.
        while true {
            let formatted = MarkdownInlineParser(units).parse(0..<units.count).filter {
                switch $0.kind {
                case .autolink, .escape: false
                default: true
                }
            }
            guard let opener = formatted.map({ $0.markers.first ?? $0.content.prefix(1) }).min(by: { $0.lowerBound < $1.lowerBound })
            else { break }
            for index in opener.reversed() where units[index].isASCIIPunctuation {
                units.insert(.backslash, at: index)
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Escapes a paragraph that would otherwise turn into a heading, quote, code block, image or table.
    /// Lists and rules typed by hand are kept, since they mean the same thing in both formats.
    static func escapingLineStart(_ line: String) -> String {
        let units = Array(line.utf16)
        switch MarkdownLineParser.classify(units, 0..<units.count).kind {
        case .heading, .quote, .fence, .image, .tableRow:
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            return indent + "\\" + line.dropFirst(indent.count)
        default:
            return line
        }
    }
}

/// Values derived from a note's Markdown and stored next to it for fast lists.
struct NoteDigest: Equatable {
    private static let snippetLength = 220

    var snippet = ""
    var tags: [String] = []
    var openTaskCount = 0
    var doneTaskCount = 0
    var attachments: [String] = []
    var coverAttachment: String?

    init(body: String) {
        let text = Array(body.utf16)
        var seenTags = Set<String>()
        for line in MarkdownLineParser.parse(text) {
            switch line.kind {
            case .task(_, let isDone):
                if isDone { doneTaskCount += 1 } else { openTaskCount += 1 }
            case .image(_, let destination):
                if let name = AttachmentStore.name(fromMarkdownPath: destination) {
                    attachments.append(name)
                    coverAttachment = coverAttachment ?? name
                }
                continue
            case .rule, .fence:
                continue
            default:
                break
            }

            if line.kind != .code {
                for span in MarkdownInlineParser(text).parse(line.content) {
                    switch span.kind {
                    case .tag(let name) where seenTags.insert(name.lowercased()).inserted:
                        tags.append(name)
                    case .link(let destination):
                        if let name = AttachmentStore.name(fromMarkdownPath: destination) { attachments.append(name) }
                    default:
                        break
                    }
                }
            }
            if snippet.count < Self.snippetLength {
                let visible = MarkdownText.visibleText(of: line, in: text).trimmingCharacters(in: .whitespaces)
                if !visible.isEmpty { snippet += (snippet.isEmpty ? "" : " ") + visible }
            }
        }
        snippet = String(snippet.prefix(Self.snippetLength))
    }
}
