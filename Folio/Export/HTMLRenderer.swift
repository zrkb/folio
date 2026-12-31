import Foundation

/// Turns Markdown into HTML.
struct HTMLRenderer {
    /// Address of an attachment in the result, or `nil` to leave it out.
    var attachmentSource: (_ name: String) -> String? = { _ in nil }

    /// A complete page, with its own styles.
    func page(_ notes: [(title: String, body: String)]) -> String {
        let title = notes.count == 1 ? notes[0].title : "\(notes.count) notes"
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(Self.escaped(title.isEmpty ? "Untitled" : title))</title>
        <style>\(Self.styles)</style>
        </head>
        <body>
        \(notes.map(article).joined(separator: "\n"))
        </body>
        </html>

        """
    }

    private func article(title: String, body: String) -> String {
        "<article>\n\(title.isEmpty ? "" : "<h1 class=\"title\">\(Self.escaped(title))</h1>\n")\(fragment(body))\n</article>"
    }

    func fragment(_ markdown: String) -> String {
        MarkdownBlock.parse(markdown).map(html).joined(separator: "\n")
    }

    func html(_ block: MarkdownBlock) -> String {
        switch block {
        case .heading(let level, let runs): "<h\(level)>\(html(runs))</h\(level)>"
        case .paragraph(let lines): "<p>\(lines.map(html).joined(separator: "<br>\n"))</p>"
        case .quote(let lines): "<blockquote><p>\(lines.map(html).joined(separator: "<br>\n"))</p></blockquote>"
        case .list(let items): list(items[...])
        case .code(let language, let text):
            "<pre><code\(language.isEmpty ? "" : " class=\"language-\(Self.escaped(language))\"")>\(Self.escaped(text))</code></pre>"
        case .image(let alt, let destination):
            source(for: destination).map { "<p><img src=\"\(Self.escaped($0))\" alt=\"\(Self.escaped(alt))\"></p>" } ?? ""
        case .table(let alignments, let header, let rows): table(alignments, header, rows)
        case .rule: "<hr>"
        }
    }

    private func list(_ items: ArraySlice<MarkdownBlock.ListItem>) -> String {
        guard let first = items.first else { return "" }
        var html = ""
        var index = items.startIndex
        var openTag: String?
        while index < items.endIndex {
            let item = items[index]
            let tag = item.marker.listTag
            if tag != openTag {
                if let openTag { html += "</\(openTag)>\n" }
                if case .number(let number) = item.marker, number != 1 { html += "<ol start=\"\(number)\">\n" } else { html += "<\(tag)>\n" }
                openTag = tag
            }
            // Deeper items that follow belong to this one.
            let end = items[(index + 1)...].firstIndex { $0.level <= max(item.level, first.level) } ?? items.endIndex
            let nested = items[(index + 1)..<end]
            var content = self.html(item.runs)
            if case .task(let isDone) = item.marker {
                content = "<input type=\"checkbox\" disabled\(isDone ? " checked" : "")> " + content
                html += "<li class=\"task\">"
            } else {
                html += "<li>"
            }
            html += content + (nested.isEmpty ? "" : "\n" + list(nested)) + "</li>\n"
            index = end
        }
        return html + "</\(openTag ?? "ul")>"
    }

    private func table(_ alignments: [MarkdownTable.Alignment], _ header: [[InlineRun]], _ rows: [[[InlineRun]]]) -> String {
        func row(_ cells: [[InlineRun]], _ tag: String) -> String {
            "<tr>" + zip(cells, alignments).map { cell, alignment in
                "<\(tag)\(alignment == .natural ? "" : " style=\"text-align: \(alignment.rawValue)\"")>\(html(cell))</\(tag)>"
            }.joined() + "</tr>"
        }
        return """
            <table>
            <thead>\(row(header, "th"))</thead>
            <tbody>
            \(rows.map { row($0, "td") }.joined(separator: "\n"))
            </tbody>
            </table>
            """
    }

    func html(_ runs: [InlineRun]) -> String {
        runs.map { run in
            var html = Self.escaped(run.text).replacing("\n", with: "<br>")
            for (style, tag) in Self.tags where run.style.contains(style) { html = "<\(tag)>\(html)</\(tag)>" }
            if run.style.contains(.tag) { html = "<span class=\"tag\">\(html)</span>" }
            if let destination = run.link.flatMap(source) { html = "<a href=\"\(Self.escaped(destination))\">\(html)</a>" }
            return html
        }.joined()
    }

    private static let tags: [(InlineRun.Style, String)] = [
        (.code, "code"), (.highlight, "mark"), (.underline, "u"), (.strikethrough, "s"), (.italic, "em"), (.bold, "strong"),
    ]

    /// Attachments are looked up. Other addresses are kept only if following them cannot run code.
    private func source(for destination: String) -> String? {
        if let name = AttachmentStore.name(fromMarkdownPath: destination) { return attachmentSource(name) }
        let scheme = URL(string: destination)?.scheme?.lowercased()
        return scheme == nil || ["javascript", "data", "vbscript"].contains(scheme) ? nil : destination
    }

    static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    private static let styles = """
        :root { color-scheme: light dark; --text: #212121; --muted: #696564; --line: #dad9d8; --block: #f3f2f1; --link: #4d64ff; --mark: #fbef9c; }
        @media (prefers-color-scheme: dark) { :root { --text: #f3f2f1; --muted: #b3b2b1; --line: #41403f; --block: #262626; --link: #7c8eff; --mark: #6a5d1c; } body { background: #141414; } }
        body { font: 16px/1.55 -apple-system, system-ui, "Segoe UI", sans-serif; color: var(--text); max-width: 760px; margin: 48px auto; padding: 0 24px; overflow-wrap: break-word; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.4em 0 0.4em; } h1.title { font-size: 1.9em; margin-top: 0; } h1 { font-size: 1.5em; } h2 { font-size: 1.25em; } h3 { font-size: 1.125em; } h4, h5, h6 { font-size: 1em; }
        p, ul, ol, pre, table, blockquote { margin: 0 0 0.9em; } ul, ol { padding-left: 1.6em; } li > ul, li > ol { margin: 0; }
        li.task { list-style: none; margin-left: -1.4em; } a { color: var(--link); } img { max-width: 100%; border-radius: 6px; } mark { background: var(--mark); color: inherit; }
        code { font: 0.88em ui-monospace, SFMono-Regular, Menlo, monospace; background: var(--block); padding: 0.1em 0.3em; border-radius: 4px; }
        pre { background: var(--block); padding: 14px; border-radius: 8px; overflow-x: auto; } pre code { padding: 0; background: none; }
        blockquote { border-left: 3px solid var(--muted); padding-left: 14px; margin-left: 0; color: var(--muted); } hr { border: 0; border-top: 1px solid var(--line); margin: 1.6em 0; }
        table { border-collapse: collapse; } th, td { border: 1px solid var(--line); padding: 6px 12px; text-align: left; vertical-align: top; } th { background: var(--block); }
        article + article { border-top: 1px solid var(--line); margin-top: 3em; padding-top: 3em; } @media print { article + article { break-before: page; border: 0; } }
        .tag { background: var(--block); color: var(--muted); border-radius: 1em; padding: 0.1em 0.5em; }
        """
}

private extension MarkdownBlock.ListMarker {
    var listTag: String {
        if case .number = self { "ol" } else { "ul" }
    }
}
