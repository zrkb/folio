import Foundation
import Testing
@testable import Folio

struct MarkdownLineTests {
    private func kinds(_ text: String) -> [MarkdownLineKind] {
        MarkdownLineParser.parse(Array(text.utf16)).map(\.kind)
    }

    @Test func classifiesBlocks() {
        #expect(kinds("# A\n## B\ntext\n> q\n---\n") == [
            .heading(level: 1), .heading(level: 2), .paragraph, .quote, .rule, .paragraph,
        ])
        #expect(kinds("- a\n\t- [ ] b\n\t\t- [x] c\n3. d") == [
            .bullet(level: 0), .task(level: 1, isDone: false), .task(level: 2, isDone: true), .ordered(level: 0, number: 3),
        ])
    }

    @Test func requiresSpaceAfterMarkers() {
        #expect(kinds("#tag\n-5 degrees\n1.5 liters\n====") == [.paragraph, .paragraph, .paragraph, .paragraph])
    }

    @Test func keepsFencedTextAsCode() {
        #expect(kinds("```swift\n# no\n- no\n```\n# yes") == [.fence, .code, .code, .fence, .heading(level: 1)])
    }

    @Test func recognizesImageOnlyWhenAlone() {
        #expect(kinds("![a](attachments/x.png)") == [.image(alt: "a", destination: "attachments/x.png")])
        #expect(kinds("see ![a](attachments/x.png)") == [.paragraph])
    }

    @Test func rangesCoverWholeText() {
        let text = Array("ñandú 🎉\n\n- x\r\nend".utf16)
        let lines = MarkdownLineParser.parse(text)
        #expect(lines.map(\.range) == [0..<8, 9..<9, 10..<13, 15..<18])
        #expect(lines[2].content == 12..<13)
    }
}

struct MarkdownDocumentTests {
    @Test func firstLineIsAlwaysTheTitle() {
        let kinds = { (text: String) in MarkdownLineParser.parseDocument(Array(text.utf16)).map(\.kind) }
        #expect(kinds("") == [.title])
        #expect(kinds("```\n# a") == [.title, .heading(level: 1)])
        #expect(kinds("a\r\n- b") == [.title, .bullet(level: 0)])
    }

    @Test func tablesNeedADelimiterRow() throws {
        let parse = { (source: String) in
            let text = Array(source.utf16)
            return MarkdownTable(lines: MarkdownLineParser.parse(text)[...], in: text)
        }
        let table = try #require(parse("| a \\| b | c |\n|---|:-:|\n| 1 |"))
        #expect(table.columnCount == 2)
        #expect(table.body.map(\.cellCount) == [1])
        #expect(parse("| a | b |\n| 1 | 2 |") == nil)
        #expect(parse("| a | b |\n|---|---|\n| 1 | 2") == nil)
    }
}

struct MarkdownInlineTests {
    private func spans(_ text: String) -> [String] {
        let units = Array(text.utf16)
        return MarkdownInlineParser(units).parse(0..<units.count).map {
            "\($0.kind):\(String(decoding: units[$0.content], as: UTF16.self))"
        }
    }

    @Test func parsesNestedEmphasis() {
        #expect(spans("**bold _both_**") == ["bold:bold _both_", "italic:both"])
        #expect(spans("***x***") == ["bold:x", "italic:x"])
        #expect(spans("~~a~~ ==b== <u>c</u> `d`").count == 4)
    }

    @Test(arguments: ["snake_case_name", "2 * 3 * 4", "a*b*c", "a == b == c", "**", "__init__", "5 ~~", "C:\\Users"])
    func leavesPlainTextAlone(_ text: String) {
        #expect(spans(text).isEmpty)
    }

    @Test func ignoresSymbolsInsideCodeAndLinks() {
        #expect(spans("`**x**`") == ["code:**x**"])
        #expect(spans("https://a.com/x_y_z*w*") == ["autolink(destination: \"https://a.com/x_y_z*w\"):https://a.com/x_y_z*w"])
        #expect(spans("[a_b](https://a.com/_c_)") == ["link(destination: \"https://a.com/_c_\"):a_b"])
    }

    @Test func trimsSentencePunctuationFromLinks() {
        #expect(spans("(see https://a.com/b).") == ["autolink(destination: \"https://a.com/b\"):https://a.com/b"])
        #expect(spans("https://a.com/b_(c)") == ["autolink(destination: \"https://a.com/b_(c)\"):https://a.com/b_(c)"])
        #expect(spans("mail me@example.com.") == ["autolink(destination: \"mailto:me@example.com\"):me@example.com"])
    }

    @Test func parsesTags() {
        #expect(spans("#work and #año/2024 but not a#b or #1") == ["tag(name: \"work\"):#work", "tag(name: \"año/2024\"):#año/2024"])
    }

    @Test(arguments: ["*a* _b_ **c**", "`x` and ``y``", "[a](b)", "\\*", "\\\\", "<u>x</u>", "#tag", "~~a~~ ==b==", "p*ss_w`rd*"])
    func escapingPreservesVisibleText(_ literal: String) {
        let escaped = Array(MarkdownText.escapingInline(literal).utf16)
        let line = MarkdownLine(kind: .paragraph, range: 0..<escaped.count, prefix: 0..<0, markerStart: 0)
        #expect(MarkdownText.visibleText(of: line, in: escaped) == literal)
    }
}

struct NoteDigestTests {
    @Test func tablePreviewsHaveNoPipes() {
        #expect(NoteDigest(body: "| A | **B** |\n|---|:-:|\n| x \\| y |  |\nEnd").snippet == "A · B x | y End")
    }

    @Test func collectsDetails() {
        let digest = NoteDigest(body: """
            # Plan **today**
            - [ ] one #Home
            - [x] two #home
            ![pic](attachments/abc.png)
            [file](attachments/doc.pdf)
            ```
            #not-a-tag
            ```
            """)
        #expect(digest.snippet == "Plan today one #Home two #home file #not-a-tag")
        #expect(digest.tags == ["Home"])
        #expect(digest.openTaskCount == 1)
        #expect(digest.doneTaskCount == 1)
        #expect(digest.coverAttachment == "abc.png")
        #expect(digest.attachments == ["abc.png", "doc.pdf"])
    }

    @Test(arguments: ["attachments/../library.sqlite", "attachments/", "attachments/.hidden", "/etc/passwd"])
    func rejectsPathsOutsideAttachments(_ path: String) {
        #expect(AttachmentStore.name(fromMarkdownPath: path) == nil)
    }
}
