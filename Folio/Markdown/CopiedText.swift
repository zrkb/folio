import AppKit

/// What the pasteboard gets when part of a note is copied: the text as it looks, not as it is written.
struct CopiedText: Equatable {
    /// The selection as it is stored. Pasting it in Folio keeps the formatting.
    let markdown: String
    let plain: String
    /// Code as it was before its shell prompts were left out of `plain`, for pasting it in code of Folio. Only if it had any.
    let codeWithPrompts: String?
    /// Only if there is formatting worth keeping, so plain text takes the look of wherever it is pasted.
    let html: String?

    init(_ selection: Range<Int>, of lines: ArraySlice<MarkdownLine>, in text: [UInt16]) {
        let builder = MarkdownBlockBuilder(text: text, selection: selection)
        markdown = String(decoding: text[selection], as: UTF16.self)

        let plain = lines.count == 1 ? lines.first.map { Self.visibleText(of: $0, builder) } ?? "" : Self.plainText(of: lines, builder)
        let runs = lines.filter { $0.kind != .code }.flatMap { builder.runs(in: $0) }
        let hasStyles = runs.contains { !$0.style.subtracting(.tag).isEmpty || $0.link?.hasPrefix(AttachmentStore.pathPrefix) == false }
        let hasBlocks = lines.count > 1 && lines.contains {
            switch $0.kind {
            case .heading, .bullet, .task, .ordered, .quote, .tableRow: true
            default: false
            }
        }
        let isOnlyCode = lines.allSatisfy { $0.kind == .code || $0.kind == .fence } || runs.count == 1 && runs[0].style == .code
        let command = isOnlyCode ? Self.withoutPrompts(plain) : plain
        // Symbols selected on their own have no visible text, but the user did select something.
        self.plain = plain.isEmpty ? markdown : command
        codeWithPrompts = command == plain ? nil : plain

        if plain.isEmpty || isOnlyCode || !(hasStyles || hasBlocks) {
            html = nil
        } else if lines.count == 1 {
            html = HTMLRenderer().html(runs)
        } else {
            html = builder.build(lines).map(HTMLRenderer().html).joined(separator: "\n")
        }
    }

    /// A whole text instead of part of a note.
    init(markdown: String) {
        let units = Array(markdown.utf16)
        self.init(0..<units.count, of: MarkdownLineParser.parse(units)[...], in: units)
    }

    /// Code goes to a terminal, where the `$ ` that some commands are written with is an error.
    private static func withoutPrompts(_ code: String) -> String {
        code.replacing(/^\$ +(?=\S)/.anchorsMatchLineEndings(), with: "")
    }

    private static func plainText(of lines: ArraySlice<MarkdownLine>, _ builder: MarkdownBlockBuilder) -> String {
        var result: [String] = []
        for (index, line) in zip(lines.indices, lines) {
            switch line.kind {
            case .fence, .rule, .image: continue
            case .tableRow where builder.isTableDelimiter(line, at: index, in: lines): continue
            default: result.append(marker(of: line, builder) + visibleText(of: line, builder))
            }
        }
        return result.joined(separator: "\n")
    }

    /// Lists keep a marker, because without it several items would read as loose lines.
    private static func marker(of line: MarkdownLine, _ builder: MarkdownBlockBuilder) -> String {
        guard let selection = builder.selection, selection.lowerBound <= line.content.lowerBound,
              selection.upperBound > line.markerStart else { return "" }
        func indent(_ level: Int) -> String { String(repeating: "\t", count: level) }
        return switch line.kind {
        case .bullet(let level): indent(level) + "- "
        case .task(let level, let isDone): indent(level) + (isDone ? "☑ " : "☐ ")
        case .ordered(let level, let number): indent(level) + "\(number). "
        default: ""
        }
    }

    private static func visibleText(of line: MarkdownLine, _ builder: MarkdownBlockBuilder) -> String {
        guard line.kind == .tableRow else { return builder.runs(in: line).map(\.text).joined() }
        // Tabs separate cells, so spreadsheets understand it.
        return builder.cells(of: line).map { cell in
            cell.map(\.text).joined().replacing("\n", with: " ")
        }.joined(separator: "\t")
    }

    private func representations(asMarkdown: Bool) -> [(type: NSPasteboard.PasteboardType, text: String)] {
        guard !asMarkdown else { return [(.folioMarkdown, markdown), (.string, markdown)] }
        var result: [(type: NSPasteboard.PasteboardType, text: String)] = [(.folioMarkdown, markdown), (.string, plain)]
        if let codeWithPrompts { result.append((.folioCode, codeWithPrompts)) }
        if let html { result.append((.html, "<meta charset=\"utf-8\">" + html)) }
        return result
    }

    func write(to pasteboard: NSPasteboard, asMarkdown: Bool) {
        let item = NSPasteboardItem()
        for (type, text) in representations(asMarkdown: asMarkdown) { item.setString(text, forType: type) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    func itemProvider(asMarkdown: Bool) -> NSItemProvider {
        let provider = NSItemProvider()
        for (type, text) in representations(asMarkdown: asMarkdown) {
            provider.registerDataRepresentation(forTypeIdentifier: type.rawValue, visibility: .all) { completion in
                completion(Data(text.utf8), nil)
                return nil
            }
        }
        return provider
    }
}

extension NSPasteboard.PasteboardType {
    static let folioMarkdown = NSPasteboard.PasteboardType("la.felixaya.folio.markdown")
    static let folioCode = NSPasteboard.PasteboardType("la.felixaya.folio.code")
}

/// What ⌘C puts on the pasteboard.
enum CopyFormat: String, CaseIterable, Identifiable {
    static let key = "copyFormat"

    case clean
    case markdown

    var id: String { rawValue }

    var label: String {
        switch self {
        case .clean: "Text as you see it"
        case .markdown: "Markdown"
        }
    }

    static var current: CopyFormat { UserDefaults.standard.string(forKey: key).flatMap(CopyFormat.init) ?? .clean }
}
