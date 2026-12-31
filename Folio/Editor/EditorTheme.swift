import AppKit
import SwiftUI

/// A font family chosen by the user: one of the system designs or any installed family.
struct FontChoice: RawRepresentable, Hashable, Identifiable {
    static let sanFrancisco = FontChoice(rawValue: "system")
    static let newYork = FontChoice(rawValue: "system-serif")
    static let sfMono = FontChoice(rawValue: "system-mono")
    static let systemChoices = [sanFrancisco, newYork, sfMono]

    @MainActor static let installedChoices = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        .map(FontChoice.init)

    let rawValue: String
    var id: String { rawValue }

    var label: String {
        switch self {
        case .sanFrancisco: "San Francisco"
        case .newYork: "New York"
        case .sfMono: "SF Mono"
        default: rawValue
        }
    }

    /// Falls back to San Francisco if the family is no longer installed.
    func font(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign
        switch self {
        case .sanFrancisco: return system
        case .newYork: design = .serif
        case .sfMono: design = .monospaced
        default:
            let descriptor = NSFontDescriptor(fontAttributes: [
                .family: rawValue, .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
            ])
            let font = NSFont(descriptor: descriptor, size: size)
            return font?.familyName == rawValue ? font ?? system : system
        }
        return system.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? system
    }
}

/// Fonts and spacing of the editor.
struct EditorTheme: Equatable {
    static let minimumMargin: CGFloat = 40

    var textFont = FontChoice.sanFrancisco
    var headingFont = FontChoice.sanFrancisco
    var codeFont = FontChoice.sfMono
    var fontSize: CGFloat = 16
    /// Multiple of the font's natural line height.
    var lineHeight: CGFloat = 1.25
    /// Extra space after each paragraph, in multiples of the font size.
    var paragraphSpacing: CGFloat = 0.1
    /// Widest the text column can get, in points.
    var columnWidth: CGFloat = 760
    var textWeight = NSFont.Weight.regular
    var alignment = NSTextAlignment.natural

    /// Width of one list level, and of the area that holds the bullet or checkbox.
    var indentWidth: CGFloat { (fontSize * 1.6).rounded() }

    var bodyFont: NSFont { textFont.font(size: fontSize, weight: textWeight) }
    var blockCodeFont: NSFont { codeFont.font(size: (fontSize * 0.88).rounded()) }
    var titleFont: NSFont { headingFont.font(size: (fontSize * 1.9).rounded(), weight: .semibold) }

    func headingFont(level: Int) -> NSFont {
        let scale: CGFloat = switch level {
        case 1: 1.5
        case 2: 1.25
        case 3: 1.125
        default: 1
        }
        return headingFont.font(size: (fontSize * scale).rounded(), weight: .semibold)
    }

    /// The same look, for the text of a table cell.
    func forCell(isHeader: Bool, alignment: MarkdownTable.Alignment) -> EditorTheme {
        var theme = self
        theme.fontSize = (fontSize * 0.94).rounded()
        theme.paragraphSpacing = 0
        theme.textWeight = isHeader ? .semibold : .regular
        theme.alignment = switch alignment {
        case .natural: .natural
        case .left: .left
        case .center: .center
        case .right: .right
        }
        return theme
    }

    /// Space added below each line of the given font to reach `lineHeight`.
    func lineSpacing(for font: NSFont) -> CGFloat {
        ((font.ascender - font.descender + font.leading) * (lineHeight - 1)).rounded()
    }
}

/// The user's typography settings. Views that read it are updated when any of them changes.
@propertyWrapper
struct Typography: DynamicProperty {
    static let fontSizes: ClosedRange<Double> = 11...28
    static let defaultInterfaceSize = 13.0
    static let fontSizeKey = "editorFontSize"

    private static let defaults = EditorTheme()

    @AppStorage("editorTextFont") private var textFont = defaults.textFont
    @AppStorage("editorHeadingFont") private var headingFont = defaults.headingFont
    @AppStorage("editorCodeFont") private var codeFont = defaults.codeFont
    @AppStorage(fontSizeKey) private var fontSize = Double(defaults.fontSize)
    @AppStorage("editorLineHeight") private var lineHeight = Double(defaults.lineHeight)
    @AppStorage("editorParagraphSpacing") private var paragraphSpacing = Double(defaults.paragraphSpacing)
    @AppStorage("editorColumnWidth") private var columnWidth = Double(defaults.columnWidth)

    var wrappedValue: EditorTheme {
        get {
            EditorTheme(
                textFont: textFont, headingFont: headingFont, codeFont: codeFont, fontSize: fontSize,
                lineHeight: lineHeight, paragraphSpacing: paragraphSpacing, columnWidth: columnWidth)
        }
        nonmutating set {
            textFont = newValue.textFont
            headingFont = newValue.headingFont
            codeFont = newValue.codeFont
            fontSize = newValue.fontSize
            lineHeight = newValue.lineHeight
            paragraphSpacing = newValue.paragraphSpacing
            columnWidth = newValue.columnWidth
        }
    }

    var projectedValue: Binding<EditorTheme> {
        Binding { wrappedValue } set: { wrappedValue = $0 }
    }
}

/// Size of the text in the sidebar and the note list. Everything around it scales along.
@propertyWrapper
struct InterfaceMetrics: DynamicProperty {
    struct Value: Equatable {
        let size: CGFloat

        func font(_ offset: CGFloat = 0, _ weight: Font.Weight = .regular) -> Font {
            .system(size: size + offset, weight: weight)
        }

        /// Converts a measure designed for the default text size.
        func scaled(_ length: CGFloat) -> CGFloat { (length * size / Typography.defaultInterfaceSize).rounded() }
    }

    static let key = "interfaceFontSize"

    @AppStorage(key) private var size = Typography.defaultInterfaceSize

    var wrappedValue: Value { Value(size: size) }
}
