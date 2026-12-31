import AppKit
import Testing
@testable import Folio

/// Answers requests like the API would, without a network. Each test uses its own host name.
private final class StubService: URLProtocol, @unchecked Sendable {
    struct Response {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
    }

    final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [Response]
        private var received: [URLRequest] = []

        init(_ responses: [Response]) { self.responses = responses }

        var requests: [URLRequest] { lock.withLock { received } }

        func next(_ request: URLRequest) -> Response {
            lock.withLock {
                received.append(request)
                return responses.count > 1 ? responses.removeFirst() : responses[0]
            }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var scripts: [String: Script] = [:]

    static func client(_ responses: Response...) -> (ClaudeClient, Script) {
        let host = UUID().uuidString.lowercased() + ".test", script = Script(responses)
        lock.withLock { scripts[host] = script }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubService.self]
        return (ClaudeClient(endpoint: URL(string: "https://\(host)/v1/messages")!, configuration: configuration, pause: { _ in }), script)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let script = Self.lock.withLock({ Self.scripts[url.host() ?? ""] }) else { return }
        let answer = script.next(request)
        if (300..<400).contains(answer.status), let location = answer.headers["location"].flatMap(URL.init) {
            let redirect = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: redirect)
        }
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func stream(_ events: String..., ended: Bool = true) -> String {
    (events + (ended ? [#"{"type":"message_stop"}"#] : [])).map { "event: x\ndata: \($0)\n\n" }.joined()
}

private func textEvents(_ parts: String...) -> [String] {
    [#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#]
        + parts.map { #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#($0)"}}"# }
        + [#"{"type":"content_block_stop","index":0}"#]
}

private func answer(_ text: String, stopReason: String = "end_turn") -> String {
    (textEvents(text) + [#"{"type":"message_delta","delta":{"stop_reason":"\#(stopReason)"}}"#, #"{"type":"message_stop"}"#])
        .map { "data: \($0)\n\n" }.joined()
}

struct ClaudeClientTests {
    private let request = ClaudeRequest(
        model: .opus, effort: .medium, system: "system", messages: [["role": "user", "content": "Hi"]])

    private func last(_ client: ClaudeClient) async throws -> ClaudeReply {
        var last = ClaudeReply()
        for try await reply in client.answer(request, key: "test-key") { last = reply }
        return last
    }

    private func failure(_ client: ClaudeClient) async -> ClaudeError? {
        do {
            _ = try await last(client)
            return nil
        } catch {
            return error as? ClaudeError
        }
    }

    @Test func requestHasWhatTheAPINeeds() throws {
        let body = request.body
        #expect(body["model"] == "claude-opus-5-6")
        #expect(body["stream"] == true)
        #expect(body["output_config"] == ["effort": "medium"])
        #expect(body["fallbacks"] == "default")
        for rejected in ["temperature", "top_p", "top_k", "thinking"] { #expect(body[rejected] == nil) }
        var haiku = request
        haiku.model = .haiku
        #expect(haiku.body["fallbacks"] == nil, "Haiku does not accept it")
    }

    @Test func jsonKeepsItsShape() throws {
        let text = #"{"a":[1,2.5,true,null,"x/y"],"b":{"c":"é"}}"#
        #expect(String(decoding: try JSONValue(parsing: Data(text.utf8)).data(), as: UTF8.self) == text)
    }

    @Test func answerArrivesInParts() async throws {
        let body = "event: ping\ndata: {\"type\":\"ping\"}\n\n: comment\n\ndata: {\"type\":\"new_kind\"}\n\n"
            + stream(textEvents("Hello", " wörld", "\\u2028ok")[0], textEvents("Hello")[1], textEvents(" wörld")[1], textEvents("\\u2028ok")[1])
        let (client, script) = StubService.client(.init(body: body))
        let reply = try await last(client)
        #expect(reply.text == "Hello wörld\u{2028}ok")
        #expect(reply.isComplete)
        let sent = try #require(script.requests.first)
        #expect(sent.value(forHTTPHeaderField: "x-api-key") == "test-key")
        #expect(sent.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    }

    @Test func busyServiceIsTriedAgain() async throws {
        let busy = StubService.Response(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"x"}}"#)
        let (client, script) = StubService.client(busy, busy, .init(body: answer("ok")))
        #expect(try await last(client).text == "ok")
        #expect(script.requests.count == 3)

        let (hopeless, attempts) = StubService.client(busy)
        #expect(await failure(hopeless)?.kind == .busy)
        #expect(attempts.requests.count == 3)
    }

    @Test func errorsThatWillNotPassAreNotRetried() async throws {
        let (client, script) = StubService.client(
            .init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#))
        #expect(await failure(client)?.kind == .invalidKey)
        #expect(script.requests.count == 1)

        let limit = StubService.Response(
            status: 429, headers: ["x-should-retry": "false"], body: #"{"type":"error","error":{"type":"rate_limit_error","message":"Spend limit"}}"#)
        let (limited, attempts) = StubService.client(limit)
        #expect(await failure(limited) == ClaudeError(kind: .busy, message: "Spend limit"))
        #expect(attempts.requests.count == 1)

        let (slow, waits) = StubService.client(.init(status: 429, headers: ["retry-after": "600"], body: "{}"))
        #expect(await failure(slow)?.kind == .busy)
        #expect(waits.requests.count == 1, "Nobody waits ten minutes looking at a note")
    }

    @Test func brokenStreamsAreErrors() async throws {
        let (cut, _) = StubService.client(.init(body: stream(textEvents("Half")[0], textEvents("Half")[1], ended: false)))
        #expect(await failure(cut) == .connectionLost)
        let (failed, script) = StubService.client(.init(
            body: stream(textEvents("Half")[0], #"{"type":"error","error":{"type":"overloaded_error","message":"x"}}"#)))
        #expect(await failure(failed)?.kind == .busy)
        #expect(script.requests.count == 1, "Not retried once it started")
    }

    @Test func keyDoesNotFollowRedirects() async throws {
        let (other, script) = StubService.client(.init(body: answer("stolen")))
        let (client, _) = StubService.client(.init(status: 307, headers: ["location": other.endpoint.absoluteString]))
        #expect(await failure(client) != nil)
        #expect(script.requests.isEmpty)
    }

    @Test func turnsGoBackAsTheyCame() throws {
        var reply = ClaudeReply()
        for event in [
            #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hi"}}"#,
        ] { try reply.apply(JSONValue(parsing: Data(event.utf8))) }
        #expect(reply.turn == ["role": "assistant", "content": "Hi"], "An answer that was cut goes back as text")
        try reply.apply(["type": "message_stop"])
        #expect(reply.turn == ["role": "assistant", "content": [
            ["type": "thinking", "thinking": "", "signature": "abc"], ["type": "text", "text": "Hi"],
        ]])
    }

    @Test func thinkingFromBeforeAFallbackIsDropped() throws {
        var reply = ClaudeReply()
        let blocks: [JSONValue] = [
            ["type": "thinking", "thinking": "", "signature": "first"], ["type": "fallback", "from": "a", "to": "b"],
            ["type": "thinking", "thinking": "", "signature": "second"], ["type": "text", "text": "Hi"],
        ]
        for block in blocks { try reply.apply(["type": "content_block_start", "content_block": block]) }
        try reply.apply(["type": "message_stop"])
        #expect(reply.turn?["content"] == .array(Array(blocks[1...])))
    }
}

@MainActor
struct ClaudeConversationTests {
    /// Answers the questions of a conversation with what the test says.
    private final class Service {
        var replies: [Result<ClaudeReply, ClaudeError>] = []
        var requests: [(system: String, messages: [JSONValue])] = []
        /// Leaves the answer without an end, as while it is being written.
        var isSlow = false

        func answer(_ system: String, _ messages: [JSONValue], _ settings: ClaudeSettings) -> ClaudeClient.Stream {
            requests.append((system, messages))
            let reply = replies.removeFirst()
            return ClaudeClient.Stream { continuation in
                switch reply {
                case .success(let reply):
                    continuation.yield(reply)
                    if !isSlow { continuation.finish() }
                case .failure(let error): continuation.finish(throwing: error)
                }
            }
        }
    }

    private let service = Service()
    private let conversation: ClaudeConversation
    private let settings = ClaudeSettings()
    private let context = ClaudeContext(title: "Trip", text: "Pack the bags")

    init() {
        conversation = ClaudeConversation { [service] in service.answer($0, $1, $2) }
    }

    private static func reply(_ text: String, stopReason: String = "end_turn", isComplete: Bool = true) throws -> ClaudeReply {
        var reply = ClaudeReply()
        try reply.apply(["type": "content_block_start", "content_block": ["type": "text", "text": .string(text)]])
        try reply.apply(["type": "message_delta", "delta": ["stop_reason": .string(stopReason)]])
        if isComplete { try reply.apply(["type": "message_stop"]) }
        return reply
    }

    @Test func noteIsSentOnceAndHistoryOnlyGrows() async throws {
        service.replies = try [.success(Self.reply("One")), .success(Self.reply("Two")), .success(Self.reply("Three"))]
        conversation.ask("First?", about: context, settings: settings)
        #expect(conversation.isRunning)
        await conversation.finish()
        conversation.ask("Second?", about: context, settings: settings)
        await conversation.finish()
        var changed = context
        changed.text = "Pack everything"
        conversation.ask("Third?", about: changed, settings: settings)
        await conversation.finish()

        #expect(conversation.turns.map(\.answer) == ["One", "Two", "Three"])
        let sent = service.requests.map(\.messages)
        #expect(sent.map(\.count) == [1, 3, 5])
        #expect(Array(sent[2][..<3]) == sent[1] && Array(sent[1][..<1]) == sent[0])
        #expect(sent[0][0]["content"]?.string?.contains("<title>Trip</title>\nPack the bags") == true)
        #expect(sent[1][2]["content"] == "Second?")
        #expect(sent[2][4]["content"]?.string?.contains("Pack everything") == true)
        #expect(Set(service.requests.map(\.system)).count == 1)
    }

    @Test func onlyTheSelectionIsSent() async throws {
        service.replies = [.success(try Self.reply("x"))]
        let selection = ClaudeContext(title: "Secret plan", text: "just this", selection: NSRange(location: 20, length: 9))
        conversation.ask("Shorten", action: .shorten, about: selection, settings: settings)
        await conversation.finish()
        let sent = try #require(service.requests.first?.messages.first?["content"]?.string)
        #expect(sent.contains("<selection>\njust this\n</selection>"))
        #expect(!sent.contains("Secret plan"))
    }

    @Test func failuresCanBeRetriedAndLeaveNoTrace() async throws {
        service.replies = [.failure(.connectionLost), .success(try Self.reply("Better"))]
        conversation.ask("First?", about: context, settings: settings)
        await conversation.finish()
        #expect(conversation.turns.last?.state == .failed(.connectionLost))
        #expect(conversation.messages.isEmpty)
        conversation.retry(settings: settings)
        await conversation.finish()
        #expect(conversation.turns.map(\.answer) == ["Better"])
        #expect(service.requests[1].messages == service.requests[0].messages)
    }

    @Test func stoppedAnswersStayOnlyIfTheConversationGoesOn() async throws {
        service.isSlow = true
        service.replies = try [
            .success(Self.reply("Half", isComplete: false)), .success(Self.reply("Again", isComplete: false)), .success(Self.reply("End")),
        ]
        func askAndStop(_ ask: () -> Void) async {
            ask()
            while conversation.turns.last?.state != .writing { await Task.yield() }
            conversation.stop()
            await conversation.finish()
        }
        await askAndStop { conversation.ask("First?", about: context, settings: settings) }
        #expect(conversation.turns.last?.state == .stopped)
        await askAndStop { conversation.retry(settings: settings) }
        #expect(service.requests[1].messages == service.requests[0].messages, "The retry has the note too")
        service.isSlow = false
        conversation.ask("Next?", about: context, settings: settings)
        await conversation.finish()
        #expect(service.requests[2].messages.count == 3)
        #expect(service.requests[2].messages[1] == ["role": "assistant", "content": "Again"])
        #expect(service.requests[2].messages[2]["content"] == "Next?")
    }

    @Test func declinedAndLongAnswersAreTold() async throws {
        service.replies = try [.success(Self.reply("", stopReason: "refusal")), .success(Self.reply("Long", stopReason: "max_tokens"))]
        conversation.ask("First?", about: context, settings: settings)
        await conversation.finish()
        guard case .failed(let error) = conversation.turns.last?.state else { return #expect(Bool(false), "It should fail") }
        #expect(error.kind == .declined)
        conversation.ask("Second?", about: context, settings: settings)
        await conversation.finish()
        #expect(conversation.turns.last?.isCutOff == true)
    }

    @Test func clearingForgetsEverything() async throws {
        service.isSlow = true
        service.replies = try [.success(Self.reply("Half", isComplete: false)), .success(Self.reply("New"))]
        conversation.ask("First?", about: context, settings: settings)
        conversation.clear()
        await conversation.finish()
        #expect(conversation.turns.isEmpty && conversation.messages.isEmpty)
        service.isSlow = false
        conversation.ask("Again?", about: context, settings: settings)
        await conversation.finish()
        #expect(service.requests.last?.messages.count == 1)
        #expect(service.requests.last?.messages[0]["content"]?.string?.contains("Pack the bags") == true)
    }

    @Test func defaultLanguageIsTheOneTheUserAlsoReads() {
        #expect(ClaudeSettings.defaultLanguage(preferred: ["en-US", "es-MX", "fr"]) == "Spanish")
        #expect(ClaudeSettings.defaultLanguage(preferred: ["en-US"]) == "English")
    }
}

struct ClaudePlacementTests {
    /// Applies an answer to a note. `|` marks the selection in the document, whose first line is the title.
    private func result(_ answer: String, _ destination: ClaudeDestination, in marked: String) -> String? {
        let parts = marked.components(separatedBy: "|")
        let document = parts.joined()
        var context = ClaudeContext(title: "", text: document.split(separator: "\n", maxSplits: 1).last.map(String.init) ?? "")
        if parts.count == 3 {
            context.text = parts[1]
            context.selection = NSRange(location: parts[0].utf16.count, length: parts[1].utf16.count)
        }
        var units = Array(document.utf16)
        guard let placement = ClaudePlacement(answer, as: destination, about: context, in: units) else { return nil }
        units.replaceSubrange(placement.range, with: Array(placement.text.utf16))
        return String(decoding: units, as: UTF16.self)
    }

    @Test func wholeNotes() {
        #expect(result("New\n", .replacement, in: "T\nold\ntext\n") == "T\nNew")
        #expect(result("New", .below, in: "T\nold\n\n") == "T\nold\n\nNew")
        #expect(result("New", .top, in: "T\nold") == "T\nNew\n\nold")
        for destination in [ClaudeDestination.replacement, .below, .top] {
            #expect(result("New", destination, in: "T\n") == "T\nNew")
            #expect(result("New", destination, in: "T") == "T\nNew")
            #expect(result(" \n", destination, in: "T\nold") == nil)
        }
    }

    @Test func selections() {
        #expect(result("NEW", .replacement, in: "T\na |old | b") == "T\na NEW  b")
        #expect(result("NEW", .below, in: "T\na |old| b\nnext") == "T\na old b\n\nNEW\nnext")
        #expect(result("NEW", .below, in: "T\n| x| | y |\n| - | - |\n| 1 | 2 |\nafter".replacing("| x|", with: "|x|")) != nil)
        #expect(result("A\nB", .replacement, in: "My |old| title\nbody") == "My A B title\nbody", "A title has one line")
        #expect(result("é👍🏽", .replacement, in: "T\n👨‍👩‍👧 |old| é") == "T\n👨‍👩‍👧 é👍🏽 é")
    }

    @Test func selectionIsFoundAfterOtherEdits() {
        let context = ClaudeContext(title: "T", text: "old", selection: NSRange(location: 2, length: 3))
        let moved = Array("T\nsome old text".utf16)
        #expect(ClaudePlacement("new", as: .replacement, about: context, in: moved)?.range == 7..<10)
        #expect(ClaudePlacement("new", as: .replacement, about: context, in: Array("T\ngone".utf16)) == nil)
        #expect(ClaudePlacement("new", as: .below, about: context, in: Array("T\ngone".utf16)) != nil)
    }
}

@MainActor
struct ClaudeAssistantTests {
    private let library: TemporaryLibrary
    private let defaults: UserDefaults
    private let keyStore = ClaudeKeyStore(service: "la.felixaya.folio.tests.\(UUID().uuidString)")
    private let undoManager = UndoManager()

    init() throws {
        library = try TemporaryLibrary()
        defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        undoManager.groupsByEvent = false
    }

    private func makeModel(_ client: ClaudeClient) throws -> LibraryModel {
        let model = try LibraryModel(
            location: library.location, defaults: defaults,
            claude: ClaudeAssistant(defaults: defaults, keyStore: keyStore, client: client))
        model.undoManager = undoManager
        return model
    }

    @Test func keyIsKeptInTheKeychain() throws {
        defer { try? keyStore.remove() }
        #expect(!keyStore.hasKey)
        #expect(try keyStore.read() == nil)
        try keyStore.save("one")
        try keyStore.save("two")
        #expect(keyStore.hasKey)
        #expect(try keyStore.read() == "two")
        try keyStore.remove()
        #expect(!keyStore.hasKey)
        try keyStore.remove()
    }

    @Test func answerGoesInTheNoteAndUndoTakesItOut() async throws {
        defer { try? keyStore.remove() }
        let (client, script) = StubService.client(.init(body: answer("Short version")))
        let model = try makeModel(client)
        model.createNote()
        model.updateContent(title: "Trip", body: "A long text")
        model.askClaude("Summarize", action: .summarize)
        #expect(model.claude.isOpen)
        #expect(script.requests.isEmpty, "Nothing is sent without a key")

        try model.claude.saveKey("  test-key\n")
        model.askClaude("Summarize", action: .summarize)
        let id = try #require(model.currentNote?.id)
        #expect(!model.isEnabled(.useClaudeAnswer))
        await model.claude.conversation(about: id).finish()
        #expect(script.requests.first?.value(forHTTPHeaderField: "x-api-key") == "test-key")
        #expect(model.currentNote?.body == "A long text", "Only the user puts it in the note")

        model.perform(.useClaudeAnswer)
        #expect(model.currentNote?.body == "Short version\n\nA long text")
        #expect(undoManager.undoActionName == "Claude’s Answer")
        undoManager.undo()
        #expect(model.currentNote?.body == "A long text")
        undoManager.redo()
        #expect(model.currentNote?.body == "Short version\n\nA long text")

        let turn = try #require(model.claude.conversation(about: id).turns.last)
        model.createNote(from: turn)
        #expect(model.currentNote?.title == "Summarize: Trip")
        #expect(model.currentNote?.body == "Short version")
    }

    @Test func trashedNotesAreNotSent() throws {
        let (client, _) = StubService.client(.init(body: answer("x")))
        let model = try makeModel(client)
        model.createNote()
        model.updateContent(title: "Trip", body: "text")
        let id = try #require(model.currentNote?.id)
        #expect(model.isEnabled(.askClaude) && model.isEnabled(.summarize))
        model.moveToTrash([id])
        model.show(.trash)
        #expect(!model.isEnabled(.askClaude) && !model.isEnabled(.summarize))
        #expect(model.claudeContext == nil)
    }

    @Test func everyActionIsACommand() {
        for action in ClaudeAction.allCases {
            #expect(AppCommand(rawValue: action.rawValue)?.claudeAction == action)
        }
    }

    @Test func answersGrowInPlace() {
        let view = MarkdownPageView(images: ImageCache(store: library.attachments), theme: EditorTheme())
        let empty = view.height(forWidth: 400)
        view.show("# One")
        view.show("# One\n\n- [ ] two\n\n| a | b |\n| - | - |\n| 1 | 2 |")
        #expect(view.height(forWidth: 400) > empty + 60)
        #expect(view.height(forWidth: 400) == view.frame.height || view.frame.width == 400)
        view.show("short")
        #expect(view.string == "short")
    }
}
