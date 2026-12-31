import AppKit
import SwiftUI

extension View {
    /// Turns off the selection and the side margins of the list around this row, so the row draws its own.
    func drawsOwnSelection() -> some View {
        background(ListStyler())
    }
}

private struct ListStyler: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view = superview
            while let current = view {
                if let table = current as? NSTableView {
                    table.selectionHighlightStyle = .none
                    if table.style != .plain { table.style = .plain }
                    return
                }
                view = current.superview
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}
