import SwiftUI

/// Drawer under the note to ask Claude about it.
struct ClaudePanel: View {
    private static let heights: ClosedRange<Double> = 200...640

    @Environment(LibraryModel.self) private var model
    @AppStorage("claudePanelHeight") private var height = 320.0
    @AppStorage(ClaudeSettings.modelKey) private var claudeModel = ClaudeSettings.defaultModel
    let noteID: String

    var body: some View {
        let conversation = model.claude.conversation(about: noteID)
        VStack(spacing: 0) {
            Color(\.separator)
                .frame(height: 1)
                .overlay { ResizeHandle(axis: .vertical, size: $height, range: Self.heights, isBeforePanel: true) }
                .zIndex(1)
            header(conversation)
            if model.claude.hasKey {
                if conversation.turns.isEmpty { suggestions } else { ClaudeTranscript(conversation: conversation) }
                ClaudeQuestionField(conversation: conversation)
            } else {
                ScrollView {
                    ClaudeKeyForm()
                        .onExitCommand { model.closeClaude() }
                        .frame(maxWidth: 460, alignment: .leading)
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minHeight: Self.heights.lowerBound, maxHeight: height)
        .layoutPriority(1)
        .background(Color(\.list))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Claude")
    }

    private func header(_ conversation: ClaudeConversation) -> some View {
        HStack(spacing: 4) {
            Label("Claude", systemImage: "sparkles").font(.system(size: 13, weight: .semibold))
            if model.claude.hasKey {
                Text("\(claudeModel.label) · sees only \(model.editor.selectedLength > 0 ? "the selected text" : "this note")")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(\.mutedText))
                    .lineLimit(1)
                    .padding(.leading, 4)
            }
            Spacer()
            if !conversation.turns.isEmpty {
                Button("New Conversation", systemImage: "arrow.counterclockwise") {
                    conversation.clear()
                    model.claude.open()
                }
                .help("Start over")
            }
            Button("Close", systemImage: "xmark") { model.closeClaude() }.help("Close (Esc)")
        }
        .buttonStyle(IconButtonStyle())
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .frame(height: 38)
    }

    private var suggestions: some View {
        ScrollView {
            FlowLayout {
                ForEach(ClaudeAction.allCases) { action in
                    Button { model.askClaude(action.title, action: action) } label: {
                        Label(action.title, systemImage: action.systemImage)
                            .font(.system(size: 13))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Color(\.pill), in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
    }
}

/// Questions and answers, following the end while an answer arrives.
private struct ClaudeTranscript: View {
    private static let margin: CGFloat = 18

    @Typography private var theme
    @State private var width: CGFloat = 600
    let conversation: ClaudeConversation

    var body: some View {
        // Told to the answers instead of left to the layout, which tries several widths and would lay the text out for each.
        let answerWidth = min(max(width - Self.margin * 2, 100), theme.columnWidth)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(conversation.turns) { turn in
                    ClaudeTurnView(
                        turn: turn, conversation: conversation, isLast: turn.id == conversation.turns.last?.id, width: answerWidth)
                }
            }
            .padding(.horizontal, Self.margin)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct ClaudeTurnView: View {
    @Environment(LibraryModel.self) private var model
    let turn: ClaudeConversation.Turn
    let conversation: ClaudeConversation
    let isLast: Bool
    let width: CGFloat

    private var hasSelection: Bool { turn.context.selection != nil }
    private var otherDestinations: [ClaudeDestination] {
        [.replacement, .below, .top].filter { $0 != turn.destination }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(turn.question).font(.system(size: 13, weight: .semibold)).textSelection(.enabled)
                if hasSelection {
                    Text("Selected text").font(.system(size: 11)).foregroundStyle(Color(\.mutedText))
                }
            }
            if !turn.answer.isEmpty { ClaudeAnswerText(markdown: turn.answer, width: width) }
            switch turn.state {
            case .thinking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Thinking…").font(.system(size: 13)).foregroundStyle(Color(\.mutedText))
                }
            case .writing:
                ProgressView().controlSize(.small)
            case .done:
                if turn.isCutOff { notice("The answer was too long and ends early.") }
                buttons
            case .stopped:
                notice("Stopped.")
                HStack(spacing: 8) {
                    if !turn.answer.isEmpty { buttons }
                    retryButton
                }
            case .failed(let error):
                notice(error.message)
                if error.kind == .invalidKey || error.kind == .missingKey {
                    SettingsLink { Text("Open Settings…") }.controlSize(.small)
                } else {
                    retryButton
                }
            }
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Color(\.mutedText)).textSelection(.enabled)
    }

    @ViewBuilder
    private var retryButton: some View {
        if isLast { Button("Try Again") { conversation.retry(settings: model.claude.settings) }.controlSize(.small) }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(turn.destination.title(hasSelection: hasSelection)) { model.use(turn, as: turn.destination) }
                .help(isLast ? "Undo takes it back (\(ShortcutSettings.shared[.useClaudeAnswer]?.label ?? "no shortcut"))" : "Undo takes it back")
            Button("Copy") { CopiedText(markdown: turn.answer).write(to: .general, asMarkdown: CopyFormat.current == .markdown) }
            Menu("More") {
                ForEach(otherDestinations, id: \.self) { destination in
                    Button(destination.title(hasSelection: hasSelection)) { model.use(turn, as: destination) }
                }
                Divider()
                Button("New Note") { model.createNote(from: turn) }
            }
            .fixedSize()
        }
        .controlSize(.small)
    }
}

/// An answer with the same look as a note, as tall as its text.
private struct ClaudeAnswerText: NSViewRepresentable {
    @Environment(LibraryModel.self) private var model
    @Typography private var noteTheme
    let markdown: String
    let width: CGFloat

    private var theme: EditorTheme {
        var theme = noteTheme
        theme.fontSize = max(12, noteTheme.fontSize - 2)
        return theme
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MarkdownPageView {
        let view = MarkdownPageView(images: model.images, theme: theme)
        view.setAccessibilityLabel("Answer")
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MarkdownPageView, context: Context) {
        view.options = EditorOptions(accent: LookSettings.shared.accent, checksSpelling: false)
        view.theme = theme
        view.show(markdown)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkdownPageView, context: Context) -> CGSize? {
        CGSize(width: width, height: nsView.height(forWidth: width))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        /// Only web and mail links work here. The text of an answer is not something the user wrote.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = (link as? String).flatMap(URL.init), ["https", "http", "mailto"].contains(url.scheme?.lowercased()) {
                NSWorkspace.shared.open(url)
            }
            return true
        }
    }
}

private struct ClaudeQuestionField: View {
    @Environment(LibraryModel.self) private var model
    @State private var question = ""
    let conversation: ClaudeConversation

