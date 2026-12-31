import SwiftUI

/// Buttons of the format bar chosen by the user.
struct FormatBarButtons: RawRepresentable, Equatable {
    static let key = "formatBarButtons"

    /// In the order the bar shows them.
    static let choices: [[AppCommand]] = [
        [.bold, .italic, .underline, .strikethrough, .highlight, .code, .link],
        [.heading1, .heading2, .heading3],
        [.bulletedList, .numberedList, .checklist, .quote],
        [.insertTable, .insertCodeBlock, .insertDivider, .insertAttachment],
        [.toggleTask, .moveLineUp, .moveLineDown],
    ]
    static let standard = FormatBarButtons(commands: Set(choices[0] + choices[2]))

    var commands: Set<AppCommand>

    init(commands: Set<AppCommand>) {
        self.commands = commands
    }

    init?(rawValue: String) {
        commands = Set(rawValue.split(separator: " ").compactMap { AppCommand(rawValue: String($0)) })
    }

    var rawValue: String { commands.map(\.rawValue).sorted().joined(separator: " ") }

    var groups: [[AppCommand]] { Self.choices.map { $0.filter(commands.contains) }.filter { !$0.isEmpty } }

    subscript(command: AppCommand) -> Bool {
        get { commands.contains(command) }
        set { if newValue { commands.insert(command) } else { commands.remove(command) } }
    }
}

/// Row of formatting buttons above the note.
struct FormatBar: View {
    @Environment(LibraryModel.self) private var model
    @AppStorage(FormatBarButtons.key) private var buttons = FormatBarButtons.standard
    @AppStorage(WindowPart.formatBarKey) private var isVisible = true
    let proxy: EditorProxy

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                insertMenu
                separator
                item("Undo", "arrow.uturn.backward", Selector(("undo:")))
                item("Redo", "arrow.uturn.forward", Selector(("redo:")))
                separator
                Menu("Text Style", systemImage: "textformat.size") {
                    ForEach([AppCommand.heading1, .heading2, .heading3, .body], content: button)
                }
                .iconMenu()
                .help("Text style")
                ForEach(buttons.groups, id: \.self) { group in
                    separator
                    ForEach(group, content: button)
                }
                if proxy.isInTable {
                    separator
                    tableMenu
                }
            }
            .buttonStyle(IconButtonStyle())
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
        }
        .scrollIndicators(.never)
        .frame(height: 38)
        .overlay(alignment: .bottom) { Color(\.separator).frame(height: 1) }
        .contextMenu {
            FormatBarChoices(buttons: $buttons)
            Divider()
            Button("Use Default Buttons") { buttons = .standard }.disabled(buttons == .standard)
            Button("Hide Format Bar") { isVisible = false }
        }
    }

    private var insertMenu: some View {
        Menu {
            ForEach([AppCommand.insertAttachment, .checklist, .insertTable, .insertCodeBlock, .insertDivider], content: button)
        } label: {
            label("Insert", "plus.circle.fill")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var tableMenu: some View {
        Menu {
            ForEach(TableAction.menuGroups, id: \.self) { group in
                Section {
                    ForEach(group, id: \.self) { action in
                        Button(action.title, systemImage: action.systemImage) { proxy.perform(action) }
                    }
                }
            }
        } label: {
            label("Table", "tablecells")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Change this table")
    }

    private func label(_ title: String, _ systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color(\.link))
            .padding(.horizontal, 6)
    }

    private var separator: some View {
        Color(\.separator).frame(width: 1, height: 18).padding(.horizontal, 5)
    }

    private func button(_ command: AppCommand) -> some View {
        let shortcut = ShortcutSettings.shared[command].map { " (\($0.label))" } ?? ""
        return Button(command.title, systemImage: command.systemImage) { model.perform(command) }
            .help(command.title + shortcut)
    }

    private func item(_ title: String, _ systemImage: String, _ action: Selector) -> some View {
        Button(title, systemImage: systemImage) { proxy.perform(action) }
            .help(title)
    }
}

/// A checkbox for every button the bar can have.
struct FormatBarChoices: View {
    @Binding var buttons: FormatBarButtons

    var body: some View {
        ForEach(FormatBarButtons.choices, id: \.self) { group in
            Section {
                ForEach(group) { command in
                    Toggle(command.title, systemImage: command.systemImage, isOn: $buttons[command])
                }
            }
        }
    }
}
