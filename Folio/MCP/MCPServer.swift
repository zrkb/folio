import Foundation

/// Model Context Protocol over standard input and output, one JSON message in each line. It understands both the versions
/// that open with `initialize` and the ones where every request says its version.
struct MCPServer {
    static let version = "2026-07-28"
    /// Versions that open with `initialize`, the latest first.
    static let sessionVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    private struct RequestError: Error {
        let code: Int
        let message: String
        var data: JSONValue?

        static func invalidParameters(_ message: String) -> RequestError { RequestError(code: -32602, message: message) }
    }

    private static let metadataPrefix = "io.modelcontextprotocol/"
    /// How long a client can keep the list of tools, which changes only with the settings.
    private static let cacheTime: JSONValue = 60_000

    let tools: NoteTools

    private static let serverInfo: JSONValue = [
        "name": "folio", "title": "Folio",
        "version": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"),
    ]

    /// Answers requests until the client closes the input.
    static func run() {
        let server = MCPServer(tools: NoteTools(location: .standard))
        while let line = readLine() {
            guard !line.allSatisfy(\.isWhitespace), let response = server.response(to: Data(line.utf8)) else { continue }
            FileHandle.standardOutput.write(response + Data("\n".utf8))
        }
    }

    /// The answer to a message, or `nil` if it does not need one.
    func response(to message: Data) -> Data? {
        guard let message = try? JSONValue(parsing: message) else {
            return Self.encoded(["jsonrpc": "2.0", "error": ["code": -32700, "message": "This is not JSON."]])
        }
        guard message.object != nil, let method = message["method"]?.string else {
            // An answer to something this server never asks.
            if message["result"] != nil || message["error"] != nil { return nil }
            return Self.encoded(["jsonrpc": "2.0", "error": ["code": -32600, "message": "This is not a request."]])
        }
        guard let id = message["id"] else { return nil }
        do {
            return Self.encoded(["jsonrpc": "2.0", "id": id, "result": try result(of: method, message["params"])])
        } catch {
            let error = error as? RequestError ?? RequestError(code: -32603, message: error.localizedDescription)
            var body: JSONValue = ["code": .integer(error.code), "message": .string(error.message)]
            body["data"] = error.data
            return Self.encoded(["jsonrpc": "2.0", "id": id, "error": body])
        }
    }

    private static func encoded(_ message: JSONValue) -> Data? { try? message.data() }

    private func result(of method: String, _ parameters: JSONValue?) throws -> JSONValue {
        let metadata = parameters?["_meta"]
        guard let version = metadata?[Self.metadataPrefix + "protocolVersion"] else {
            return try sessionResult(of: method, parameters)
        }
        guard version.string == Self.version else {
            throw RequestError(
                code: -32022, message: "Unsupported protocol version", data: ["supported": [.string(Self.version)], "requested": version])
        }
        guard metadata?[Self.metadataPrefix + "clientCapabilities"]?.object != nil else {
            throw RequestError.invalidParameters("The client capabilities are missing.")
        }
        var result: JSONValue
        switch method {
        case "server/discover":
            result = [
                "supportedVersions": [.string(Self.version)], "capabilities": ["tools": [:]],
                "instructions": .string(NoteTools.instructions), "ttlMs": Self.cacheTime, "cacheScope": "private",
            ]
        case "tools/list":
            result = ["tools": tools.definitions, "ttlMs": Self.cacheTime, "cacheScope": "private"]
        default:
            result = try commonResult(of: method, parameters)
        }
        result["resultType"] = "complete"
        result["_meta"] = [Self.metadataPrefix + "serverInfo": Self.serverInfo]
        return result
    }

    /// Requests of the versions that open with `initialize`.
    private func sessionResult(of method: String, _ parameters: JSONValue?) throws -> JSONValue {
        switch method {
        case "initialize":
            let requested = parameters?["protocolVersion"]?.string ?? ""
            let version = Self.sessionVersions.contains(requested) ? requested : Self.sessionVersions[0]
            return [
                "protocolVersion": .string(version), "capabilities": ["tools": [:]], "serverInfo": Self.serverInfo,
                "instructions": .string(NoteTools.instructions),
            ]
        case "ping": return [:]
        case "tools/list": return ["tools": tools.definitions]
        case "server/discover": throw RequestError.invalidParameters("The protocol version is missing.")
        default: return try commonResult(of: method, parameters)
        }
    }

    private func commonResult(of method: String, _ parameters: JSONValue?) throws -> JSONValue {
        guard method == "tools/call" else { throw RequestError(code: -32601, message: "Unknown method: \(method)") }
        guard let name = parameters?["name"]?.string, NoteTools.exists(name) else {
            throw RequestError.invalidParameters("Unknown tool: \(parameters?["name"]?.string ?? "")")
        }
        func result(_ text: String, isError: Bool) -> JSONValue {
            ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
        }
        do {
            return result(try tools.call(name, parameters?["arguments"]), isError: false)
        } catch {
            // The model reads these, so it can correct itself or tell the person.
            return result(error.localizedDescription, isError: true)
        }
    }
}
