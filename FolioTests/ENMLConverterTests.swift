import Foundation
import Testing
@testable import Folio

struct ENMLConverterTests {
    private func expect(
        _ body: String, media: [String: String] = [:], becomes expected: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let markdown = try convert(body, media: media)
        #expect(markdown == expected, sourceLocation: sourceLocation)
    }

    private func convert(_ body: String, media: [String: String] = [:]) throws -> String {
        try ENMLConverter(media: media).convert("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE en-note SYSTEM "http://xml.evernote.com/pub/enml2.dtd">
            <en-note>\(body)</en-note>
            """)
    }

    @Test func convertsParagraphsAndBlankLines() throws {
        try expect("<div>a</div><div><br/></div><div>b<br/></div><div>c</div>", becomes: "a\n\nb\nc")
        try expect("a<br/>b<div>c</div>", becomes: "a\nb\nc")
    }

    @Test func convertsNestedLists() throws {
        // Evernote puts nested lists next to the item, not inside it.
        try expect("<ul><li><div>a</div></li><ul><li><div>b</div></li></ul><li>c</li></ul>", becomes: "- a\n\t- b\n- c")
        try expect("<ol><li>a<ul><li>b</li></ul></li><li>c</li></ol>", becomes: "1. a\n\t- b\n2. c")
    }

    @Test func convertsTasks() throws {
        try expect("""
            <div><en-todo checked="true"/>a</div><div><en-todo/>b</div>
            <ul><li><div><en-todo checked="false"/>c</div></li></ul>
            """, becomes: "- [x] a\n- [ ] b\n- [ ] c")
        try expect(#"<ul style="--en-todo:true;"><li style="--en-checked:true;"><div>a</div></li></ul>"#, becomes: "- [x] a")
        try expect(#"<ol><li><a href="http://x.com/"><en-todo checked="true"/>http://x.com/</a></li></ol>"#, becomes: "- [x] http://x.com/")
    }

    @Test func keepsTasksWithoutText() throws {
        try expect("<div><en-todo/></div><div>a</div>", becomes: "- [ ] \na")
    }

    @Test func convertsStyles() throws {
        try expect(#"<div><b>a</b> <i>b</i> <u>c</u> <s>d</s> <code>e</code></div>"#, becomes: "**a** _b_ <u>c</u> ~~d~~ `e`")
        try expect(#"<div><span style="font-weight: bold;">a </span>b</div>"#, becomes: "**a** b")
        try expect(#"<div><b>a<span style="font-weight: normal;">b</span></b></div>"#, becomes: "**a**b")
        try expect("<b><div>a</div><div>b</div></b>", becomes: "**a**\n**b**")
    }

    @Test func dropsStylesThatMarkdownCannotExpress() throws {
        try expect("<div>wo<i>r</i>d</div>", becomes: "word")
    }

    @Test func convertsLinks() throws {
        try expect(#"<div><a href="https://a.com/x">https://a.com/x</a></div>"#, becomes: "https://a.com/x")
        try expect(#"<div><a href="mailto:a@b.co">a@b.co</a></div>"#, becomes: "a@b.co")
        try expect(#"<div><a href="https://a.com/(x)">see</a></div>"#, becomes: "[see](https://a.com/%28x%29)")
    }

    @Test func escapesTextThatLooksLikeMarkdown() throws {
        try expect("<div># sudo rm</div><div>pa*ss*</div><div>*x*</div>", becomes: "\\# sudo rm\npa*ss*\n\\*x*")
    }

    @Test func keepsIndentation() throws {
        try expect("<div>&nbsp;&nbsp;&nbsp;&nbsp;a</div><div>    b</div>", becomes: "    a\n    b")
    }

    @Test func convertsCodeBlocks() throws {
        try expect(#"<div style="--en-codeblock:true;"><div>if a {</div><div>    *b*</div><div><br/></div><div>}</div></div>"#, becomes: "```\nif a {\n    *b*\n\n}\n```")
        try expect("<pre>a\n  b</pre>", becomes: "```\na\n  b\n```")
    }

    @Test func convertsTables() throws {
        try expect("<table><tbody><tr><td><b>Name</b></td><td>Qty</td></tr><tr><td><div>a|b</div></td><td>2</td></tr></tbody></table>", becomes: "| **Name** | Qty |\n| -------- | --- |\n| a\\|b     | 2   |")
    }

    @Test func placesMediaOnItsOwnLine() throws {
        let media = ["ff": "![p](attachments/p.png)"]
        try expect(#"<div>a<en-media type="image/png" hash="FF"/>b</div>"#, media: media, becomes: "a\n![p](attachments/p.png)\nb")
        try expect(#"<div><en-media type="image/png" hash="00"/></div>"#, becomes: "[Missing attachment]")
    }
}
