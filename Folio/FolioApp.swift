import SwiftUI

@main
enum Launcher {
    static func main() {
        // Other apps start it like this to reach the notes. There is no window then.
        if CommandLine.arguments.contains(NoteAccess.argument) { MCPServer.run() } else { FolioApp.main() }
    }
}

struct FolioApp: App {
    /// `Folio -importEvernoteBackup <path>` imports a backup at launch.
    private static let importArgument = "importEvernoteBackup"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library: Result<LibraryModel, Error>

    init() {
        let library = Result { try MainActor.assumeIsolated { try LibraryModel(location: .standard) } }
        _library = State(initialValue: library)
        appDelegate.library = try? library.get()
    }

    var body: some Scene {
        Window("Folio", id: "main") {
            switch library {
            case .success(let model):
                ContentView()
                    .environment(model)
                    .task {
                        appDelegate.takeCalls()
                        if let path = UserDefaults.standard.string(forKey: Self.importArgument) {
                            await model.importEvernoteBackup(from: URL(filePath: path))
                        }
                    }
            case .failure(let error):
                ContentUnavailableView(
                    "Your library could not be opened",
                    systemImage: "exclamationmark.triangle",
                    description: Text("\(error.localizedDescription)\n\(LibraryLocation.standard.root.path(percentEncoded: false))")
                )
            }
        }
        .defaultSize(width: 1180, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands { AppCommands(model: try? library.get()) }

        Settings {
            if let model = try? library.get() {
                SettingsView().environment(model)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var library: LibraryModel?
    @MainActor private var listener: AppLinkListener?

    /// Lets `Folio --mcp` reach the notes. Starts with the window, because undo belongs to it.
    @MainActor func takeCalls() {
        guard listener == nil, let library else { return }
        let tools = NoteTools(location: library.location)
        listener = AppLinkListener(location: library.location) { try tools.run($0, in: library) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.string(forKey: AppearancePreference.key).flatMap(AppearancePreference.init)?.apply()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        library?.backUpIfNeeded()
    }

    func applicationDidResignActive(_ notification: Notification) {
        library?.saveNow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        library?.saveNow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
