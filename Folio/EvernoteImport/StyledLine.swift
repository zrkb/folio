import Foundation

struct InlineStyle: Hashable {
    var isBold = false
    var isItalic = false
    var isStruck = false
    var isUnderlined = false
    var isHighlighted = false
    var isCode = false
    var link: String?
}

struct StyledRun: Equatable {
    var text: String
    var style: InlineStyle
}

/// Turns styled text into one line of inline Markdown.
struct StyledLine {
    var runs: [StyledRun] = []

    var text: String { runs.map(\.text).joined() }
    var isBlank: Bool { runs.allSatisfy { $0.text.allSatisfy(\.isWhitespace) } }

    mutating func append(_ text: String, style: InlineStyle) {
        guard !text.isEmpty else { return }
        if runs.last?.style == style {
            runs[runs.count - 1].text += text
        } else {
            runs.append(StyledRun(text: text, style: style))
        }
    }

    /// Markdown whose visible text is guaranteed to equal `text`. If some mix of styles cannot be written
    /// safely (for example italics in the middle of a word), styles are dropped before any character is.
    func markdown() -> String {
        let trimmed = trimmingTrailingWhitespace()
        let expected = trimmed.text
        let linksOnly = StyledLine(runs: trimmed.runs.map {
            StyledRun(text: $0.text, style: InlineStyle(link: $0.style.link))
        })
        for candidate in [Self.serializeLinks(trimmed.runs), Self.serializeLinks(linksOnly.runs)]
        where Self.visibleText(candidate) == expected {
            return candidate
        }
        return MarkdownText.escapingInline(expected)
    }

    private func trimmingTrailingWhitespace() -> StyledLine {
        var line = self
        while let last = line.runs.last {
            let text = String(last.text.reversed().drop { $0.isWhitespace }.reversed())
            if text.isEmpty {
                line.runs.removeLast()
            } else {
                line.runs[line.runs.count - 1].text = text
                break
            }
        }
        return line
    }

    private static func visibleText(_ markdown: String) -> String {
        let units = Array(markdown.utf16)
        let line = MarkdownLine(
            kind: .paragraph, range: 0..<units.count, prefix: 0..<0, markerStart: 0)
        return MarkdownText.visibleText(of: line, in: units)
    }

    private static func serializeLinks(_ runs: [StyledRun]) -> String {
        grouped(runs, by: \.link).map { link, group in
            guard let link else { return serialize(group, styles: wrappers[...]) }
            let label = group.map(\.text).joined()
            if label == link || "mailto:" + label == link || label + "/" == link, isAutolink(label) { return label }
            return wrap(serialize(group, styles: wrappers[...]), opening: "[", closing: "](\(encoded(link)))")
        }.joined()
    }

    private typealias Wrapper = (style: KeyPath<InlineStyle, Bool> & Sendable, opening: String, closing: String)

    /// Outermost first.
    private static let wrappers: [Wrapper] = [
        (\.isBold, "**", "**"),
        (\.isItalic, "_", "_"),
        (\.isStruck, "~~", "~~"),
        (\.isHighlighted, "==", "=="),
        (\.isUnderlined, "<u>", "</u>"),
    ]

    private static func serialize(_ runs: [StyledRun], styles: ArraySlice<Wrapper>) -> String {
        guard let wrapper = styles.first else {
            return grouped(runs, by: \.isCode).map { isCode, group in
                let text = group.map(\.text).joined()
                guard isCode else { return MarkdownText.escapingInline(text) }
                let fence = text.contains("`") ? "``" : "`"
                return wrap(text, opening: fence, closing: fence)
            }.joined()
        }
        return grouped(runs, by: wrapper.style).map { isStyled, group in
            let inner = serialize(group, styles: styles.dropFirst())
            return isStyled ? wrap(inner, opening: wrapper.opening, closing: wrapper.closing) : inner
        }.joined()
    }

    /// Keeps surrounding spaces outside the markers, where Markdown requires them.
    private static func wrap(_ text: String, opening: String, closing: String) -> String {
        let leading = text.prefix { $0.isWhitespace }
        guard leading.count < text.count else { return text }
        let trailing = String(text.reversed().prefix { $0.isWhitespace }.reversed())
        let core = text.dropFirst(leading.count).dropLast(trailing.count)
        return leading + opening + core + closing + trailing
    }

    private static func grouped<Key: Equatable>(
        _ runs: [StyledRun], by key: KeyPath<InlineStyle, Key>
    ) -> [(Key, [StyledRun])] {
        var groups: [(Key, [StyledRun])] = []
        for run in runs {
            let value = run.style[keyPath: key]
            if groups.last?.0 == value {
                groups[groups.count - 1].1.append(run)
            } else {
                groups.append((value, [run]))
            }
        }
        return groups
    }

    private static func isAutolink(_ text: String) -> Bool {
        let units = Array(text.utf16)
        let spans = MarkdownInlineParser(units).parse(0..<units.count)
        guard spans.count == 1, case .autolink = spans[0].kind else { return false }
        return spans[0].content == 0..<units.count
    }

    private static func encoded(_ link: String) -> String {
        var result = ""
        for character in link {
            switch character {
            case "(": result += "%28"
            case ")": result += "%29"
            case _ where character.isWhitespace: result += "%20"
            default: result.append(character)
            }
        }
        return result
    }
}
