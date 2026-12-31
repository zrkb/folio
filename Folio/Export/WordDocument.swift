import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns notes into a Word document (.docx). The system can write one too, but without tables, lists or images.
struct WordDocument {
    /// Sizes are in points.
    struct Page {
        var size = CGSize(width: 612, height: 792)
        var margin: CGFloat = 72

        var textWidth: CGFloat { size.width - margin * 2 }
    }

    struct Fonts {
        var text = "Helvetica Neue"
        var heading = "Helvetica Neue"
        var code = "Menlo"
    }

    private struct Relationship {
        let id: String
        let type: String
        let target: String
        var isExternal = false
    }

    private static let relationshipTypes = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    private static let namespaces = """
        xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
        xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"
        """
    private static let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    /// Word measures text in twentieths of a point, and drawings in their own unit.
    private static let twips: CGFloat = 20
    private static let drawingUnits: CGFloat = 12_700
    private static let bulletList = 1

    let attachments: AttachmentStore
    var page = Page()
    var fonts = Fonts()

    private var body = ""
    private var relationships: [Relationship] = []
    private var media: [(name: String, data: Data)] = []
    private var imageIDs: [String: (id: String, size: CGSize)] = [:]
    /// First number and level of every numbered list.
    private var numberedLists: [(start: Int, level: Int)] = []

    init(attachments: AttachmentStore, page: Page = Page(), fonts: Fonts = Fonts()) {
        self.attachments = attachments
        self.page = page
        self.fonts = fonts
        relationships = [
            Relationship(id: "styles", type: "styles", target: "styles.xml"),
            Relationship(id: "numbering", type: "numbering", target: "numbering.xml"),
        ]
    }

    /// Adds a note. Every note after the first one starts on a new page.
    mutating func append(title: String, markdown: String) {
        if !body.isEmpty { body += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" }
        if !title.isEmpty { body += paragraph("Title", Self.run(InlineRun(text: title))) }
        for block in MarkdownBlock.parse(markdown) { append(block) }
    }

    // MARK: Blocks

    private mutating func append(_ block: MarkdownBlock) {
        switch block {
        case .heading(let level, let runs):
            body += paragraph("Heading\(min(max(level, 1), 6))", xml(runs))
        case .paragraph(let lines):
            body += paragraph(nil, xml(lines))
        case .quote(let lines):
            body += paragraph("Quote", xml(lines))
        case .list(let items):
            append(items)
        case .code(_, let text):
            body += paragraph("Code", Self.run(InlineRun(text: text)))
        case .image(let alt, let destination):
            body += paragraph(nil, image(alt: alt, destination: destination) ?? Self.run(InlineRun(text: alt, style: .italic)))
        case .table(let alignments, let header, let rows):
            append(alignments, header, rows)
        case .rule:
            body += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"DAD9D8\"/></w:pBdr></w:pPr></w:p>"
        }
    }

    private func paragraph(_ style: String?, _ content: String, properties: String = "") -> String {
        let all = (style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "") + properties
        return "<w:p>\(all.isEmpty ? "" : "<w:pPr>\(all)</w:pPr>")\(content)</w:p>"
    }

    private mutating func append(_ items: [MarkdownBlock.ListItem]) {
        // Numbered list that is open at every level.
        var open: [Int: Int] = [:]
        for item in items {
            let level = min(item.level, 8)
            open = open.filter { $0.key <= level }
            var content = xml(item.runs)
            let list: Int?
            switch item.marker {
            case .bullet:
                open[level] = nil
                list = Self.bulletList
            case .number(let number):
                if open[level] == nil {
                    numberedLists.append((number, level))
                    open[level] = Self.bulletList + numberedLists.count
                }
                list = open[level]
            case .task(let isDone):
                open[level] = nil
                list = nil
                content = Self.run(InlineRun(text: isDone ? "☑\t" : "☐\t")) + content
            }
            let indent = (level + 1) * 400
            body += paragraph(
                "ListParagraph", content,
                properties: list.map { "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\($0)\"/></w:numPr>" }
                    ?? "<w:tabs><w:tab w:val=\"left\" w:pos=\"\(indent)\"/></w:tabs><w:ind w:left=\"\(indent)\" w:hanging=\"400\"/>")
        }
    }

    private mutating func append(
        _ alignments: [MarkdownTable.Alignment], _ header: [[InlineRun]], _ rows: [[[InlineRun]]]
    ) {
        let lengths = alignments.indices.map { column in
            ([header] + rows).map { row in
                row[column].map(\.text).joined().split(separator: "\n").map(\.count).max() ?? 0
            }.max() ?? 0
        }
        let widths = TableLayout.widths(
            natural: lengths.map { CGFloat($0) * 6 + 20 }, minimum: lengths.map { min(CGFloat($0) * 6 + 20, 60) },
            available: page.textWidth
        ).map { Int($0 * Self.twips) }
        let borders = ["top", "left", "bottom", "right", "insideH", "insideV"]
            .map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"/>" }.joined()
        let margins = [("top", 60), ("left", 110), ("bottom", 60), ("right", 110)]
            .map { "<w:\($0.0) w:w=\"\($0.1)\" w:type=\"dxa\"/>" }.joined()
        body += "<w:tbl><w:tblPr><w:tblW w:w=\"\(widths.reduce(0, +))\" w:type=\"dxa\"/><w:tblBorders>\(borders)</w:tblBorders>"
        body += "<w:tblCellMar>\(margins)</w:tblCellMar></w:tblPr>"
        body += "<w:tblGrid>\(widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined())</w:tblGrid>"
        for (index, row) in ([header] + rows).enumerated() {
            let isHeader = index == 0
            body += "<w:tr><w:trPr><w:cantSplit/>\(isHeader ? "<w:tblHeader/>" : "")</w:trPr>"
            for (column, cell) in row.enumerated() {
                let runs = isHeader ? cell.map { InlineRun(text: $0.text, style: $0.style.union(.bold), link: $0.link) } : cell
                let alignment: String? = switch alignments[column] {
                case .natural, .left: nil
                case .center: "center"
                case .right: "right"
                }
                body += "<w:tc><w:tcPr><w:tcW w:w=\"\(widths[column])\" w:type=\"dxa\"/>"
                body += isHeader ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F3F2F1\"/>" : ""
                body += "</w:tcPr>" + paragraph("TableText", xml(runs), properties: alignment.map { "<w:jc w:val=\"\($0)\"/>" } ?? "")
                body += "</w:tc>"
            }
            body += "</w:tr>"
        }
        // Without something in between, two tables in a row would become one.
        body += "</w:tbl>" + paragraph("TableText", "")
    }

