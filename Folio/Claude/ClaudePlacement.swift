import Foundation

/// Works out how an answer goes into a note.
struct ClaudePlacement: Equatable {
    /// What it replaces, counting from the start of the title in UTF-16 units.
    var range: Range<Int>
    var text: String

    /// Returns `nil` if the text it should replace is not in the note anymore.
    init?(_ answer: String, as destination: ClaudeDestination, about context: ClaudeContext, in document: [UInt16]) {
        let lines = MarkdownLineParser.parseDocument(document)
        let bodyStart = lines.count > 1 ? lines[1].range.lowerBound : document.count
        let bodyEnd = document.lastIndex { !$0.isBlank && $0 != 0x0A }.map { max($0 + 1, bodyStart) } ?? bodyStart
        let answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return nil }
        let selection = context.selection.flatMap { Self.find(Array(context.text.utf16), near: $0.location, in: document) }

        switch destination {
        case .replacement:
            guard context.selection != nil else {
                range = bodyStart..<document.count
                text = (lines.count > 1 ? "" : "\n") + answer
                return
            }
            guard let selection else { return nil }
            range = selection
            // The spaces around what was selected stay as they were.
            let kept = context.text
            let leading = kept.prefix { $0.isWhitespace }, trailing = kept.reversed().prefix { $0.isWhitespace }.reversed()
            let isInTitle = selection.upperBound < bodyStart || lines.count == 1
            text = String(leading) + (isInTitle ? MarkdownTextView.singleLine(answer) : answer) + String(trailing)
        case .below:
            let end = selection.map { Self.endOfBlock(at: $0.upperBound, lines: lines) } ?? bodyEnd
            if end <= bodyStart {
                range = bodyStart..<bodyStart
                text = (lines.count > 1 ? "" : "\n") + answer + (bodyEnd > bodyStart ? "\n\n" : "")
            } else {
                // At the end, the blank lines that were there are used up.
                range = end..<(end == bodyEnd ? document.count : end)
                text = "\n\n" + answer
            }
        case .top:
            range = bodyStart..<(bodyEnd == bodyStart ? document.count : bodyStart)
            text = (lines.count > 1 ? "" : "\n") + answer + (bodyEnd > bodyStart ? "\n\n" : "")
        }
    }

    /// The selected text, even if something before it was edited in the meantime.
    private static func find(_ text: [UInt16], near location: Int, in document: [UInt16]) -> Range<Int>? {
        let expected = location..<(location + text.count)
        if expected.upperBound <= document.count, document[expected].elementsEqual(text) { return expected }
        guard !text.isEmpty else { return nil }
        let matches = document.ranges(of: text)
        return matches.min { abs($0.lowerBound - location) < abs($1.lowerBound - location) }
    }

    /// Where the paragraph, list item, table or code block around a position ends.
    private static func endOfBlock(at position: Int, lines: [MarkdownLine]) -> Int {
        var index = lines.lastIndex { $0.range.lowerBound < position } ?? 0
        if lines[index].kind == .tableRow {
            while index + 1 < lines.count, lines[index + 1].kind == .tableRow { index += 1 }
        } else if lines[index].kind == .code {
            while index + 1 < lines.count, lines[index].kind == .code { index += 1 }
        }
        return lines[index].range.upperBound
    }
}
