import Foundation

/// Converts Evernote's note format (ENML, a subset of XHTML) to Markdown.
struct ENMLConverter {
    struct Failure: LocalizedError {
        var errorDescription: String? { "The note content is not valid ENML." }
    }

    /// Markdown for each embedded file, keyed by the hash used in `<en-media>`.
    var media: [String: String] = [:]

    func convert(_ enml: String) throws -> String {
        var builder = Builder(media: media)
        builder.visitChildren(of: try Self.parse(enml), style: InlineStyle(), context: .init())
        return builder.finish()
    }

    static func parse(_ enml: String) throws -> ENMLElement {
        let source = replacingNamedEntities(in: enml.replacing(/<!DOCTYPE[^>]*>/, with: ""))
        if let root = ENMLElement.parse(source) { return root }
        // Damaged markup is repaired first. This can lose some spacing, but never text.
        let repaired = try? XMLDocument(xmlString: source, options: [.documentTidyXML, .nodeLoadExternalEntitiesNever])
        guard let root = repaired.flatMap({ ENMLElement.parse($0.xmlString) }) else { throw Failure() }
        return root
    }

    private static let namedEntities: [String: String] = [
        "nbsp": "\u{A0}", "iexcl": "¡", "iquest": "¿", "copy": "©", "reg": "®", "trade": "™", "deg": "°",
        "laquo": "«", "raquo": "»", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "ndash": "–",
        "mdash": "—", "hellip": "…", "bull": "•", "middot": "·", "euro": "€", "pound": "£", "times": "×",
        "aacute": "á", "eacute": "é", "iacute": "í", "oacute": "ó", "uacute": "ú", "ntilde": "ñ", "uuml": "ü",
        "Aacute": "Á", "Eacute": "É", "Iacute": "Í", "Oacute": "Ó", "Uacute": "Ú", "Ntilde": "Ñ", "Uuml": "Ü",
        "rarr": "→", "larr": "←", "ordf": "ª", "ordm": "º", "sect": "§", "para": "¶", "frac12": "½",
    ]

    /// XML only defines five entities; the HTML ones come from a DTD that is not loaded.
    private static func replacingNamedEntities(in source: String) -> String {
        source.replacing(/&([A-Za-z][A-Za-z0-9]*);/) { match in
            let name = String(match.1)
            if ["amp", "lt", "gt", "quot", "apos"].contains(name) { return String(match.0) }
            return namedEntities[name] ?? "&amp;\(name);"
        }
    }
}

extension ENMLConverter {
    private struct Context {
        var listLevel = -1
        var isOrdered = false
        var isPreformatted = false
        var isInsideCell = false
    }

    private struct Builder {
        let media: [String: String]
        private var output: [String] = []
        private var line = StyledLine()
        /// List marker waiting for the first text of its item.
        private var pendingMarker: String?
        private var pendingPrefix = ""
        private var counters: [Int] = []

        init(media: [String: String]) {
            self.media = media
        }

        mutating func finish(_ context: Context = Context()) -> String {
            closeLine(context)
            while output.first?.isEmpty == true { output.removeFirst() }
            while output.last?.isEmpty == true { output.removeLast() }
            return output.joined(separator: "\n")
        }

        mutating func visitChildren(of element: ENMLElement, style: InlineStyle, context: Context) {
            for child in element.children {
                switch child {
                case .element(let element): visit(element, style: style, context: context)
                case .text(let text): appendText(text, style: style, context: context)
                }
            }
        }

