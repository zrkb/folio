import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Appearance", systemImage: "paintpalette") { AppearanceSettings() }
            Tab("Shortcuts", systemImage: "keyboard") { ShortcutSettingsView() }
            Tab("Apps", systemImage: "app.connected.to.app.below.fill") { AgentSettingsView() }
            Tab("Library", systemImage: "books.vertical") { LibrarySettings() }
        }
        .frame(width: 520)
        .tint(Color(\.accent))
    }
}

private struct GeneralSettings: View {
    @AppStorage(CopyFormat.key) private var copyFormat = CopyFormat.clean
    @AppStorage(LibraryModel.opensInReadingViewKey) private var opensInReadingView = false
    @AppStorage(EditorOptions.showsAllSyntaxKey) private var showsAllSyntax = false
    @AppStorage(EditorOptions.checksSpellingKey) private var checksSpelling = true
    @AppStorage(WindowPart.formatBarKey) private var showsFormatBar = true
    @AppStorage(FormatBarButtons.key) private var buttons = FormatBarButtons.standard
    @AppStorage(WindowPart.tasksKey) private var hasTasks = true
    @AppStorage(WindowPart.pinnedKey) private var hasPinned = true
    @AppStorage(WindowPart.tagSectionKey) private var hasTags = true
    @AppStorage(WindowPart.countsKey) private var hasCounts = true

    var body: some View {
        Form {
            Section("Editor") {
                Picker("When copying", selection: $copyFormat) {
                    ForEach(CopyFormat.allCases) { Text($0.label).tag($0) }
                }
                Picker("Open notes in", selection: $opensInReadingView) {
                    Text("Editor").tag(false)
                    Text("Reading view").tag(true)
                }
                Picker("Markdown symbols", selection: $showsAllSyntax) {
                    Text("Only on the line being edited").tag(false)
                    Text("Always visible").tag(true)
                }
                Toggle("Check spelling while typing", isOn: $checksSpelling)
            }
            Section("Format bar") {
                Toggle("Show the format bar", isOn: $showsFormatBar)
                LabeledContent("Buttons") {
                    Menu("\(buttons.commands.count) shown") { FormatBarChoices(buttons: $buttons) }.fixedSize()
                    Button("Default") { buttons = .standard }.disabled(buttons == .standard)
                }
                .disabled(!showsFormatBar)
            }
            Section("Sidebar") {
                Toggle("To-Do", isOn: $hasTasks)
                Toggle("Pinned", isOn: $hasPinned)
                Toggle("Tags", isOn: $hasTags)
                Toggle("Number of notes", isOn: $hasCounts)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AccentPicker: View {
    var body: some View {
        LabeledContent("Accent") {
            HStack(spacing: 8) {
                ForEach(AccentChoice.allCases) { choice in
                    let isSelected = LookSettings.shared.accent == choice
                    Button { LookSettings.shared.accent = choice } label: {
                        Circle()
                            .fill(Color(nsColor: Palette.dynamic(choice.accent)))
                            .frame(width: 18, height: 18)
                            .padding(3)
                            .overlay { if isSelected { Circle().strokeBorder(Color(\.mutedText), lineWidth: 1.5) } }
                    }
                    .buttonStyle(.plain)
                    .help(choice.label)
                    .accessibilityLabel(choice.label)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

private struct AppearanceSettings: View {
    @Typography private var theme
    @AppStorage(InterfaceMetrics.key) private var interfaceSize = Typography.defaultInterfaceSize
    @AppStorage(AppearancePreference.key) private var appearance = AppearancePreference.system
    @AppStorage(ListOptions.previewLinesKey) private var previewLines = ListOptions.defaultPreviewLines
    @AppStorage(ListOptions.showsThumbnailsKey) private var showsThumbnails = true

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearancePreference.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                AccentPicker()
            }
            Section("Fonts") {
                FontPicker(title: "Text", choice: $theme.textFont)
                FontPicker(title: "Headings", choice: $theme.headingFont)
                FontPicker(title: "Code", choice: $theme.codeFont)
            }
            Section("Editor") {
                slider("Font size", $theme.fontSize, 11...28, step: 1) { "\(Int($0)) pt" }
                slider("Line height", $theme.lineHeight, 1...2, step: 0.05) { String(format: "%.2f", $0) }
                slider("Paragraph spacing", $theme.paragraphSpacing, 0...1.5, step: 0.1) { String(format: "%.1f", $0) }
                slider("Line width", $theme.columnWidth, 480...1100, step: 20) { "\(Int($0)) pt" }
            }
            Section("Sidebar and note list") {
                slider("Font size", interfaceSizeBinding, 11...18, step: 1) { "\(Int($0)) pt" }
                Picker("Preview", selection: $previewLines) {
                    ForEach(Array(ListOptions.previewLines), id: \.self) { count in
                        Text(count == 0 ? "None" : count == 1 ? "1 line" : "\(count) lines").tag(count)
                    }
                }
                Toggle("Show images", isOn: $showsThumbnails)
            }
            Button("Restore Defaults") {
                theme = EditorTheme()
                interfaceSize = Typography.defaultInterfaceSize
                previewLines = ListOptions.defaultPreviewLines
                showsThumbnails = true
                LookSettings.shared.accent = .standard
            }
            .disabled(isStandard)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: appearance) { appearance.apply() }
    }

    private var isStandard: Bool {
        theme == EditorTheme() && interfaceSize == Typography.defaultInterfaceSize && showsThumbnails
            && previewLines == ListOptions.defaultPreviewLines && LookSettings.shared.accent == .standard
    }

    private var interfaceSizeBinding: Binding<CGFloat> {
        Binding<CGFloat>(get: { CGFloat(interfaceSize) }, set: { newValue in interfaceSize = Double(newValue) })
    }

    /// Rounds by hand, because a slider with a step draws a tick for every value.
    private func rounded(_ value: Binding<CGFloat>, to step: CGFloat) -> Binding<CGFloat> {
        Binding<CGFloat>(
            get: { value.wrappedValue },
            set: { newValue in value.wrappedValue = (newValue / step).rounded() * step })
    }

    private func slider(
        _ title: String, _ value: Binding<CGFloat>, _ range: ClosedRange<CGFloat>, step: CGFloat, format: (CGFloat) -> String
    ) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: rounded(value, to: step), in: range)
                    .labelsHidden()
                    .accessibilityLabel(title)
                Text(format(value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }
}

private struct FontPicker: View {
    let title: String
    @Binding var choice: FontChoice

    var body: some View {
        Picker(title, selection: $choice) {
            ForEach(FontChoice.systemChoices) { Text($0.label).tag($0) }
            Divider()
            ForEach(FontChoice.installedChoices) { Text($0.label).tag($0) }
        }
    }
}

private struct LibrarySettings: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        Form {
            LabeledContent("Location") {
                Text(model.location.root.path(percentEncoded: false))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            LabeledContent("Latest backup", value: model.latestBackup?.lastPathComponent ?? "None yet")
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.location.database]) }
                Button("Back Up Now") { model.backUpNow() }
            }
            Text("A backup is made every day you use Folio. The last \(BackupManager.retainedCount) are kept.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
