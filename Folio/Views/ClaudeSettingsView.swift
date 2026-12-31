import SwiftUI

struct ClaudeSettingsView: View {
    @AppStorage(ClaudeSettings.modelKey) private var model = ClaudeSettings.defaultModel
    @AppStorage(ClaudeSettings.effortKey) private var effort = ClaudeSettings.defaultEffort
    @AppStorage(ClaudeSettings.languageKey) private var language = ClaudeSettings.defaultLanguage()
    @AppStorage(ClaudeSettings.instructionsKey) private var instructions = ""
    @AppStorage(NoteAccess.key) private var access = NoteAccess.off

    var body: some View {
        Form {
            Section("Claude in Folio") {
                ClaudeKeyForm()
                Picker("Model", selection: $model) {
                    ForEach(ClaudeModel.allCases) { Text("\($0.label), \($0.hint)").tag($0) }
                }
                Picker("Thinking", selection: $effort) {
                    ForEach(ClaudeEffort.allCases) { Text($0.label).tag($0) }
                }
                Picker("Translate to", selection: $language) {
                    ForEach(ClaudeSettings.languages, id: \.self) { Text($0).tag($0) }
                }
                TextField(
                    "Instructions", text: $instructions, prompt: Text("Optional. For example: keep answers short."), axis: .vertical)
                    .lineLimit(1...4)
            }
            Section {
                Picker("Access to notes", selection: $access) {
                    ForEach(NoteAccess.allCases) { Text($0.label).tag($0) }
                }
                if access != .off {
                    LabeledContent("Claude Code") {
                        CopyButton(title: "Copy Command") { NoteAccess.terminalCommand() }
                    }
                    LabeledContent("Claude Desktop") {
                        CopyButton(title: "Copy Configuration") { NoteAccess.desktopConfiguration() }
                    }
                }
            } header: {
                Text("Folio in Claude Code and Claude Desktop")
            } footer: {
                Text("""
                    Lets them search and read your notes, passwords in them included. What they read is sent to Claude. Notes \
                    tagged #\(NoteAccess.privateTag) or in the trash stay hidden. Nothing can be deleted or replaced this way.
                    """)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Copies some text and says so for a moment.
private struct CopyButton: View {
    let title: String
    let text: () -> String
    @State private var isDone = false

    var body: some View {
        Button(isDone ? "Copied" : title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            isDone = true
        }
        .task(id: isDone) {
            guard isDone else { return }
            try? await Task.sleep(for: .seconds(2))
            isDone = false
        }
    }
}
