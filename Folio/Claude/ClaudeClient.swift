import Foundation

/// Everything one request to Claude needs.
struct ClaudeRequest: Equatable, Sendable {
    var model: ClaudeModel
    var effort: ClaudeEffort
    var system: String
    var messages: [JSONValue]

    /// Long enough for any note. It is a limit, not what gets billed.
    private static let longestAnswer = 64_000

    var body: JSONValue {
        var body: JSONValue = [
            "model": .string(model.rawValue),
            "max_tokens": .integer(Self.longestAnswer),
            "stream": true,
            "system": .string(system),
            "messages": .array(messages),
            "output_config": ["effort": .string(effort.rawValue)],
            // A follow-up question does not pay in full again for the note and the earlier answers.
            "cache_control": ["type": "ephemeral"],
        ]
        if model.hasFallback { body["fallbacks"] = "default" }
        return body
    }
}

/// Talks to the Messages API. There is no official library for Swift.
struct ClaudeClient: Sendable {
    typealias Stream = AsyncThrowingStream<ClaudeReply, Error>

    private static let retryLimit = 2
    /// Waiting longer than this is worse than telling the user.
    private static let longestWait = 20.0

    var endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    var configuration: URLSessionConfiguration = {
        // Nothing about the notes is left in caches or cookies.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 3600
        return configuration
    }()
    var pause: @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    /// Streams the answer. Each element holds everything received so far.
    func answer(_ request: ClaudeRequest, key: String) -> Stream {
        // Each element replaces the one before, so a slow reader only needs the last.
        Stream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                do {
                    let bytes = try await open(request, key: key)
                    var reply = ClaudeReply()
                    var line: [UInt8] = []
                    // `lines` would also split at the exotic line breaks that JSON allows inside strings.
                    for try await byte in bytes {
                        guard byte == UInt8(ascii: "\n") else {
                            line.append(byte)
                            continue
                        }
                        if let event = Self.event(in: line) {
                            try reply.apply(event)
                            continuation.yield(reply)
                        }
                        line.removeAll(keepingCapacity: true)
                    }
                    if !reply.isComplete { throw ClaudeError.connectionLost }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.described(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func event(in line: [UInt8]) -> JSONValue? {
        let prefix = Array("data:".utf8)
        guard line.starts(with: prefix) else { return nil }
        return try? JSONValue(parsing: Data(line.dropFirst(prefix.count)))
    }

    /// Sends the request, trying again when the service says that it can help.
    private func open(_ request: ClaudeRequest, key: String) async throws -> URLSession.AsyncBytes {
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.setValue(key, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        urlRequest.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        urlRequest.httpBody = try request.body.data()

        let session = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var attempt = 0
        while true {
            let backoff = 0.5 * pow(2, Double(attempt))
            do {
                let (bytes, response) = try await session.bytes(for: urlRequest)
                guard let response = response as? HTTPURLResponse else { throw ClaudeError.connectionLost }
                if response.statusCode == 200 { return bytes }

                let wait = response.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? backoff
                if attempt < Self.retryLimit, Self.shouldRetry(response), wait <= Self.longestWait {
                    try await pause(wait)
                } else {
                    var body = Data()
                    for try await byte in bytes { body.append(byte) }
                    throw ClaudeError(status: response.statusCode, body: try? JSONValue(parsing: body))
                }
            } catch let error as URLError where error.code != .cancelled && attempt < Self.retryLimit {
                try await pause(backoff)
            }
            attempt += 1
        }
    }

    private static func shouldRetry(_ response: HTTPURLResponse) -> Bool {
        switch response.value(forHTTPHeaderField: "x-should-retry") {
        case "true": true
        case "false": false
        default: [408, 409, 429].contains(response.statusCode) || response.statusCode >= 500
        }
    }

    private static func described(_ error: Error) -> Error {
        guard let error = error as? URLError else { return error }
        return error.code == .cancelled ? CancellationError() : ClaudeError(kind: .connection, message: error.localizedDescription)
    }
}

/// The key must never follow a redirect to another server.
private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
