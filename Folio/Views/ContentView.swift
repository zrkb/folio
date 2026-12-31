import SwiftUI

struct ContentView: View {
    /// Strip at the top of the window that holds the traffic lights.
    private static let titleBarHeight: CGFloat = 40
    private static let sidebarWidth: CGFloat = 236
    private static let listWidths: ClosedRange<Double> = 260...480

    @Environment(LibraryModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @AppStorage(WindowPart.sidebarKey) private var showsSidebar = true
    @AppStorage(WindowPart.noteListKey) private var showsNoteList = true
    @AppStorage("noteListWidth") private var listWidth = 330.0

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            titleBar
            HStack(spacing: 0) {
                if showsSidebar { SidebarView().frame(width: Self.sidebarWidth) }
                panel
                    .padding(.leading, showsSidebar ? 0 : 6)
                    .padding([.trailing, .bottom], 6)
            }
        }
        .overlay { QuickPanelLayer() }
        .background(Color(\.sidebar))
        .ignoresSafeArea()
        .frame(minWidth: 900, minHeight: 480)
        .tint(Color(\.accent))
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        .onChange(of: model.searchFocusRequests) {
            showsSidebar = true
            showsNoteList = true
        }
        .onChange(of: model.listFocusRequests) { showsNoteList = true }
        .sheet(isPresented: Binding { model.importPhase != nil } set: { if !$0 { model.importPhase = nil } }) {
            ImportSheet()
        }
        .sheet(isPresented: Binding { model.exportProgress != nil } set: { if !$0 { model.exportTask?.cancel() } }) {
            if let progress = model.exportProgress { ExportProgressView(progress: progress) { model.exportTask?.cancel() } }
        }
        .alert("Something went wrong", isPresented: Binding { model.errorMessage != nil } set: { if !$0 { model.errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var titleBar: some View {
        HStack {
            Button("Toggle Sidebar", systemImage: "sidebar.left") { showsSidebar.toggle() }
                .buttonStyle(IconButtonStyle())
                .help(showsSidebar ? "Hide sidebar" : "Show sidebar")
            Spacer()
        }
        .padding(.leading, 84)
        // Level with the traffic lights.
        .padding(.bottom, 8)
        .frame(height: Self.titleBarHeight)
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    /// Note list and editor, inside one rounded frame.
    private var panel: some View {
        HStack(spacing: 0) {
            if showsNoteList {
                NoteListView().frame(width: listWidth)
                Color(\.separator)
                    .frame(width: 1)
                    .overlay { ResizeHandle(axis: .horizontal, size: $listWidth, range: Self.listWidths) }
                    .zIndex(1)
            }
            NoteDetailView()
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(\.panelBorder)) }
    }
}

struct ImportSheet: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.importPhase {
            case .reading(let completed, let total):
                Text("Importing from Evernote").font(.headline)
                ProgressView(value: Double(completed), total: Double(max(total, 1))) {
                    Text(total == 0 ? "Opening backup…" : "\(completed) of \(total) notes")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            case .finished(let report):
                Text("Import finished").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    row("Notes added", report.summary.added)
                    if report.summary.updated > 0 { row("Notes updated", report.summary.updated) }
                    if report.summary.skipped > 0 { row("Already in your library", report.summary.skipped) }
                    row("Attachments", report.attachmentCount)
                }
                if !report.failures.isEmpty {
                    Text("\(report.failures.count) notes could not be read").font(.subheadline.weight(.semibold))
                    ScrollView {
                        Text(report.failures.joined(separator: "\n"))
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 140)
                }
                HStack {
                    Spacer()
                    Button("Done") { model.importPhase = nil }
                        .keyboardShortcut(.defaultAction)
                }
            case nil:
                EmptyView()
            }
        }
        .padding(20)
        .frame(width: 360)
        .interactiveDismissDisabled()
    }

    private func row(_ label: String, _ value: Int) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value, format: .number).monospacedDigit()
        }
    }
}