    // MARK: Text

    private mutating func xml(_ lines: [[InlineRun]]) -> String {
        var parts: [String] = []
        for line in lines { parts.append(xml(line)) }
        return parts.joined(separator: "<w:r><w:br/></w:r>")
    }

    private mutating func xml(_ runs: [InlineRun]) -> String {
        var result = ""
        for run in runs {
            let xml = Self.run(run)
            // Links to attachments would point to a file that whoever gets the document does not have.
            if let link = run.link, let scheme = URL(string: link)?.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                result += "<w:hyperlink r:id=\"\(relationship(to: link))\">\(xml)</w:hyperlink>"
            } else {
                result += xml
            }
        }
        return result
    }

    private mutating func relationship(to link: String) -> String {
        if let existing = relationships.first(where: { $0.isExternal && $0.target == link }) { return existing.id }
        let id = "link\(relationships.count)"
        relationships.append(Relationship(id: id, type: "hyperlink", target: link, isExternal: true))
        return id
    }

    private static func run(_ run: InlineRun) -> String {
        // In the order that the format asks for.
        var properties = ""
        if run.link != nil { properties += "<w:rStyle w:val=\"Hyperlink\"/>" } else if run.style.contains(.code) { properties += "<w:rStyle w:val=\"CodeText\"/>" }
        if run.style.contains(.bold) { properties += "<w:b/>" }
        if run.style.contains(.italic) { properties += "<w:i/>" }
        if run.style.contains(.strikethrough) { properties += "<w:strike/>" }
        if run.style.contains(.tag) { properties += "<w:color w:val=\"696564\"/>" }
        if run.style.contains(.underline) { properties += "<w:u w:val=\"single\"/>" }
        if run.style.contains(.highlight) { properties += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"FBEF9C\"/>" }
        var content = ""
        for (index, line) in run.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { content += "<w:br/>" }
            for (index, piece) in line.split(separator: "\t", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { content += "<w:tab/>" }
                if !piece.isEmpty { content += "<w:t xml:space=\"preserve\">\(escaped(String(piece)))</w:t>" }
            }
        }
        return "<w:r>\(properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>")\(content)</w:r>"
    }

    /// XML cannot have control characters, not even escaped.
    private static func escaped(_ text: String) -> String {
        HTMLRenderer.escaped(String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.value >= 0x20 && $0.value != 0xFFFE && $0.value != 0xFFFF
        })))
    }

    // MARK: Images

    private mutating func image(alt: String, destination: String) -> String? {
        guard let name = AttachmentStore.name(fromMarkdownPath: destination) else { return nil }
        if imageIDs[name] == nil {
            guard let image = WordImage(contentsOf: attachments.url(for: name)) else { return nil }
            let id = "image\(media.count + 1)"
            media.append(("\(id).\(image.fileExtension)", image.data))
            relationships.append(Relationship(id: id, type: "image", target: "media/\(id).\(image.fileExtension)"))
            imageIDs[name] = (id, image.size)
        }
        guard let (id, size) = imageIDs[name] else { return nil }
        let scale = min(1, page.textWidth / size.width, (page.size.height - page.margin * 2) / size.height)
        let extent = "cx=\"\(Int(size.width * scale * Self.drawingUnits))\" cy=\"\(Int(size.height * scale * Self.drawingUnits))\""
        let properties = "id=\"\(body.utf8.count + 1)\" name=\"\(id)\" descr=\"\(Self.escaped(alt))\""
        return """
            <w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent \(extent)/><wp:docPr \(properties)/>\
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic>\
            <pic:nvPicPr><pic:cNvPr \(properties)/><pic:cNvPicPr/></pic:nvPicPr>\
            <pic:blipFill><a:blip r:embed="\(id)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
            <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext \(extent)/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>\
            </pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
            """
    }

    // MARK: File

    var data: Data {
        var archive = ZipArchive()
        func add(_ name: String, _ xml: String) { archive.add(name, Data((Self.header + xml).utf8)) }
        let types = "application/vnd.openxmlformats-officedocument.wordprocessingml."
        add("[Content_Types].xml", """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/>\
            <Default Extension="png" ContentType="image/png"/><Default Extension="jpeg" ContentType="image/jpeg"/>\
            <Default Extension="gif" ContentType="image/gif"/>\
            <Override PartName="/word/document.xml" ContentType="\(types)document.main+xml"/>\
            <Override PartName="/word/styles.xml" ContentType="\(types)styles+xml"/>\
            <Override PartName="/word/numbering.xml" ContentType="\(types)numbering+xml"/></Types>
            """)
        add("_rels/.rels", Self.xml([Relationship(id: "document", type: "officeDocument", target: "word/document.xml")]))
        add("word/document.xml", """
            <w:document \(Self.namespaces)><w:body>\(body)<w:sectPr>\
            <w:pgSz w:w="\(Int(page.size.width * Self.twips))" w:h="\(Int(page.size.height * Self.twips))"/>\
            <w:pgMar \(["top", "right", "bottom", "left"].map { "w:\($0)=\"\(Int(page.margin * Self.twips))\"" }.joined(separator: " ")) \
            w:header="720" w:footer="720" w:gutter="0"/></w:sectPr></w:body></w:document>
            """)
        add("word/_rels/document.xml.rels", Self.xml(relationships))
        add("word/styles.xml", styles)
        add("word/numbering.xml", numbering)
        for file in media { archive.add("word/media/\(file.name)", file.data) }
        return archive.data
    }

    private static func xml(_ relationships: [Relationship]) -> String {
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" + relationships.map {
            "<Relationship Id=\"\($0.id)\" Type=\"\(relationshipTypes)\($0.type)\" Target=\"\(escaped($0.target))\"\($0.isExternal ? " TargetMode=\"External\"" : "")/>"
        }.joined() + "</Relationships>"
    }

    private var numbering: String {
        func list(_ id: Int, _ format: String, start: (Int) -> Int = { _ in 1 }, _ text: (Int) -> String) -> String {
            "<w:abstractNum w:abstractNumId=\"\(id)\"><w:multiLevelType w:val=\"hybridMultilevel\"/>" + (0..<9).map { level in
                """
                <w:lvl w:ilvl="\(level)"><w:start w:val="\(start(level))"/><w:numFmt w:val="\(format)"/><w:lvlText w:val="\(text(level))"/>\
                <w:lvlJc w:val="left"/><w:pPr><w:ind w:left="\((level + 1) * 400)" w:hanging="400"/></w:pPr></w:lvl>
                """
            }.joined() + "</w:abstractNum>"
        }
        // Every list has its own definition, because some apps ignore where a shared one should start.
        let definitions = [list(Self.bulletList, "bullet") { $0.isMultiple(of: 2) ? "•" : "◦" }]
            + numberedLists.enumerated().map { index, numbered in
                list(Self.bulletList + index + 1, "decimal", start: { $0 == numbered.level ? numbered.start : 1 }) { "%\($0 + 1)." }
            }
        let uses = definitions.indices.map { index in
            "<w:num w:numId=\"\(Self.bulletList + index)\"><w:abstractNumId w:val=\"\(Self.bulletList + index)\"/></w:num>"
        }
        return "<w:numbering \(Self.namespaces)>\(definitions.joined())\(uses.joined())</w:numbering>"
    }

    private var styles: String {
        func font(_ name: String) -> String {
            let name = Self.escaped(name)
            return "<w:rFonts w:ascii=\"\(name)\" w:hAnsi=\"\(name)\" w:cs=\"\(name)\"/>"
        }
        func style(_ id: String, _ name: String, paragraph: String = "", text: String = "", type: String = "paragraph") -> String {
            "<w:style w:type=\"\(type)\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>\(type == "paragraph" ? "<w:basedOn w:val=\"Normal\"/>" : "")<w:qFormat/>"
                + (paragraph.isEmpty ? "" : "<w:pPr>\(paragraph)</w:pPr>") + (text.isEmpty ? "" : "<w:rPr>\(text)</w:rPr>") + "</w:style>"
        }
        let headings = [32, 26, 23, 22, 22, 22].enumerated().map { index, size in
            style(
                "Heading\(index + 1)", "heading \(index + 1)",
                paragraph: "<w:keepNext/><w:spacing w:before=\"280\" w:after=\"80\"/><w:outlineLvl w:val=\"\(index)\"/>",
                text: font(fonts.heading) + "<w:b/><w:sz w:val=\"\(size)\"/>")
        }.joined()
        return """
            <w:styles \(Self.namespaces)><w:docDefaults>\
            <w:rPrDefault><w:rPr>\(font(fonts.text))<w:sz w:val="22"/></w:rPr></w:rPrDefault>\
            <w:pPrDefault><w:pPr><w:spacing w:after="140" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>\
            <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/>\
            <w:rPr>\(font(fonts.text))<w:sz w:val="22"/></w:rPr></w:style>
            """
            + style("Title", "Title", paragraph: "<w:keepNext/><w:spacing w:after=\"200\"/>", text: font(fonts.heading) + "<w:b/><w:sz w:val=\"44\"/>")
            + headings
            + style("ListParagraph", "List Paragraph", paragraph: "<w:spacing w:after=\"40\"/>")
            + style("TableText", "Table Text", paragraph: "<w:spacing w:after=\"0\"/>")
            + style("Quote", "Quote", paragraph: "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"10\" w:color=\"B3B2B1\"/></w:pBdr><w:ind w:left=\"280\"/>", text: "<w:color w:val=\"696564\"/>")
            + style("Code", "Code", paragraph: "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F3F2F1\"/><w:spacing w:line=\"260\" w:lineRule=\"auto\"/>", text: font(fonts.code) + "<w:sz w:val=\"19\"/>")
            + style("CodeText", "Code Text", text: font(fonts.code) + "<w:sz w:val=\"20\"/><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F3F2F1\"/>", type: "character")
            + style("Hyperlink", "Hyperlink", text: "<w:color w:val=\"4D64FF\"/><w:u w:val=\"single\"/>", type: "character")
            + "</w:styles>"
    }
}

/// An image in one of the formats that every version of Word opens.
private struct WordImage {
    let data: Data
    let fileExtension: String
    /// In points.
    let size: CGSize

    init?(contentsOf url: URL) {
        guard let original = try? Data(contentsOf: url), let source = CGImageSourceCreateWithData(original as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0 else { return nil }
        let density = max(properties[kCGImagePropertyDPIWidth] as? CGFloat ?? 72, 72)
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let isSideways = orientation > 4
        size = CGSize(width: (isSideways ? height : width) * 72 / density, height: (isSideways ? width : height) * 72 / density)
        if orientation == 1, let type, let known = [UTType.png: "png", .jpeg: "jpeg", .gif: "gif"][type] {
            data = original
            fileExtension = known
            return
        }

        // Anything else is converted, already turned the right way up.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        let isPhoto = type == .jpeg || type == .heic
        let result = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(
                result, (isPhoto ? UTType.jpeg : .png).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        data = result as Data
        fileExtension = isPhoto ? "jpeg" : "png"
    }
}
