import Foundation
import Testing
@testable import Folio

@MainActor
struct MCPTests {
    private final class Settings { var access = NoteAccess.add, changes = 0 }

    private let library: TemporaryLibrary
    private let database: NoteDatabase
    private let settings = Settings()
    private let server: MCPServer

    init() throws {
        library = try TemporaryLibrary()
        try library.location.prepare()
        database = try NoteDatabase(url: library.location.database)
        server = MCPServer(tools: NoteTools(
            location: library.location, access: { [settings] in settings.access }, didChange: { [settings] _ in settings.changes += 1 }))
    }

    private func send(_ method: String, _ parameters: JSONValue? = nil, id: JSONValue? = 1) throws -> JSONValue? {
        var message: JSONValue = ["jsonrpc": "2.0", "method": .string(method)]
        message["id"] = id
        message["params"] = parameters
        return try server.response(to: message.data()).map { try JSONValue(parsing: $0) }
    }

    private func modern(_ parameters: JSONValue = [:], version: String = MCPServer.version) -> JSONValue {
        var parameters = parameters
        parameters["_meta"] = [
            "io.modelcontextprotocol/protocolVersion": .string(version), "io.modelcontextprotocol/clientCapabilities": [:],
        ]
        return parameters
    }

    private func call(_ tool: String, _ arguments: JSONValue = [:]) throws -> (text: String, isError: Bool) {
        let result = try send("tools/call", modern(["name": .string(tool), "arguments": arguments]))?["result"]
        return (result?["content"]?.array?.first?["text"]?.string ?? "", result?["isError"] == true)
    }

    // MARK: Protocol

    @Test func currentVersion() throws {
        let discovered = try #require(try send("server/discover", modern())?["result"])
        #expect(discovered["supportedVersions"] == ["2026-07-28"])
        #expect(discovered["resultType"] == "complete")
        #expect(discovered["capabilities"]?["tools"] != nil)
        #expect(discovered["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "folio")

        let tools = try #require(try send("tools/list", modern())?["result"]?["tools"]?.array)
        #expect(tools.compactMap { $0["name"]?.string } == ["search_notes", "read_note", "list_notebooks", "create_note", "append_to_note"])
        #expect(tools.allSatisfy { $0["inputSchema"]?["type"] == "object" })

        let unsupported = try send("tools/list", modern(version: "1900-01-01"))?["error"]
        #expect(unsupported?["code"] == -32022)
        #expect(unsupported?["data"]?["supported"] == ["2026-07-28"])
        #expect(try send("server/discover")?["error"]?["code"] == -32602)
        #expect(try send("tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]])?["error"]?["code"] == -32602)
    }

    @Test func versionsThatInitialize() throws {
        #expect(try send("initialize", ["protocolVersion": "2025-06-18"])?["result"]?["protocolVersion"] == "2025-06-18")
        #expect(try send("initialize", ["protocolVersion": "2020-01-01"])?["result"]?["protocolVersion"] == "2025-11-25")
        #expect(try send("notifications/initialized", id: nil) == nil)
        #expect(try send("ping", id: "a") == ["jsonrpc": "2.0", "id": "a", "result": [:]])
        #expect(try send("tools/list")?["result"]?["tools"]?.array?.count == 5)
        #expect(try send("tools/call", ["name": "list_notebooks"])?["result"]?["isError"] == false)
        #expect(try send("nothing")?["error"]?["code"] == -32601)
        #expect(try send("tools/call", ["name": "delete_note"])?["error"]?["code"] == -32602)
    }

    @Test func messagesThatAreNotRequests() throws {
        #expect(server.response(to: Data("{".utf8)).map { String(decoding: $0, as: UTF8.self).contains("-32700") } == true)
        #expect(server.response(to: Data("[]".utf8)).map { String(decoding: $0, as: UTF8.self).contains("-32600") } == true)
        #expect(server.response(to: Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8)) == nil)
        let answer = try #require(server.response(to: Data(#"{"jsonrpc":"2.0","id":1,"method":"server/discover"}"#.utf8)))
        #expect(!answer.contains(UInt8(ascii: "\n")))
    }

    // MARK: Notes

    @Test func nothingIsSharedUntilItIsAllowed() throws {
        #expect(NoteAccess(rawValue: UserDefaults(suiteName: UUID().uuidString)?.string(forKey: NoteAccess.key) ?? "") == nil)
        try database.createNote(title: "Trip", body: "secret", notebookID: nil)
        settings.access = .off
        for tool in ["search_notes", "list_notebooks", "read_note", "create_note"] {
            let result = try call(tool, ["query": "secret"])
            #expect(result.isError && !result.text.contains("Trip"))
        }
        settings.access = .read
        #expect(try call("search_notes", ["query": "secret"]).text.contains("Trip"))
        #expect(try call("create_note", ["title": "a", "text": "b"]).isError)
        #expect(try send("tools/list", modern())?["result"]?["tools"]?.array?.count == 3)
        #expect(try database.allNotes().count == 1)
    }

