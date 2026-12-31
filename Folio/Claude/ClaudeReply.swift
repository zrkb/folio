import Foundation

struct ClaudeError: LocalizedError, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case missingKey, invalidKey, billing, busy, connection, declined, other
    }

    var kind: Kind
    var message: String
    var errorDescription: String? { message }

    static let missingKey = ClaudeError(kind: .missingKey, message: "Claude needs an API key.")
    static let connectionLost = ClaudeError(kind: .connection, message: "The connection was lost before the answer ended.")

    /// Error of the API, from the body of a failed request or from an event of the stream.
    init(status: Int?, body: JSONValue?) {
        let type = body?["error"]?["type"]?.string ?? ""
        let detail = body?["error"]?["message"]?.string ?? "The request failed\(status.map { " (\($0))" } ?? "")."
        switch (status, type) {
        case (401, _), (_, "authentication_error"):
            self.init(kind: .invalidKey, message: "Claude did not accept the API key. Check it in Settings › Claude.")
        case (402, _), (_, "billing_error"):
            self.init(kind: .billing, message: detail)
        case (429, _), (_, "rate_limit_error"):
            self.init(kind: .busy, message: detail)
        case (529, _), (_, "overloaded_error"):
            self.init(kind: .busy, message: "Claude is busy right now. Try again in a moment.")
        default:
            self.init(kind: .other, message: detail)
        }
    }

    init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// An answer, put together from the events of the stream as they arrive.
struct ClaudeReply: Equatable, Sendable {
    /// Content as the API sent it.
    private(set) var blocks: [JSONValue] = []
    private(set) var stopReason: String?
    private(set) var isComplete = false

    /// What Claude wrote so far.
    var text: String {
        blocks.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }.joined()
    }

    /// Whether it reached the longest answer allowed.
    var isCutOff: Bool { stopReason == "max_tokens" || stopReason == "model_context_window_exceeded" }
    var isDeclined: Bool { stopReason == "refusal" }

    /// Applies one event. Kinds that do not matter here, or that are new, are ignored.
    mutating func apply(_ event: JSONValue) throws {
        switch event["type"]?.string {
        case "content_block_start":
            guard let block = event["content_block"] else { return }
            blocks.append(block)
        case "content_block_delta":
            // Blocks arrive one after the other, so a delta always belongs to the last one.
            guard let delta = event["delta"], !blocks.isEmpty else { return }
            switch delta["type"]?.string {
            case "text_delta": append(delta["text"], to: "text")
            case "thinking_delta": append(delta["thinking"], to: "thinking")
            case "signature_delta": append(delta["signature"], to: "signature")
            default: break
            }
        case "message_delta":
            if let reason = event["delta"]?["stop_reason"]?.string { stopReason = reason }
        case "message_stop":
            isComplete = true
        case "error":
            throw ClaudeError(status: nil, body: event)
        default:
            break
        }
    }

    private mutating func append(_ value: JSONValue?, to key: String) {
        guard let value = value?.string, let last = blocks.indices.last else { return }
        blocks[last][key] = .string((blocks[last][key]?.string ?? "") + value)
    }

    /// The turn to send back with the next question, or `nil` if there is nothing in it.
    var turn: JSONValue? {
        // Without its end, only the text can go back: a thinking block that was cut has no valid signature.
        guard isComplete else { return text.isEmpty ? nil : ["role": "assistant", "content": .string(text)] }
        let fallback = blocks.lastIndex { $0["type"]?.string == "fallback" } ?? -1
        let content = blocks.enumerated().filter { index, block in
            switch block["type"]?.string {
            // The model that took over cannot read what the first one was thinking.
            case "thinking", "redacted_thinking": index > fallback
            case "text": block["text"]?.string?.isEmpty == false
            default: true
            }
        }.map(\.element)
        return text.isEmpty ? nil : ["role": "assistant", "content": .array(content)]
    }
}
