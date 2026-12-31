import AppKit

/// Markdown to look at, without margins or anything that changes it: a page on paper.
final class MarkdownPageView: MarkdownTextView {
    private var hasTitle = false

    init(images: ImageCache, theme: EditorTheme, width: CGFloat) {
        super.init(images: images)
        drawsBackground = false
        isEditable = false
        allowsCheckingTasks = false
        isContinuousSpellCheckingEnabled = false
        textContainerInset = .zero
        self.theme = theme
        setFrameSize(NSSize(width: width, height: 10))
    }

    override func updateMargins(for width: CGFloat? = nil) {}

    override func parse(_ text: [UInt16]) -> [MarkdownLine] {
        hasTitle ? super.parse(text) : MarkdownLineParser.parse(text)
    }

    func load(noteTitle title: String, body: String) {
        hasTitle = !title.isEmpty
        let text = hasTitle ? Self.document(title: title, body: body) : body
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: styler.baseAttributes))
        restyleEverything()
        if let textContainer { layoutManager?.ensureLayout(for: textContainer) }
        sizeToFit()
    }
}
