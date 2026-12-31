import Foundation

/// Desktop apps that can use the notes. Each one lists its MCP servers in a settings file, and only the entry of Folio is
/// changed there.
enum AgentApp: CaseIterable, Identifiable {
    case claude
    /// The ChatGPT app and the `codex` command share their settings.
    case codex

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    fileprivate static let serverName = "folio"
    fileprivate static let unknownFormat = Failure(message: "Its settings list the servers in a way Folio cannot change.")

    var id: Self { self }

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "ChatGPT and Codex"
        }
    }

    private func settings(in home: URL) -> URL {
        switch self {
        case .claude: home.appending(path: "Library/Application Support/Claude/claude_desktop_config.json")
        case .codex: home.appending(path: ".codex/config.toml")
        }
    }

    /// Whether the app was ever opened on this Mac, because then it has a folder for its settings.
    func isPresent(home: URL = .homeDirectory) -> Bool {
        FileManager.default.fileExists(atPath: settings(in: home).deletingLastPathComponent().path(percentEncoded: false))
    }

    func isConnected(home: URL = .homeDirectory, executable: String = NoteAccess.executable) throws -> Bool {
        let text = try Self.read(settings(in: home))
        switch self {
        case .claude:
            let server = try Self.json(text)["mcpServers"]?[Self.serverName]
            return server?["command"] == .string(executable) && server?["args"] == [.string(NoteAccess.argument)]
        case .codex:
            return try CodexSettings(text).isConnected(to: executable)
        }
    }

    /// Adds Folio to the servers of the app, or takes it out. The app reads its settings when it starts.
    func setConnected(_ isConnected: Bool, home: URL = .homeDirectory, executable: String = NoteAccess.executable) throws {
        let file = settings(in: home), text = try Self.read(file)
        switch self {
        case .claude:
            try Self.write(try Self.claudeSettings(text, command: isConnected ? executable : nil), to: file)
        case .codex:
            var settings = try CodexSettings(text)
            if isConnected { try settings.connect(to: executable) } else { settings.disconnect() }
            try Self.write(settings.text, to: file)
        }
    }

    // MARK: Claude

    private static func json(_ text: String) throws -> JSONValue {
        if text.allSatisfy(\.isWhitespace) { return [:] }
        guard let value = try? JSONValue(parsing: Data(text.utf8)), value.object != nil else {
            throw Failure(message: "Its settings file has a mistake in it.")
        }
        return value
    }

    private static func claudeSettings(_ text: String, command: String?) throws -> String {
        var settings = try json(text)
        var servers = settings["mcpServers"] ?? [:]
        guard servers.object != nil else { throw unknownFormat }
        if let command {
            var server = servers[serverName] ?? [:]
            guard server.object != nil else { throw unknownFormat }
            try checkOwner(of: server["command"]?.string)
            server["command"] = .string(command)
            server["args"] = [.string(NoteAccess.argument)]
            servers[serverName] = server
        } else {
            servers[serverName] = nil
        }
        settings["mcpServers"] = servers
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(settings), as: UTF8.self) + "\n"
    }

    /// Another server with the same name is not replaced.
    fileprivate static func checkOwner(of command: String?) throws {
        guard let command, URL(filePath: command).lastPathComponent != "Folio" else { return }
        throw Failure(message: "It already has another server called “\(serverName)”.")
    }

    // MARK: Files

    /// An app that was never set up may not have the file yet.
    private static func read(_ file: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return "" }
        return try String(contentsOf: file, encoding: .utf8)
    }

    /// Replaces the file at once, with the permissions it had, because these files can hold keys.
    private static func write(_ text: String, to file: URL) throws {
        // A link, as people who sync their settings have, stays one.
        let file = file.resolvingSymlinksInPath(), manager = FileManager.default
        let path = file.path(percentEncoded: false)
        let permissions = (try? manager.attributesOfItem(atPath: path)[.posixPermissions]) ?? 0o600
        let part = file.deletingLastPathComponent().appending(path: ".folio-\(UUID().uuidString).tmp").path(percentEncoded: false)
        guard manager.createFile(atPath: part, contents: Data(text.utf8), attributes: [.posixPermissions: permissions]),
              rename(part, path) == 0 else {
            try? manager.removeItem(atPath: part)
            throw Failure(message: "Its settings could not be saved.")
        }
    }
}