    @Test func privateAndTrashedNotesStayHidden() throws {
        let tagged = try database.createNote(title: "Bank", body: "pin 1 #private", notebookID: nil)
        let nested = try database.createNote(title: "Safe", body: "pin 2 #Private/home", notebookID: nil)
        let trashed = try database.createNote(title: "Old", body: "pin 3", notebookID: nil)
        try database.apply(.setPlacements([NotePlacement(id: trashed.id, isPinned: false, trashedAt: .now)]))
        #expect(try call("search_notes", ["query": "pin"]).text == "No notes found.")
        for note in [tagged, nested, trashed] {
            #expect(try call("read_note", ["id": .string(note.id)]).isError)
            #expect(try call("append_to_note", ["id": .string(note.id), "text": "x"]).isError)
        }
        #expect(settings.changes == 0)
    }

    @Test func notesAreFoundAndRead() throws {
        let notebook = StoredNotebook(id: "n", name: "Travel", createdAt: .now, sourceID: nil, noteIDs: [])
        try database.apply(.insertNotebook(notebook))
        let note = try database.createNote(title: "Trip", body: "Pack the **bags**", notebookID: "n")
        try database.createNote(title: "Bags", body: "leather", notebookID: nil)
        let found = try call("search_notes", ["query": "bag", "notebook": "travel"])
        #expect(found.text.contains(note.id) && !found.text.contains("leather"))
        #expect(try call("search_notes", ["limit": 1]).text.contains("1 more notes match"))
        #expect(try call("search_notes", ["notebook": "Nope"]).isError)
        let read = try call("read_note", ["id": .string(note.id)])
        #expect(read.text.hasPrefix("# Trip\nNotebook: Travel") && read.text.hasSuffix("Pack the **bags**"))
        #expect(try call("list_notebooks").text == "- Travel (1 note)")
    }

    @Test func notesAreAddedButNeverReplaced() throws {
        #expect(try !call("create_note", ["title": "New\nline", "text": "Hello #tag"]).isError)
        let note = try #require(try database.allNotes().first)
        #expect(note.title == "New line")
        #expect(try !call("append_to_note", ["id": .string(note.id), "text": "- [ ] more"]).isError)
        #expect(try database.note(id: note.id)?.body == "Hello #tag\n\n- [ ] more")
        #expect(try database.summaries(in: .openTasks, search: "", sort: .updated).count == 1)
        #expect(settings.changes == 2)
        #expect(try call("append_to_note", ["id": .string(note.id)]).isError)
    }

    /// The app has the note open, maybe with text that is not saved yet, while Claude Code adds to it.
    @Test(arguments: [false, true]) func openNoteGetsWhatWasAdded(isTyping: Bool) throws {
        let defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        let model = try LibraryModel(location: library.location, defaults: defaults)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        model.createNote()
        model.updateContent(title: "Trip", body: "One")
        model.saveNow()
        let id = try #require(model.currentNote?.id)
        if isTyping { model.updateContent(title: "Trip!", body: "Zero One") }

        #expect(try !call("append_to_note", ["id": .string(id), "text": "Two"]).isError)
        model.libraryDidChangeOutside()
        let expected = isTyping ? "Zero One\n\nTwo" : "One\n\nTwo"
        #expect(model.currentNote?.body == expected)
        #expect(try database.note(id: id)?.body == expected)
        #expect(try database.note(id: id)?.title == (isTyping ? "Trip!" : "Trip"))

        undoManager.undo()
        #expect(model.currentNote?.body == (isTyping ? "Zero One" : "One"))
        undoManager.redo()
        #expect(model.currentNote?.body == expected)
        model.libraryDidChangeOutside()
        #expect(model.currentNote?.body == expected, "The same text is not added twice")
    }

    @Test func setupTextsPointToTheApp() throws {
        let path = "/Users/me/It's here/Folio"
        #expect(NoteAccess.terminalCommand(executable: path) == #"claude mcp add --scope user folio -- '/Users/me/It'\''s here/Folio' --mcp"#)
        let configuration = try JSONValue(parsing: Data(NoteAccess.desktopConfiguration(executable: path).utf8))
        #expect(configuration["mcpServers"]?["folio"]?["command"] == .string(path))
        #expect(configuration["mcpServers"]?["folio"]?["args"] == ["--mcp"])
    }
}
