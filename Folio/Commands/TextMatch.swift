import Foundation

/// Compares what is typed in the quick panel with a name.
struct TextMatch {
    private let query: [Character]
    private let words: [[Character]]

    init(_ query: String) {
        let folded = Self.folded(query)
        self.query = folded.filter { !$0.isWhitespace }
        words = folded.split(separator: " ").map(Array.init)
    }

    var isEmpty: Bool { query.isEmpty }

    private static func folded(_ text: String) -> [Character] {
        Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil))
    }

    /// How well a name matches: the higher the better, or `nil` if it does not.
    /// - Parameter allowsGaps: Also accepts names that only have the letters in order, such as "mtn" for "Move to Notebook".
    func score(_ name: String, allowsGaps: Bool = true) -> Int? {
        guard !isEmpty else { return 0 }
        let name = Self.folded(name)
        if let score = scoreOfWords(in: name) { return score + 1000 - min(name.count, 200) }
        return allowsGaps ? scoreOfLetters(in: name).map { $0 - min(name.count, 200) } : nil
    }

    private static func startsWord(_ index: Int, in name: [Character]) -> Bool {
        index == 0 || !(name[index - 1].isLetter || name[index - 1].isNumber)
    }

    /// Every word has to be somewhere in the name. Matches at the start of the name or of a word are better.
    private func scoreOfWords(in name: [Character]) -> Int? {
        var total = 0
        for word in words {
            let starts = name.indices.filter { name[$0...].starts(with: word) }
            guard let first = starts.first else { return nil }
            total += first == 0 ? 300 : starts.contains { Self.startsWord($0, in: name) } ? 200 : 50
        }
        return total / max(words.count, 1)
    }

    private func scoreOfLetters(in name: [Character]) -> Int? {
        var index = 0
        var total = 0
        var previous = -2
        for letter in query {
            // Prefers the letter that starts a word over the next one that appears.
            let candidates = name[index...].indices.filter { name[$0] == letter }
            guard let match = candidates.first(where: { $0 == previous + 1 || Self.startsWord($0, in: name) }) ?? candidates.first
            else { return nil }
            total += match == previous + 1 ? 8 : Self.startsWord(match, in: name) ? 10 : -4
            previous = match
            index = match + 1
        }
        return total > 0 ? total : nil
    }
}
