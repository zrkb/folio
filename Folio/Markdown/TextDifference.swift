/// The part that changed between two versions of a text, in UTF-16 units.
struct TextDifference: Equatable {
    /// Range of the old text that was replaced.
    let removed: Range<Int>
    /// Range of the new text that took its place.
    let inserted: Range<Int>

    init(from old: [UInt16], to new: [UInt16]) {
        let shorter = min(old.count, new.count)
        var prefix = 0
        while prefix < shorter, old[prefix] == new[prefix] { prefix += 1 }
        // Both halves of a surrogate pair stay together.
        if prefix > 0, UTF16.isLeadSurrogate(old[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < shorter - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        if suffix > 0, UTF16.isTrailSurrogate(old[old.count - suffix]) { suffix -= 1 }
        removed = prefix..<(old.count - suffix)
        inserted = prefix..<(new.count - suffix)
    }

    /// Where a place between two characters of the old text is in the new one.
    func moved(_ index: Int) -> Int {
        if index <= removed.lowerBound { return index }
        return index < removed.upperBound ? inserted.upperBound : index + inserted.count - removed.count
    }
}
