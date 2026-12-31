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
                    ForEach(AgentApp.allCases.filter { $0.isPresent() }) { AgentAppRow(app: $0) }
                    LabeledContent("Claude Code") {
                        CopyButton(title: "Copy Command") { NoteAccess.terminalCommand() }
                    }
                }
            } header: {
                Text("Folio in Claude, ChatGPT and other apps")
            } footer: {
                Text("""
                    Lets the apps you connect search and read your notes, passwords in them included. What they read is sent to \
                    Anthropic or OpenAI. Notes tagged #\(NoteAccess.privateTag) or in the trash stay hidden. No note can be \
                    deleted this way, and ⌘Z takes back what they change. Restart them after you change the access.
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

/// Connects an app to the notes, or disconnects it.
private struct AgentAppRow: View {
    let app: AgentApp
    @State private var isConnected = false
    @State private var status: String?

    var body: some View {
        LabeledContent {
            Button(isConnected ? "Disconnect" : "Connect", action: toggle)
        } label: {
            Text(app.name)
            if let status { Text(status) }
        }
        .onAppear { attempt { status = try refresh() ? "Connected" : nil } }
    }

    private func toggle() {
        attempt {
            try app.setConnected(!isConnected)
            try refresh()
            status = "Restart it to finish."
        }
    }

    @discardableResult
    private func refresh() throws -> Bool {
        isConnected = try app.isConnected()
        return isConnected
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { status = error.localizedDescription }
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
