import CryptoKit
import Foundation

/// A call to a tool that `Folio --mcp` passes to the app.
struct ToolCall: Codable, Equatable, Sendable {
    var tool: String
    var arguments: JSONValue?
}

/// Carries calls from `Folio --mcp` to the app that has the library open. Only the app changes a library, so what other
/// apps do shows at once and can be undone.
enum AppLink {
    fileprivate struct Message: Codable {
        var call: ToolCall
        /// After this nobody waits for the answer. A change made later would look like it failed, and be asked for again.
        var expiry: Date
    }

    fileprivate enum Reply: Codable {
        case text(String)
        case failure(String)
    }

    /// How long the app has to answer. An open dialog holds it up.
    private static let answerTime: TimeInterval = 30
    private static let launchTime: TimeInterval = 15

    /// Each library has its own name, so a copy of Folio with another library does not get the calls.
    fileprivate static func portName(for location: LibraryLocation) -> CFString {
        let path = location.root.resolvingSymlinksInPath().path(percentEncoded: false)
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "la.felixaya.folio.mcp.\(digest)" as CFString
    }

    /// Has the app run a call, and waits for its answer. Opens the app if it is closed.
    static func send(_ call: ToolCall, to location: LibraryLocation) throws -> String {
        let port = try CFMessagePortCreateRemote(nil, portName(for: location)) ?? launchApp(with: location)
        let message = try JSONEncoder().encode(Message(call: call, expiry: .now + answerTime))
        var answer: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(
            port, 0, message as CFData, answerTime, answerTime + 1, CFRunLoopMode.defaultMode.rawValue, &answer)
        guard status == kCFMessagePortSuccess, let data = answer?.takeRetainedValue(),
              let reply = try? JSONDecoder().decode(Reply.self, from: data as Data) else {
            throw NoteTools.Failure(message: "Folio did not answer. It may have a dialog open.")
        }
        switch reply {
        case .text(let text): return text
        case .failure(let message): throw NoteTools.Failure(message: message)
        }
    }

    /// Opens the app behind the window in use, and waits until it takes calls.
    private static func launchApp(with location: LibraryLocation) throws -> CFMessagePort {
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", Bundle.main.bundlePath]
        let variable = LibraryLocation.pathOverrideVariable
        if let path = ProcessInfo.processInfo.environment[variable] {
            // The Folio that may be open has another library.
            open.arguments = ["-g", "-n", "--env", "\(variable)=\(path)", Bundle.main.bundlePath]
        }
        // Standard output is only for the answers of the server.
        open.standardInput = FileHandle.nullDevice
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try open.run()
        let deadline = Date.now + launchTime
        while Date.now < deadline {
            if let port = CFMessagePortCreateRemote(nil, portName(for: location)) { return port }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw NoteTools.Failure(message: "Folio did not open. The person can open it, or quit it and open it again.")
    }
}

/// The end of the link that is in the app.
@MainActor
final class AppLinkListener {
    private let handler: Handler
    private let port: CFMessagePort

    @MainActor
    private final class Handler {
        let run: (ToolCall) throws -> String

        init(run: @escaping (ToolCall) throws -> String) { self.run = run }

        func answer(_ data: Data) -> Data? {
            guard let message = try? JSONDecoder().decode(AppLink.Message.self, from: data), message.expiry > .now else { return nil }
            let reply: AppLink.Reply
            do { reply = .text(try run(message.call)) } catch { reply = .failure(error.localizedDescription) }
            return try? JSONEncoder().encode(reply)
        }
    }

    /// Fails if another copy of the app already takes the calls for the same library.
    init?(location: LibraryLocation, run: @escaping (ToolCall) throws -> String) {
        handler = Handler(run: run)
        var context = CFMessagePortContext()
        context.info = Unmanaged.passUnretained(handler).toOpaque()
        let port = CFMessagePortCreateLocal(nil, AppLink.portName(for: location), { _, _, data, info in
            guard let data = data as Data?, let info else { return nil }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            // The port is in the run loop of the main thread.
            return MainActor.assumeIsolated { handler.answer(data) }.map { Unmanaged.passRetained($0 as CFData) }
        }, &context, nil)
        guard let port else { return nil }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, port, 0), .defaultMode)
    }

    isolated deinit { CFMessagePortInvalidate(port) }
}
