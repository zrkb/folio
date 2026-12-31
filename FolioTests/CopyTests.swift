import Foundation
import Testing
@testable import Folio

struct CopyTests {
    /// Copies the part of a note body between two `|` marks, or all of it.
    private func copy(_ marked: String) -> CopiedText {
        let parts = marked.components(separatedBy: "¦")
        let text = Array(("Title\n" + parts.joined()).utf16)
        let start = 6 + (parts.count == 3 ? parts[0].utf16.count : 0)
        let selection = start..<(parts.count == 3 ? start + parts[1].utf16.count : text.count)
        let lines = MarkdownLineParser.parseDocument(text)
        let first = lines.lastIndex { $0.range.lowerBound <= selection.lowerBound } ?? 0
        let last = lines.lastIndex { $0.range.lowerBound <= selection.upperBound } ?? 0
        return CopiedText(selection, of: lines[first...last], in: text)
    }

    @Test func codeIsCopiedWithoutBackticks() {
        #expect(copy("Run ¦`npm test`¦ now").plain == "npm test")
        #expect(copy("Run ¦`npm test`¦ now").html == nil, "Code goes to a terminal, so it is only text")
        #expect(copy("```swift\nlet a = 1\n\nlet b = `2`\n```").plain == "let a = 1\n\nlet b = `2`")
        #expect(copy("```swift\nlet a = 1\n```").html == nil)
        #expect(copy("```\nlet ¦a = 1\nlet¦ b = 2\n```").plain == "a = 1\nlet")
        #expect(copy("```swift\nlet a = 1\n```").markdown == "```swift\nlet a = 1\n```")
    }

    @Test func commandsAreCopiedWithoutTheirPrompt() {
        let command = copy("Run ¦`$ npm stop && rm -f /tmp/a.log`¦ now")
        #expect(command.plain == "npm stop && rm -f /tmp/a.log")
        #expect(command.markdown == "`$ npm stop && rm -f /tmp/a.log`")
        #expect(command.codeWithPrompts == "$ npm stop && rm -f /tmp/a.log")
        #expect(copy("```sh\n# Both\n$ cd a\n$ ls\n  $ b\n```").plain == "# Both\ncd a\nls\n  $ b")

        #expect(copy("`echo $HOME $ x`").plain == "echo $HOME $ x", "Only at the start")
        #expect(copy("`$HOME/bin`").plain == "$HOME/bin")
        #expect(copy("`$HOME/bin`").codeWithPrompts == nil)
        #expect(copy("`¦$ ¦ls`").plain == "$ ", "It was selected on purpose")
        #expect(copy("$ 5 and `$ ls`").plain == "$ 5 and $ ls", "Text is not a command")
    }

    @Test func formattingBecomesRichText() {
        let copied = copy("A **bold** and _italic_ [link](https://example.com) #tag \\* <u>x</u>")
        #expect(copied.plain == "A bold and italic link #tag * x")
        #expect(copied.html == """
            A <strong>bold</strong> and <em>italic</em> <a href="https://example.com">link</a> \
            <span class="tag">#tag</span> * <u>x</u>
            """)
        #expect(copy("Just words & <symbols>").html == nil)
        #expect(copy("**bo¦ld¦** word").plain == "ld")
    }

    @Test func listsKeepReadableMarkers() {
        let list = "- a\n\t- b\n1. c\n- [ ] d\n- [x] e\n# Heading\n> quote"
        #expect(copy(list).plain == "- a\n\t- b\n1. c\n☐ d\n☑ e\nHeading\nquote")
        #expect(copy("- ¦milk¦").plain == "milk")
        #expect(copy("¦- milk¦").plain == "milk", "One item is copied as its text")
        #expect(copy("- mi¦lk\n- bread¦").plain == "lk\n- bread")
        #expect(copy("¦- milk\n¦- bread").plain == "- milk\n")
    }

    @Test func tablesAreCopiedAsCells() {
        let table = "| A | B |\n|---|:-:|\n| **1** | x<br>y |\n| `a \\| b` |  |"
        #expect(copy(table).plain == "A\tB\n1\tx y\na | b\t")
        #expect(copy(table).html?.contains("<td style=\"text-align: center\">x<br>y</td>") == true)
        #expect(copy(table).html?.contains("<td><code>a | b</code></td>") == true)
    }

    @Test func symbolsAloneAreCopiedAsTheyAre() {
        #expect(copy("a ¦**¦bold**").plain == "**")
        #expect(copy("---").plain == "---")
    }

    @Test func titleIsLiteral() {
        let text = Array("Use **this**\nbody".utf16)
        let copied = CopiedText(0..<text.count, of: MarkdownLineParser.parseDocument(text)[...], in: text)
        #expect(copied.plain == "Use **this**\nbody")
    }

    @Test func htmlKeepsTheStructure() {
        let html = HTMLRenderer { "files/" + $0 }.fragment("""
            One
            two

            - a
            \t1. b
            - [x] c

            ![Photo](attachments/x.png)
            <script>
            [bad](javascript:alert(1))
            """)
        #expect(html == """
            <p>One<br>
            two</p>
            <ul>
            <li>a
            <ol>
            <li>b</li>
            </ol></li>
            <li class="task"><input type="checkbox" disabled checked> c</li>
            </ul>
            <p><img src="files/x.png" alt="Photo"></p>
            <p>&lt;script&gt;<br>
            bad</p>
            """)
    }
}
