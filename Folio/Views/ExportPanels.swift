import SwiftUI

/// Asks where and how to export.
@MainActor
enum ExportPanels {
    static func export(_ notes: [Note], named name: String, from model: LibraryModel) {
        if notes.count > 1 { exportSeveral(notes, named: name, from: model) } else if let note = notes.first { export(note, from: model) }
    }

    private static var lastFormat: ExportFormat {
        get { UserDefaults.standard.string(forKey: ExportFormat.key).flatMap(ExportFormat.init) ?? .pdf }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: ExportFormat.key) }
    }

    private static func export(_ note: Note, from model: LibraryModel) {
        let panel = NSSavePanel()
        panel.prompt = "Export"
        panel.nameFieldStringValue = ExportPaths.fileName(note.title)
        panel.allowedContentTypes = ExportFormat.allCases.map(\.contentType)
        panel.showsContentTypes = true
        panel.currentContentType = lastFormat.contentType
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let format = ExportFormat.allCases.first { $0.contentType == panel.currentContentType } ?? lastFormat
        lastFormat = format
        model.export([note], as: format, to: file)
    }

    private static func exportSeveral(_ notes: [Note], named name: String, from model: LibraryModel) {
        let options = ExportOptions(format: lastFormat)
        let panel = NSOpenPanel()
        panel.message = "Choose where to save \(notes.count) notes"
        panel.prompt = "Export"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.accessoryView = NSHostingView(rootView: ExportOptionsView(options: options))
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        lastFormat = options.format
        model.exportTask = Task {
            let result = await model.export(
                notes, named: name, as: options.format, inOneFile: options.isOneFile, into: folder)
            if let result { NSWorkspace.shared.activateFileViewerSelecting([result]) }
        }
    }

    static func print(_ notes: [Note], from model: LibraryModel) {
        guard let document = model.printedDocument(of: notes) else { return }
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo.shared
        // The pages already have margins.
        info.topMargin = 0
        info.bottomMargin = 0
        info.leftMargin = 0
        info.rightMargin = 0
        guard let operation = document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return }
        operation.jobTitle = notes.count == 1 ? notes[0].title : "\(notes.count) notes"
        if let window = NSApp.mainWindow {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }
}

@Observable
private final class ExportOptions {
    var format: ExportFormat
    var isOneFile = false

    init(format: ExportFormat) {
        self.format = format
    }
}

private struct ExportOptionsView: View {
    @Bindable var options: ExportOptions

    var body: some View {
        Form {
            Picker("Format:", selection: $options.format) {
                ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            Picker("Create:", selection: $options.isOneFile) {
                Text("One file for each note").tag(false)
                Text("One file with all the notes").tag(true)
            }
            .fixedSize()
        }
        .padding(14)
    }
}

/// Shown while many notes are being exported.
struct ExportProgressView: View {
    let progress: LibraryModel.ExportProgress
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Exporting Notes").font(.headline)
            ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
            HStack {
                Text("\(progress.completed) of \(progress.total)").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
