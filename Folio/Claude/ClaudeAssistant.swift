import Foundation

/// Claude in the main window: the key, the panel and one conversation for each note.
@MainActor
@Observable
final class ClaudeAssistant {
    /// Debug builds can talk to a stand-in instead of the real service, to try the app without a key.
    private static let endpointVariable = "FOLIO_CLAUDE_ENDPOINT"

    var isOpen = false
    private(set) var hasKey: Bool
    /// Changes every time the question field should take the focus.
    private(set) var focusRequests = 0
    /// Whether the field that is about to appear should take the focus. Not after changing notes, for example.
    @ObservationIgnored private(set) var isFocusPending = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyStore: ClaudeKeyStore
    @ObservationIgnored private var client: ClaudeClient
    /// Kept after its first use, so the keychain is asked only once.
    @ObservationIgnored private var key: String?
    @ObservationIgnored private var conversations: [String: ClaudeConversation] = [:]

    init(defaults: UserDefaults = .standard, keyStore: ClaudeKeyStore = .standard, client: ClaudeClient = ClaudeClient()) {
        self.defaults = defaults
        self.keyStore = keyStore
        self.client = client
        #if DEBUG
        if let endpoint = ProcessInfo.processInfo.environment[Self.endpointVariable].flatMap(URL.init) {
            self.client.endpoint = endpoint
            key = "stand-in"
        }
        #endif
        hasKey = key != nil || keyStore.hasKey
    }

    var settings: ClaudeSettings { ClaudeSettings(defaults: defaults) }

    func open() {
        isOpen = true
        focusRequests += 1
        isFocusPending = true
    }

    func focusWasTaken() { isFocusPending = false }

    // MARK: Key

    func saveKey(_ newKey: String) throws {
        let newKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newKey.isEmpty else { return }
        try keyStore.save(newKey)
        key = newKey
        hasKey = true
    }

    func removeKey() throws {
        try keyStore.remove()
        key = nil
        hasKey = false
    }

    private func loadedKey() throws -> String {
        if key == nil { key = try keyStore.read() }
        guard let key, !key.isEmpty else {
            hasKey = false
            throw ClaudeError.missingKey
        }
        return key
    }

    // MARK: Conversations

    func conversation(about noteID: String) -> ClaudeConversation {
        if let conversation = conversations[noteID] { return conversation }
        let conversation = ClaudeConversation { [unowned self] system, messages, settings in
            client.answer(
                ClaudeRequest(model: settings.model, effort: settings.effort, system: system, messages: messages), key: try loadedKey())
        }
        conversations[noteID] = conversation
        return conversation
    }
}
