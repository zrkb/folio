import Foundation

/// Questions about one note and their answers. It lives until the app quits and is never stored.
@MainActor
@Observable
final class ClaudeConversation {
    struct Turn: Identifiable, Equatable {
        enum State: Equatable {
            case thinking, writing, done, stopped
            case failed(ClaudeError)
        }

        let id = UUID()
        let question: String
        let action: ClaudeAction?
        let context: ClaudeContext
        var answer = ""
        var state = State.thinking
        /// Whether the answer is longer than what the model can write at once.
        var isCutOff = false

        var isRunning: Bool { state == .thinking || state == .writing }
        var destination: ClaudeDestination { action?.destination ?? .below }
    }

    private struct Exchange {
        let messages: [JSONValue]
        let context: ClaudeContext
    }

    typealias Answer = @MainActor (_ system: String, _ messages: [JSONValue], _ settings: ClaudeSettings) throws -> ClaudeClient.Stream

    private(set) var turns: [Turn] = []
    /// What the API was sent and what it answered. It only grows, because Claude's own notes about earlier turns stop
    /// being valid if anything before them changes.
    @ObservationIgnored private(set) var messages: [JSONValue] = []
    @ObservationIgnored private var system: String?
    @ObservationIgnored private var sentContext: ClaudeContext?
    /// An answer that was stopped halfway. It becomes part of the conversation if there is another question after it.
    @ObservationIgnored private var stopped: Exchange?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let answer: Answer

    init(answer: @escaping Answer) {
        self.answer = answer
    }

    var isRunning: Bool { turns.last?.isRunning ?? false }

    func ask(_ question: String, action: ClaudeAction? = nil, about context: ClaudeContext, settings: ClaudeSettings) {
        guard !isRunning else { return }
        if let stopped { add(stopped) }
        turns.append(Turn(question: question, action: action, context: context))
        run(prompt: action?.prompt(language: settings.language) ?? question, settings: settings)
    }

    /// Asks the last question again after it failed or was stopped.
    func retry(settings: ClaudeSettings) {
        guard let turn = turns.last, !turn.isRunning, turn.state != .done else { return }
        turns.removeLast()
        stopped = nil
        ask(turn.question, action: turn.action, about: turn.context, settings: settings)
    }

    func stop() {
        guard isRunning else { return }
        task?.cancel()
    }

    /// Forgets everything, to start with a clean slate.
    func clear() {
        task?.cancel()
        turns = []
        messages = []
        system = nil
        sentContext = nil
        stopped = nil
    }

    private func add(_ exchange: Exchange) {
        messages += exchange.messages
        sentContext = exchange.context
        stopped = nil
    }

    /// Waits for the answer in progress. For tests.
    func finish() async { await task?.value }

    private func run(prompt: String, settings: ClaudeSettings) {
        let id = turns[turns.count - 1].id, context = turns[turns.count - 1].context
        let system = system ?? ClaudePrompt.system(instructions: settings.instructions)
        self.system = system
        let isNews = context != sentContext && !(context.isEmpty && context.title.isEmpty)
        let question: JSONValue = [
            "role": "user", "content": .string(isNews ? context.message + "\n\n" + prompt : prompt),
        ]
        task = Task {
            var reply = ClaudeReply()
            do {
                for try await update in try answer(system, messages + [question], settings) {
                    reply = update
                    show(reply, in: id)
                }
                try Task.checkCancellation()
                if reply.isDeclined {
                    throw ClaudeError(kind: .declined, message: "Claude declined to answer this.")
                }
                if reply.text.isEmpty { throw ClaudeError(kind: .other, message: "Claude sent an empty answer.") }
                end(.done, of: id, isCutOff: reply.isCutOff)
                if let turn = reply.turn { add(Exchange(messages: [question, turn], context: context)) }
            } catch is CancellationError {
                guard turns.last?.id == id else { return }
                end(.stopped, of: id)
                stopped = reply.turn.map { Exchange(messages: [question, $0], context: context) }
            } catch {
                // A question without an answer is not part of the conversation.
                end(.failed(error as? ClaudeError ?? ClaudeError(kind: .other, message: error.localizedDescription)), of: id)
            }
        }
    }

    private func show(_ reply: ClaudeReply, in id: UUID) {
        guard let index = turns.indices.last, turns[index].id == id, turns[index].isRunning else { return }
        let text = reply.text
        guard !text.isEmpty, text != turns[index].answer else { return }
        turns[index].answer = text
        turns[index].state = .writing
    }

    private func end(_ state: Turn.State, of id: UUID, isCutOff: Bool = false) {
        guard let index = turns.indices.last, turns[index].id == id else { return }
        turns[index].state = state
        turns[index].isCutOff = isCutOff
    }
}
