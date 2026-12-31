import Foundation
import Testing
@testable import Folio

/// Settings of other apps, always in a temporary folder.
struct AgentAppTests {
    private static let executable = "/Apps/Folio.app/Contents/MacOS/Folio"
    private static let claudeFile = "Library/Application Support/Claude/claude_desktop_config.json"
    private static let codexFile = ".codex/config.toml"

    private final class Home {
        let url = URL.temporaryDirectory.appending(path: "folio-home-\(UUID().uuidString)", directoryHint: .isDirectory)
        deinit { try? FileManager.default.removeItem(at: url) }

        func file(_ path: String) -> URL { url.appending(path: path) }

        func write(_ text: String, to path: String) throws {
            try FileManager.default.createDirectory(at: file(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file(path), atomically: true, encoding: .utf8)
        }

        func read(_ path: String) throws -> String { try String(contentsOf: file(path), encoding: .utf8) }

        func permissions(_ path: String) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: file(path).path)[.posixPermissions] as? Int
        }
    }

    private let home = Home()

    private func isConnected(_ app: AgentApp, _ executable: String = executable) throws -> Bool {
        try app.isConnected(home: home.url, executable: executable)
    }

    private func set(_ app: AgentApp, _ isConnected: Bool) throws {
        try app.setConnected(isConnected, home: home.url, executable: Self.executable)
    }

    @Test func claudeKeepsItsOtherSettings() throws {
        let text = #"{"zoom": 1.25, "mcpServers": {"other": {"command": "npx", "env": {"KEY": "a/b"}}}, "onTop": true}"#
        try home.write(text, to: Self.claudeFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: home.file(Self.claudeFile).path)
        let original = try JSONValue(parsing: Data(text.utf8))
        #expect(try !isConnected(.claude))

        try set(.claude, true)
        #expect(try isConnected(.claude) && !isConnected(.claude, "/elsewhere/Folio"))
        var settings = try JSONValue(parsing: Data(home.read(Self.claudeFile).utf8))
        #expect(settings["mcpServers"]?["folio"] == ["command": .string(Self.executable), "args": ["--mcp"]])
        settings["mcpServers"]?["folio"] = nil
        #expect(settings == original)
        #expect(try home.permissions(Self.claudeFile) == 0o640)

        try set(.claude, false)
        #expect(try !isConnected(.claude))
        #expect(try JSONValue(parsing: Data(home.read(Self.claudeFile).utf8)) == original)
    }

    @Test func codexKeepsEveryOtherLine() throws {
        let text = "# mine\nmodel = \"o\" # best\n\n[mcp_servers.other]\ncommand = 'npx'\nargs = [\n  \"-y\",\n]\n\n[projects.\"/a\"]\ntrust_level = \"trusted\"\n"
        try home.write(text, to: Self.codexFile)
        #expect(try !isConnected(.codex))
        try set(.codex, true)
        #expect(try home.read(Self.codexFile) == text + "\n[mcp_servers.folio]\ncommand = \"\(Self.executable)\"\nargs = [\"--mcp\"]\n")
        #expect(try isConnected(.codex) && !isConnected(.codex, "/elsewhere/Folio"))
        try set(.codex, false)
        #expect(try home.read(Self.codexFile) == text)
    }

    @Test func anOlderEntryOfCodexIsPutRight() throws {
        let tools = "[mcp_servers.folio.tools.read_note]\napproval_mode = \"approve\"\n"
        let rest = "\n# About a\n[projects.a]\nx = 1\n"
        try home.write("[mcp_servers.folio]\ncommand = \"/old/Folio\"\nargs = [\n  \"mcp\"\n]\nenabled = false\n\n" + tools + rest, to: Self.codexFile)
        #expect(try !isConnected(.codex))
        try set(.codex, true)
        #expect(try isConnected(.codex))
        #expect(try home.read(Self.codexFile).hasSuffix("args = [\"--mcp\"]\n\n" + tools + rest))
        try set(.codex, false)
        #expect(try home.read(Self.codexFile) == rest)
    }

    @Test func settingsThatCannotBeFollowedAreLeftAlone() throws {
        let claude = ["{oops", "[]", #"{"mcpServers": []}"#, #"{"mcpServers": {"folio": {"command": "/bin/other"}}}"#]
        let codex = [
            "mcp_servers = { a = { command = \"x\" } }", "[mcp_servers]\nfolio = { command = \"/old/Folio\" }",
            "mcp_servers.folio.command = \"/old/Folio\"", "[mcp_servers.folio]\ncommand = \"/bin/other\"",
        ]
        for (app, file, texts) in [(AgentApp.claude, Self.claudeFile, claude), (.codex, Self.codexFile, codex)] {
            for text in texts {
                try home.write(text, to: file)
                #expect(throws: AgentApp.Failure.self, "\(text)") { try set(app, true) }
                #expect(try home.read(file) == text)
            }
        }
    }

    @Test(arguments: AgentApp.allCases) func aNewFileIsPrivateAndALinkStaysALink(app: AgentApp) throws {
        let path = app == .claude ? Self.claudeFile : Self.codexFile
        #expect(!app.isPresent(home: home.url))
        let folder = home.file(path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(app.isPresent(home: home.url))
        try set(app, true)
        #expect(try isConnected(app))
        #expect(try home.permissions(path) == 0o600)

        try FileManager.default.moveItem(at: home.file(path), to: home.file("synced"))
        try FileManager.default.createSymbolicLink(at: home.file(path), withDestinationURL: home.file("synced"))
        try set(app, false)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: home.file(path).path) == home.file("synced").path)
        #expect(try !isConnected(app))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1, "No temporary files are left")
    }
}
