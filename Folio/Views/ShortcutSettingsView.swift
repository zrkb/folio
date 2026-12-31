import SwiftUI

/// List of every command, where its shortcut can be changed.
struct ShortcutSettingsView: View {
    @State private var search = ""
    @State private var recorded: AppCommand?
    @State private var message: String?
    private var settings: ShortcutSettings { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Find a command", text: $search).textFieldStyle(.roundedBorder)
            List {
                ForEach(AppCommand.Group.allCases, id: \.self) { group in
                    let commands = matches(in: group)
                    if !commands.isEmpty {
                        Section(group.rawValue) { ForEach(commands, content: row) }
                    }
                }
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds()
            HStack {
                Text(message ?? "Click a shortcut and press the new keys. ⌫ removes it.")
                    .font(.callout)
                    .foregroundStyle(message == nil ? Color.secondary : Color(\.text))
                Spacer()
                Button("Restore Defaults") {
                    settings.restoreDefaults()
                    message = nil
                }
                .disabled(!settings.isCustomized)
            }
        }
        .padding(20)
        .frame(height: 520)
    }

    private func matches(in group: AppCommand.Group) -> [AppCommand] {
        let match = TextMatch(search)
        return AppCommand.allCases.filter { command in
            command.group == group && (match.isEmpty || match.score(command.title, allowsGaps: false) != nil)
        }
    }

    private func row(_ command: AppCommand) -> some View {
        HStack {
            Label(command.title, systemImage: command.systemImage)
            Spacer()
            ShortcutRecorder(shortcut: settings[command], isRecording: recorded == command) {
                recorded = recorded == command ? nil : command
            } onRecord: { shortcut in
                recorded = nil
                set(shortcut, for: command)
            }
        }
    }

    private func set(_ shortcut: Shortcut?, for command: AppCommand) {
        if let shortcut, shortcut.isReserved {
            message = "\(shortcut.label) is used by the system."
            return
        }
        let previous = AppCommand.allCases.first { $0 != command && shortcut != nil && settings[$0] == shortcut }
        settings.set(shortcut, for: command)
        message = previous.map { "\(shortcut?.label ?? "") was the shortcut of “\($0.title)”, which has none now." }
    }
}

/// Button that shows a shortcut and, after a click, waits for the new one.
private struct ShortcutRecorder: View {
    private static let escape: UInt16 = 53
    private static let delete: UInt16 = 51

    let shortcut: Shortcut?
    let isRecording: Bool
    let onClick: () -> Void
    /// Receives `nil` to leave the command without a shortcut.
    let onRecord: (Shortcut?) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button(action: onClick) {
            Text(isRecording ? "Press keys…" : shortcut?.label ?? "None")
                .monospacedDigit()
                .foregroundStyle(isRecording ? Color(\.accent) : shortcut == nil ? Color(\.faint) : Color(\.text))
                .frame(minWidth: 86)
                .padding(.vertical, 3)
                .background(Color(\.hover), in: .rect(cornerRadius: 5))
                .overlay { if isRecording { RoundedRectangle(cornerRadius: 5).strokeBorder(Color(\.accent)) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Press the new shortcut" : "Shortcut: \(shortcut?.label ?? "none")")
        .onChange(of: isRecording) { if isRecording { start() } else { stop() } }
        .onDisappear(perform: stop)
    }

    private func start() {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == Self.escape {
                onClick()
            } else if event.keyCode == Self.delete, flags.isEmpty {
                onRecord(nil)
            } else if let shortcut = Shortcut(event: event) {
                onRecord(shortcut)
            } else {
                NSSound.beep()
            }
            // Nothing else gets the keys while recording.
            return nil
        }
    }

    private func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }
}
