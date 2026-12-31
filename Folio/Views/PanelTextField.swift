import AppKit
import SwiftUI

/// Text field that takes the focus as soon as it appears and reports the keys a list next to it needs.
struct PanelTextField: NSViewRepresentable {
    enum Key { case up, down, submit, cancel }

    let prompt: String
    @Binding var text: String
    let fontSize: CGFloat
    /// Changing it takes the focus again.
    var focusRequests = 0
    var takesFocusAtFirst = true
    let onKey: (Key) -> Void

    final class Field: NSTextField {
        var takesFocusAtFirst = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if takesFocusAtFirst { window?.makeFirstResponder(self) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.takesFocusAtFirst = takesFocusAtFirst
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.textColor = Palette.text
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        if context.coordinator.parent.focusRequests != focusRequests { field.window?.makeFirstResponder(field) }
        context.coordinator.parent = self
        field.placeholderAttributedString = NSAttributedString(
            string: prompt, attributes: [.foregroundColor: Palette.faint, .font: NSFont.systemFont(ofSize: fontSize)])
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PanelTextField

        init(parent: PanelTextField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)): parent.onKey(.down)
            case #selector(NSResponder.insertNewline(_:)): parent.onKey(.submit)
            case #selector(NSResponder.cancelOperation(_:)): parent.onKey(.cancel)
            default: return false
            }
            return true
        }
    }
}
