import AppKit

/// Markdown to look at, without margins or anything that changes it: a page on paper, or an answer of Claude.
final class MarkdownPageView: MarkdownTextView {
    private var hasTitle = false

    init(images: ImageCache, theme: EditorTheme, width: CGFloat = 0) {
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

    /// Shows a text that may still be growing. Only what is different is laid out again.
    func show(_ markdown: String) {
        let text = Array(markdown.utf16)
        let difference = TextDifference(from: units, to: text)
        guard !difference.removed.isEmpty || !difference.inserted.isEmpty else { return }
        textStorage?.replaceCharacters(
            in: NSRange(difference.removed), with: String(decoding: text[difference.inserted], as: UTF16.self))
        didChangeText()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if frame.width != width { setFrameSize(NSSize(width: width, height: frame.height)) }
        guard let textContainer, let layoutManager else { return 0 }
        layoutManager.ensureLayout(for: textContainer)
        return layoutManager.usedRect(for: textContainer).maxY.rounded(.up)
    }
}
