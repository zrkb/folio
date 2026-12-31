import Foundation
import Testing
@testable import Folio

@MainActor
struct MCPTests {
    private final class Settings { var access = NoteAccess.edit }

    private let library: TemporaryLibrary
    private let database: NoteDatabase
    private let settings = Settings()
    private let model: LibraryModel
    private let undoManager = UndoManager()
    private let server: MCPServer

    init() throws {
        library = try TemporaryLibrary()
        try library.location.prepare()
        database = try NoteDatabase(url: library.location.database)
        let defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        let model = try LibraryModel(location: library.location, defaults: defaults)
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        self.model = model
        let access = { [settings] in settings.access }
        let app = NoteTools(location: library.location, access: access)
        server = MCPServer(tools: NoteTools(location: library.location, access: access) { try app.run($0, in: model) })
    }

    /// Adds a note like the person would, and leaves it open.
    private func addNote(_ title: String, body: String = "text") throws -> String {
        model.createNote()
        model.updateContent(title: title, body: body)
        model.saveNow()
        return try #require(model.currentNote?.id)
    }

    private func body(_ id: String) throws -> String? { try database.note(id: id)?.body }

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
        #expect(tools.compactMap { $0["name"]?.string } == [
            "search_notes", "read_note", "list_notebooks", "open_note", "create_note", "append_to_note", "create_notebook",
            "edit_note", "update_note",
        ])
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
        #expect(try send("tools/list")?["result"]?["tools"]?.array?.count == 9)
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
        for tool in ["search_notes", "list_notebooks", "read_note", "open_note", "create_note", "edit_note"] {
            let result = try call(tool, ["query": "secret"])
            #expect(result.isError && !result.text.contains("Trip"))
        }
        settings.access = .read
        #expect(try call("search_notes", ["query": "secret"]).text.contains("Trip"))
        #expect(try call("create_note", ["title": "a", "text": "b"]).isError)
        #expect(try send("tools/list", modern())?["result"]?["tools"]?.array?.count == 4)
        settings.access = .add
        #expect(try call("edit_note", ["id": "x", "old_text": "a", "new_text": "b"]).text.contains(NoteAccess.edit.label))
        #expect(try send("tools/list", modern())?["result"]?["tools"]?.array?.count == 7)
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
            #expect(try call("edit_note", ["id": .string(note.id), "old_text": "pin", "new_text": "x"]).isError)
            #expect(try call("update_note", ["id": .string(note.id), "title": "x"]).isError)
            #expect(try call("open_note", ["id": .string(note.id)]).isError)
            let stored = try database.note(id: note.id)
            #expect(stored?.title == note.title && stored?.body == note.body)
        }
        model.reload()
        model.selectedNoteIDs = [tagged.id]
        let open = try call("read_note")
        #expect(open.isError && !open.text.contains("Bank"))
        #expect(!undoManager.canUndo)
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
        #expect(read.text.hasPrefix("# Trip\nID: \(note.id) · Notebook: Travel") && read.text.hasSuffix("Pack the **bags**"))
        #expect(try call("list_notebooks").text == "- Travel (1 note)")
    }

    // MARK: Changes

    @Test func notesAreAddedWithoutLeavingTheOpenOne() throws {
        let open = try addNote("Open")
        #expect(try !call("create_note", ["title": "New\nline", "text": "Hello #tag"]).isError)
        let note = try #require(try database.allNotes().first { $0.id != open })
        #expect(note.title == "New line")
        #expect(model.currentNote?.id == open && model.notes.count == 2)
        #expect(try !call("append_to_note", ["id": .string(note.id), "text": "- [ ] more"]).isError)
        #expect(try body(note.id) == "Hello #tag\n\n- [ ] more")
        #expect(try database.summaries(in: .openTasks, search: "", sort: .updated).count == 1)
        #expect(try call("append_to_note", ["id": .string(note.id)]).isError)

        undoManager.undo()
        #expect(try body(note.id) == "Hello #tag")
        undoManager.undo()
        #expect(try body(note.id) == nil)
    }

    /// The note may have text that is not saved yet.
    @Test(arguments: [false, true]) func openNoteIsChangedInPlace(isTyping: Bool) throws {
        let id = try addNote("Trip", body: "One")
        if isTyping { model.updateContent(title: "Trip!", body: "Zero One") }
        let before = isTyping ? "Zero One" : "One"

        #expect(try !call("append_to_note", ["id": .string(id), "text": "Two"]).isError)
        #expect(model.currentNote?.body == before + "\n\nTwo")
        #expect(try body(id) == before + "\n\nTwo")
        #expect(model.currentNote?.title == (isTyping ? "Trip!" : "Trip"))

        undoManager.undo()
        #expect(model.currentNote?.body == before)
        undoManager.redo()
        #expect(model.currentNote?.body == before + "\n\nTwo")
    }

    @Test func onlyOnePassageIsReplaced() throws {
        let id = try addNote("List", body: "- [ ] milk\n- [ ] bread\n- [ ] milk rice")
        func replace(_ old: String, _ new: JSONValue) throws -> (text: String, isError: Bool) {
            try call("edit_note", ["id": .string(id), "old_text": .string(old), "new_text": new])
        }
        #expect(try !replace("- [ ] bread", "- [x] bread").isError)
        #expect(try body(id) == "- [ ] milk\n- [x] bread\n- [ ] milk rice")
        #expect(try replace("- [ ] milk", "").text.contains("2 times"))
        #expect(try replace("- [ ] eggs", "").isError)
        #expect(try replace("bread", .null).isError)
        #expect(try !replace("\n- [ ] milk rice", "").isError)
        #expect(try body(id) == "- [ ] milk\n- [x] bread")
        undoManager.undo()
        undoManager.undo()
        #expect(try body(id) == "- [ ] milk\n- [ ] bread\n- [ ] milk rice")
    }

    @Test func notesAreRenamedMovedAndPinnedInOneStep() throws {
        let id = try addNote("Draft")
        #expect(try !call("create_notebook", ["name": "Travel"]).isError)
        #expect(try call("create_notebook", ["name": "travel"]).isError)
        #expect(model.sidebarSelection == .allNotes)
        #expect(try !call("update_note", ["id": .string(id), "title": "Trip", "notebook": "travel", "pinned": true]).isError)
        let changed = try #require(try database.note(id: id))
        #expect(changed.title == "Trip" && changed.isPinned && changed.notebookID == model.notebooks.first?.id)
        #expect(try call("update_note", ["id": .string(id), "title": "Trip"]).text.contains("already"))
        #expect(try call("update_note", ["id": .string(id), "notebook": "Nope"]).isError)

        undoManager.undo()
        let restored = try #require(try database.note(id: id))
        #expect(restored.title == "Draft" && !restored.isPinned && restored.notebookID == nil)
        undoManager.redo()
        #expect(try !call("update_note", ["id": .string(id), "notebook": ""]).isError)
        #expect(try database.note(id: id)?.notebookID == nil)
        #expect(try database.note(id: id)?.isPinned == true)
    }

    @Test func notesAreShownUnlessThePersonIsTyping() throws {
        let first = try addNote("First"), second = try addNote("Second", body: "text")
        #expect(try call("read_note").text.hasPrefix("# Second\nID: \(second)"))
        #expect(try !call("open_note", ["id": .string(first)]).isError)
        #expect(model.currentNote?.id == first && model.noteAwaitingFocus != first)

        model.updateContent(title: "First", body: "typed", edit: TextEdit(isTyping: true))
        #expect(try call("open_note", ["id": .string(second)]).isError)
        #expect(model.currentNote?.id == first)
        #expect(try !call("open_note", ["id": .string(first)]).isError)
    }

    // MARK: Between the server and the app

    @Test func callsReachTheApp() async throws {
        let location = library.location
        let listener = AppLinkListener(location: location) { call in
            guard call.tool == "read_note" else { throw NoteTools.Failure(message: "No “\(call.tool)”") }
            return call.arguments?["id"]?.string ?? ""
        }
        #expect(listener != nil)
        func send(_ tool: String) async throws -> String {
            try await Task.detached { try AppLink.send(ToolCall(tool: tool, arguments: ["id": "ñ\n1"]), to: location) }.value
        }
        #expect(try await send("read_note") == "ñ\n1")
        let failure = await #expect(throws: NoteTools.Failure.self) { try await send("other") }
        #expect(failure?.message == "No “other”")
        withExtendedLifetime(listener) {}
    }

    /// The app undoes together what happened during one event, and each call has to be an event of its own.
    @Test func eachCallIsUndoneOnItsOwnInTheApp() async throws {
        undoManager.groupsByEvent = true
        let id = try addNote("Trip", body: "One"), location = library.location
        let tools = NoteTools(location: location, access: { .edit })
        let listener = AppLinkListener(location: location) { [model] in try tools.run($0, in: model) }
        for text in ["Two", "Three"] {
            let call = ToolCall(tool: "append_to_note", arguments: ["id": .string(id), "text": .string(text)])
            _ = try await Task.detached { try AppLink.send(call, to: location) }.value
        }
        #expect(try body(id) == "One\n\nTwo\n\nThree")
        undoManager.undo()
        #expect(try body(id) == "One\n\nTwo")
        undoManager.undo()
        #expect(try body(id) == "One")
        withExtendedLifetime(listener) {}
    }

    @Test func jsonKeepsItsShape() throws {
        let text = #"{"a":[1,2.5,true,null,"x/y"],"b":{"c":"é"}}"#
        #expect(String(decoding: try JSONValue(parsing: Data(text.utf8)).data(), as: UTF8.self) == text)
    }

    @Test func setupTextsPointToTheApp() {
        let path = "/Users/me/It's here/Folio"
        #expect(NoteAccess.terminalCommand(executable: path) == #"claude mcp add --scope user folio -- '/Users/me/It'\''s here/Folio' --mcp"#)
    }
}