        private mutating func visit(_ element: ENMLElement, style inherited: InlineStyle, context: Context) {
            let name = element.name
            let css = CSSDeclarations(element.attributes["style"])
            var style = css.applied(to: inherited)
            var context = context

            switch name {
            case "br":
                endLine(context)
            case "hr":
                breakLine(context)
                pendingMarker = nil
                output.append("---")
            case "en-todo":
                let isChecked = element.attributes["checked"] == "true"
                insertTask(isChecked: isChecked, context: context)
            case "en-media":
                insertMedia(element, style: style, context: context)
            case "en-crypt":
                appendText("[Encrypted in Evernote]", style: style, context: context)

            case "b", "strong":
                style.isBold = true
                visitChildren(of: element, style: style, context: context)
            case "i", "em":
                style.isItalic = true
                visitChildren(of: element, style: style, context: context)
            case "u", "ins":
                style.isUnderlined = inherited.link == nil
                visitChildren(of: element, style: style, context: context)
            case "s", "strike", "del":
                style.isStruck = true
                visitChildren(of: element, style: style, context: context)
            case "code", "tt", "kbd", "samp":
                style.isCode = true
                visitChildren(of: element, style: style, context: context)
            case "a":
                if let link = element.attributes["href"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !link.isEmpty {
                    style.link = link
                    style.isUnderlined = false
                }
                visitChildren(of: element, style: style, context: context)

            case "h1", "h2", "h3", "h4", "h5", "h6":
                breakLine(context)
                pendingPrefix = String(repeating: "#", count: Int(name.dropFirst()) ?? 1) + " "
                style.isBold = false
                visitChildren(of: element, style: style, context: context)
                closeLine(context)
                pendingPrefix = ""
            case "blockquote":
                breakLine(context)
                pendingPrefix = "> "
                visitChildren(of: element, style: style, context: context)
                closeLine(context)
                pendingPrefix = ""
            case "pre":
                appendCodeBlock(element, context: context)
            case "table" where !context.isInsideCell:
                appendTable(element, context: context)

            case "ul", "ol":
                breakLine(context)
                pendingMarker = nil
                context.listLevel += 1
                context.isOrdered = name == "ol"
                counters.append(Int(element.attributes["start"] ?? "") ?? 1)
                visitChildren(of: element, style: style, context: context)
                closeLine(context)
                counters.removeLast()
            case "li":
                breakLine(context)
                pendingMarker = marker(css: css, context: context)
                visitChildren(of: element, style: style, context: context)
                closeLine(context)
                pendingMarker = nil

            case "p":
                breakLine(context)
                visitChildren(of: element, style: style, context: context)
                closeLine(context)
                if context.listLevel < 0, output.last?.isEmpty == false { output.append("") }
            case "div" where css.isCodeBlock:
                appendCodeBlock(element, context: context)
            case "div", "section", "article", "header", "footer", "tr", "dl", "dt", "dd", "center":
                breakLine(context)
                visitChildren(of: element, style: style, context: context)
                closeLine(context)
            default:
                visitChildren(of: element, style: style, context: context)
            }
        }

        // MARK: Lines

        private mutating func appendText(_ raw: String, style: InlineStyle, context: Context) {
            // Byte order marks pasted from other apps are invisible and break links.
            var text = raw.replacing("\r", with: "").replacing("\u{FEFF}", with: "")
            if context.isPreformatted {
                let parts = text.split(separator: "\n", omittingEmptySubsequences: false)
                for (index, part) in parts.enumerated() {
                    if index > 0 { endLine(context) }
                    line.append(String(part), style: style)
                }
                return
            }
            // Line breaks in the source are formatting only. Runs of plain spaces are kept, because
            // older notes use them as indentation.
            text = text.replacing(/[ \t]*\n[ \t\n]*/, with: " ")
            if line.runs.isEmpty, text.first == " ", raw.first?.isNewline == true || text.count == 1 {
                text = String(text.drop { $0 == " " })
            }
            line.append(text.replacing("\u{A0}", with: " "), style: style)
        }

        /// Ends the current line if it has any text, before a new block starts.
        private mutating func breakLine(_ context: Context) {
            if line.isBlank {
                line = StyledLine()
            } else {
                endLine(context)
            }
        }

        /// Ends the current line when its block closes. A checkbox without text is kept.
        private mutating func closeLine(_ context: Context) {
            if pendingMarker?.hasSuffix("] ") == true { endLine(context) } else { breakLine(context) }
        }

        /// Ends the current line even if it is empty.
        private mutating func endLine(_ context: Context) {
            if context.isInsideCell {
                line.append(" ", style: InlineStyle())
                return
            }
            defer { line = StyledLine() }
            if context.isPreformatted {
                output.append(line.text)
                return
            }

            let content = line.markdown()
            let indent = String(repeating: "\t", count: max(context.listLevel, 0))
            if let marker = pendingMarker {
                output.append(indent + marker + content.drop { $0 == " " })
                pendingMarker = nil
            } else if content.isEmpty {
                output.append("")
            } else if !pendingPrefix.isEmpty {
                output.append(pendingPrefix + content.drop { $0 == " " })
            } else {
                output.append(MarkdownText.escapingLineStart(indent + content))
            }
        }

        private mutating func marker(css: CSSDeclarations, context: Context) -> String {
            if let isChecked = css.isChecked { return isChecked ? "- [x] " : "- [ ] " }
            guard context.isOrdered, !counters.isEmpty else { return "- " }
            defer { counters[counters.count - 1] += 1 }
            return "\(counters[counters.count - 1]). "
        }

        private mutating func insertTask(isChecked: Bool, context: Context) {
            let box = isChecked ? "[x] " : "[ ] "
            guard !context.isInsideCell else {
                line.append(box, style: InlineStyle())
                return
            }
            breakLine(context)
            line = StyledLine()
            pendingMarker = "- " + box
        }

        // MARK: Blocks

        private mutating func insertMedia(_ element: ENMLElement, style: InlineStyle, context: Context) {
            let hash = element.attributes["hash"]?.lowercased() ?? ""
            guard let markdown = media[hash] else {
                appendText("[Missing attachment]", style: InlineStyle(), context: context)
                return
            }
            breakLine(context)
            pendingMarker = nil
            output.append(markdown)
        }

        private mutating func appendCodeBlock(_ element: ENMLElement, context: Context) {
            breakLine(context)
            pendingMarker = nil
            var inner = Builder(media: media)
            let codeContext = Context(isPreformatted: true)
            inner.visitChildren(of: element, style: InlineStyle(), context: codeContext)
            let code = inner.finish(codeContext)
            output += ["```"] + code.components(separatedBy: "\n") + ["```"]
        }

        private mutating func appendTable(_ table: ENMLElement, context: Context) {
            breakLine(context)
            pendingMarker = nil
            var rows: [[String]] = []
            for row in Self.descendants(of: table, named: ["tr"]) {
                let cells = row.childElements.filter { ["td", "th"].contains($0.name) }
                rows.append(cells.map { cell in
                    var inner = Builder(media: media)
                    inner.visitChildren(of: cell, style: InlineStyle(), context: Context(isInsideCell: true))
                    return inner.line.markdown()
                        .trimmingCharacters(in: .whitespaces)
                        .replacing(/[ ]{2,}/, with: " ")
                        .replacing("|", with: "\\|")
                })
            }
            let columnCount = rows.map(\.count).max() ?? 0
            guard columnCount > 0 else { return }

            let widths = (0..<columnCount).map { column in
                min(max(3, rows.map { $0.count > column ? $0[column].count : 0 }.max() ?? 3), 32)
            }
            func formatted(_ cells: [String]) -> String {
                let padded = (0..<columnCount).map { column in
                    let cell = column < cells.count ? cells[column] : ""
                    return cell + String(repeating: " ", count: max(0, widths[column] - cell.count))
                }
                return "| " + padded.joined(separator: " | ") + " |"
            }
            if output.last?.isEmpty == false { output.append("") }
            output.append(formatted(rows[0]))
            output.append("| " + widths.map { String(repeating: "-", count: $0) }.joined(separator: " | ") + " |")
            output += rows.dropFirst().map(formatted)
            output.append("")
        }

        private static func descendants(of element: ENMLElement, named names: Set<String>) -> [ENMLElement] {
            element.childElements.flatMap { child in
                names.contains(child.name) ? [child] : descendants(of: child, named: names)
            }
        }
    }
}

/// The few inline CSS properties that carry meaning in ENML.
private struct CSSDeclarations {
    private var values: [String: String] = [:]

    init(_ source: String?) {
        for declaration in (source ?? "").split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            values[name] = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    var isCodeBlock: Bool { values["--en-codeblock"] == "true" || values["-en-codeblock"] == "true" }

    var isChecked: Bool? { values["--en-checked"].map { $0 == "true" } }

    func applied(to inherited: InlineStyle) -> InlineStyle {
        var style = inherited
        if let weight = values["font-weight"] {
            style.isBold = ["bold", "bolder"].contains(weight) || (Int(weight) ?? 0) >= 600
        }
        if let fontStyle = values["font-style"] { style.isItalic = ["italic", "oblique"].contains(fontStyle) }
        if let decoration = values["text-decoration"] ?? values["text-decoration-line"] {
            if decoration.contains("line-through") { style.isStruck = true }
            if decoration.contains("underline"), style.link == nil { style.isUnderlined = true }
        }
        if values["--en-highlight"] != nil || values["-evernote-highlight"] == "true" { style.isHighlighted = true }
        return style
    }
}