/// The settings of Codex, which are TOML. Only the lines about Folio are read and changed, and the rest stays as it was.
private struct CodexSettings {
    private static let table = "mcp_servers.\(AgentApp.serverName)"

    private var lines: [String]
    var text: String { lines.joined(separator: "\n") }

    init(_ text: String) throws {
        lines = text.components(separatedBy: "\n")
        // The same settings can also be written as `mcp_servers = {…}` or `mcp_servers.folio.command = …`.
        var table = ""
        for line in lines {
            if let header = Self.header(line) {
                table = header
            } else if let key = Self.setting(line)?.key, !Self.isAboutFolio(table) {
                let path = table.isEmpty ? key : "\(table).\(key)"
                if path == "mcp_servers" || Self.isAboutFolio(path) { throw AgentApp.unknownFormat }
            }
        }
    }

    func isConnected(to executable: String) -> Bool {
        guard let command = value(of: "command") else { return false }
        return [Self.quoted(executable), "'\(executable)'"].contains(command)
            && value(of: "args").map(Self.bare) == "[\(NoteAccess.argument)]" && value(of: "enabled") != "false"
    }

    mutating func connect(to executable: String) throws {
        try AgentApp.checkOwner(of: value(of: "command")?.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))
        let table = ["[\(Self.table)]", "command = \(Self.quoted(executable))", "args = [\(Self.quoted(NoteAccess.argument))]"]
        if let range = range(where: { $0 == Self.table }) {
            lines.replaceSubrange(range, with: table)
        } else {
            while lines.last?.isEmpty == true { lines.removeLast() }
            lines += (lines.isEmpty ? [] : [""]) + table + [""]
        }
    }

    mutating func disconnect() {
        while let range = range(where: Self.isAboutFolio) {
            let hasBlankLineBefore = range.lowerBound > 0 && lines[range.lowerBound - 1].isEmpty
            lines.removeSubrange((hasBlankLineBefore ? range.lowerBound - 1 : range.lowerBound)..<range.upperBound)
        }
    }

    // MARK: Reading lines

    private static func isAboutFolio(_ path: String) -> Bool { path == table || path.hasPrefix(table + ".") }

    /// The text without spaces and quotes.
    private static func bare(_ text: some StringProtocol) -> String {
        String(text.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" })
    }

    /// JSON writes these strings the same way.
    private static func quoted(_ text: String) -> String {
        (try? JSONValue.string(text).data()).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Name of the table that starts in a line, such as `mcp_servers.folio`.
    private static func header(_ line: String) -> String? {
        let line = bare(line)
        return line.hasPrefix("[") ? String(line.drop { $0 == "[" }.prefix { $0 != "]" }) : nil
    }

    private static func setting(_ line: String) -> (key: String, value: String)? {
        guard let equals = line.firstIndex(of: "="), !bare(line).hasPrefix("#") else { return nil }
        return (bare(line[..<equals]), line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
    }

    private func value(of key: String) -> String? {
        guard let range = range(where: { $0 == Self.table }) else { return nil }
        return lines[range].lazy.compactMap(Self.setting).first { $0.key == key }?.value
    }

    /// Lines of a table, without the blank ones and comments that come before the next table.
    private func range(where isMatch: (String) -> Bool) -> Range<Int>? {
        guard let start = lines.firstIndex(where: { Self.header($0).map(isMatch) ?? false }) else { return nil }
        var end = lines[(start + 1)...].firstIndex { Self.header($0) != nil } ?? lines.count
        while end > start + 1, lines[end - 1].allSatisfy(\.isWhitespace) || Self.bare(lines[end - 1]).hasPrefix("#") { end -= 1 }
        return start..<end
    }
}
