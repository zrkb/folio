import Foundation

/// Models offered in the app. The raw value is the ID of the API.
enum ClaudeModel: String, CaseIterable, Identifiable, Sendable {
    case opus = "claude-opus-5-6"
    case sonnet = "claude-sonnet-5-6"
    case haiku = "claude-haiku-5-5"
    case fable = "claude-fable-5-2"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .opus: "Opus 5.6"
        case .sonnet: "Sonnet 5.6"
        case .haiku: "Haiku 5.5"
        case .fable: "Fable 5.2"
        }
    }

    var hint: String {
        switch self {
        case .opus: "best for most notes"
        case .sonnet: "half the price"
        case .haiku: "fastest and cheapest"
        case .fable: "for the hardest questions"
        }
    }

    /// Whether the API can hand a request this model declines to another one.
    var hasFallback: Bool { self != .haiku }
}

/// How much Claude thinks before it answers. The raw value is the effort of the API.
enum ClaudeEffort: String, CaseIterable, Identifiable, Sendable {
    case low
    case medium
    case high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .low: "Quick"
        case .medium: "Balanced"
        case .high: "Thorough"
        }
    }
}

/// What the user chose in Settings › Claude, except the key.
struct ClaudeSettings: Equatable, Sendable {
    static let modelKey = "claudeModel"
    static let effortKey = "claudeEffort"
    static let languageKey = "claudeLanguage"
    static let instructionsKey = "claudeInstructions"
    static let defaultModel = ClaudeModel.opus
    static let defaultEffort = ClaudeEffort.medium

    /// Languages to translate to, by their English name.
    static let languages = [
        "Arabic", "Catalan", "Chinese (Simplified)", "Chinese (Traditional)", "Danish", "Dutch", "English", "Finnish", "French",
        "German", "Greek", "Hebrew", "Hindi", "Indonesian", "Italian", "Japanese", "Korean", "Norwegian", "Polish", "Portuguese",
        "Romanian", "Russian", "Spanish", "Swedish", "Turkish", "Ukrainian", "Vietnamese",
    ]

    var model = defaultModel
    var effort = defaultEffort
    var language = defaultLanguage()
    var instructions = ""

    init() {}

    /// The first language of the user that is not English, because English is what most text to translate is in.
    static func defaultLanguage(preferred: [String] = Locale.preferredLanguages) -> String {
        let english = Locale(identifier: "en")
        let names = preferred.compactMap { Locale(identifier: $0).language.languageCode }
            .compactMap { english.localizedString(forLanguageCode: $0.identifier) }
        return names.first { $0 != "English" && languages.contains($0) } ?? "English"
    }

    init(defaults: UserDefaults) {
        model = defaults.string(forKey: Self.modelKey).flatMap(ClaudeModel.init) ?? Self.defaultModel
        effort = defaults.string(forKey: Self.effortKey).flatMap(ClaudeEffort.init) ?? Self.defaultEffort
        language = defaults.string(forKey: Self.languageKey) ?? Self.defaultLanguage()
        instructions = defaults.string(forKey: Self.instructionsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
