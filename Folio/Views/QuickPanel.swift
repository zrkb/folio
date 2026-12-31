import SwiftUI

/// Floating list driven by the keyboard: type, move with the arrows, press Return.
struct QuickPanel: View {
    let mode: QuickPanelMode

    @Environment(LibraryModel.self) private var model
    @State private var query = ""
    @State private var items: [QuickPanelItem] = []
    @State private var selection = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(Color(\.mutedText))
                PanelTextField(prompt: prompt, text: $query, fontSize: 17) { key in
                    switch key {
                    case .up: moveSelection(by: -1)
                    case .down: moveSelection(by: 1)
                    case .submit: runSelection()
                    case .cancel: model.quickPanel = nil
                    }
                }
            }
            .font(.system(size: 17))
            .padding(.horizontal, 16)
            .frame(height: 50)
            Color(\.separator).frame(height: 1)
            results
        }
        .frame(width: 580)
        .background(Color(\.list), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(\.panelBorder)) }
        .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
        .onAppear(perform: update)
        .onChange(of: query) { update() }
        .onChange(of: mode) {
            query = ""
            update()
        }
        .accessibilityAddTraits(.isModal)
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        QuickPanelRow(item: item, isSelected: index == selection)
                            .onTapGesture { run(item) }
                            .accessibilityAddTraits(index == selection ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(6)
            }
            .frame(height: min(CGFloat(max(items.count, 1)) * QuickPanelRow.height + 12, 380))
            .overlay { if items.isEmpty { Text("No results").foregroundStyle(Color(\.mutedText)) } }
            .onChange(of: selection) { if items.indices.contains(selection) { proxy.scrollTo(items[selection].id) } }
        }
    }

    private var symbol: String {
        switch mode {
        case .open: "magnifyingglass"
        case .commands: "command"
        case .move: "book.closed"
        }
    }

    private var prompt: String {
        switch mode {
        case .open: "Open a note, notebook or tag. Type > for commands"
        case .commands: "Run a command"
        case .move(let ids): ids.count == 1 ? "Move this note to…" : "Move \(noteCount(ids.count)) to…"
        }
    }

    private func update() {
        items = model.quickPanelItems(mode, matching: query)
        selection = 0
    }

    private func moveSelection(by step: Int) {
        if !items.isEmpty { selection = (selection + step + items.count) % items.count }
    }

    private func runSelection() {
        if items.indices.contains(selection) { run(items[selection]) }
    }

    private func run(_ item: QuickPanelItem) {
        model.quickPanel = nil
        // The panel gives the focus back first, so commands reach the editor and not its search field.
        DispatchQueue.main.async { model.perform(item.action) }
    }
}

private struct QuickPanelRow: View {
    static let height: CGFloat = 34

    @State private var isHovering = false
    let item: QuickPanelItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.systemImage).foregroundStyle(Color(\.mutedText)).frame(width: 20)
            Text(item.title).foregroundStyle(Color(\.text)).layoutPriority(1)
            Text(item.detail).font(.system(size: 12)).foregroundStyle(Color(\.mutedText))
            Spacer(minLength: 0)
            if let shortcut = item.shortcut {
                Text(shortcut).font(.system(size: 12)).foregroundStyle(Color(\.mutedText)).layoutPriority(2)
            }
        }
        .font(.system(size: 14))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .background(Color(\.hover).opacity(isSelected ? 1 : isHovering ? 0.5 : 0), in: .rect(cornerRadius: 7))
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// Shows the panel over the window, and gives the keyboard focus back when it closes.
struct QuickPanelLayer: View {
    @Environment(LibraryModel.self) private var model
    @State private var previousFocus = PreviousFocus()

    /// What had the focus before the panel.
    private final class PreviousFocus {
        weak var window: NSWindow?
        weak var responder: NSResponder?
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let mode = model.quickPanel {
                Color.black.opacity(0.18)
                    .contentShape(.rect)
                    .onTapGesture { model.quickPanel = nil }
                    .accessibilityHidden(true)
                QuickPanel(mode: mode).padding(.top, 90)
            }
        }
        .onChange(of: model.quickPanel == nil) { _, isClosed in
            if isClosed {
                if let responder = previousFocus.responder { previousFocus.window?.makeFirstResponder(responder) } else { model.focusList() }
            }
        }
        .onChange(of: model.quickPanelRequests) {
            // Read before the panel takes it. A text field edits through a shared view, so its field is what counts.
            guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible) else { return }
            let responder = window.firstResponder
            previousFocus.window = window
            previousFocus.responder = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSResponder : nil } ?? responder
        }
    }
}