    private var isBlank: Bool { question.allSatisfy(\.isWhitespace) }

    var body: some View {
        HStack(spacing: 6) {
            Menu("Actions", systemImage: "wand.and.stars") {
                ForEach(ClaudeAction.allCases) { action in
                    Button(action.title, systemImage: action.systemImage) { model.askClaude(action.title, action: action) }
                }
            }
            .iconMenu()
            .help("Actions")
            .disabled(conversation.isRunning)
            PanelTextField(
                prompt: model.editor.selectedLength > 0 ? "Ask about the selected text…" : "Ask about this note…",
                text: $question, fontSize: 14, focusRequests: model.claude.focusRequests,
                takesFocusAtFirst: model.claude.isFocusPending
            ) { key in
                switch key {
                case .submit: send()
                case .cancel: if conversation.isRunning { conversation.stop() } else { model.closeClaude() }
                case .up, .down: break
                }
            }
            .frame(height: 22)
            if conversation.isRunning {
                Button("Stop", systemImage: "stop.circle.fill") { conversation.stop() }.help("Stop (Esc)")
            } else {
                Button("Send", systemImage: "arrow.up.circle.fill") { send() }.disabled(isBlank).help("Send (Return)")
            }
        }
        .buttonStyle(IconButtonStyle())
        .padding(.horizontal, 6)
        .frame(height: 38)
        .background(Color(\.page), in: .rect(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color(\.panelBorder)) }
        .padding([.horizontal, .bottom], 12)
        .padding(.top, 6)
        .onChange(of: model.claude.focusRequests, initial: true) { model.claude.focusWasTaken() }
    }

    private func send() {
        guard !isBlank, !conversation.isRunning else { return }
        model.askClaude(question.trimmingCharacters(in: .whitespacesAndNewlines))
        question = ""
    }
}

/// Asks for the API key, or tells that there is one.
struct ClaudeKeyForm: View {
    private static let keysPage = URL(string: "https://platform.claude.com/settings/keys")!

    @Environment(LibraryModel.self) private var model
    @State private var key = ""
    @State private var error: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.claude.hasKey {
                HStack {
                    Label("API key saved in your keychain", systemImage: "checkmark.circle")
                    Spacer()
                    Button("Remove") { attempt { try model.claude.removeKey() } }
                }
            } else {
                Text("Connect Claude with your own API key.").font(.system(size: 13, weight: .semibold))
                HStack {
                    SecureField("API key", text: $key, prompt: Text("sk-ant-…"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($isFocused)
                        .onSubmit(save)
                    Button("Save", action: save).disabled(key.allSatisfy(\.isWhitespace))
                    Link("Get a Key", destination: Self.keysPage)
                }
                Text("""
                    The key stays in your keychain. Anthropic bills what you use to your Claude Console account, which is \
                    separate from a Claude subscription. Folio sends a note, or the text you selected in it, only when you ask \
                    something about it. Images and files are never sent.
                    """)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
        .onChange(of: model.claude.focusRequests, initial: true) {
            guard model.claude.isFocusPending else { return }
            isFocused = true
            model.claude.focusWasTaken()
        }
    }

    private func save() {
        attempt {
            try model.claude.saveKey(key)
            key = ""
            // The question field takes its place.
            if model.claude.isOpen { model.claude.open() }
        }
    }

    private func attempt(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
