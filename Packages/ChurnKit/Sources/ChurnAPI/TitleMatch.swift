import Foundation

/// How a typed title is compared with a real one. Churn's server does the same
/// in `title-match.ts`: change both, and the shared examples in their tests.
public enum TitleMatch {
    private static let numbers = [
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8",
        "nine": "9", "ten": "10", "eleven": "11", "twelve": "12",
        "se7en": "7",
        "ii": "2", "iii": "3", "iv": "4", "vi": "6", "vii": "7", "viii": "8", "ix": "9",
    ]
    /// Numerals only after another word: "Rocky V", but "V for Vendetta".
    private static let laterNumbers = ["v": "5", "x": "10"]
    /// "Teh" is how people type "the".
    private static let smallWords: Set = ["the", "teh", "a", "an", "and"]

    /// A title as words to compare: no accents, capitals, apostrophes or
    /// punctuation, and without "the" and "and" (unless that is all there is).
    public struct Words: Sendable, Hashable {
        /// As written, so half a word still begins it: "thr" and "Three".
        public let text: [String]
        /// With "II" and "two" as 2, to tell when two words are the same.
        let same: [String]

        /// One for every way to write a title.
        public var key: String { same.joined() }
        public var isEmpty: Bool { text.isEmpty }
    }

    public static func words(_ title: String) -> Words {
        var words: [String] = []
        var word = String.UnicodeScalarView()
        func finish() {
            if !word.isEmpty { words.append(String(word)) }
            word = String.UnicodeScalarView()
        }
        for scalar in title.decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                word.append(scalar)
            case _ where (0x300...0x36F).contains(scalar.value) || "'’‘`´".unicodeScalars.contains(scalar):
                continue
            default:
                finish()
            }
        }
        finish()
        let telling = words.filter { !smallWords.contains($0) }
        let text = telling.isEmpty ? words : telling
        return Words(text: text, same: text.enumerated().map { index, word in
            numbers[word] ?? (index > 0 ? laterNumbers[word] : nil) ?? word
        })
    }

    /// How well a query finds a title: 0 is the title itself, 1 its beginning,
    /// 2 anywhere in it.
    public static func rank(_ query: Words, in title: Words) -> Int? {
        guard !query.isEmpty, !title.isEmpty else { return nil }
        if query.key == title.key { return 0 }
        // With or without the spaces: "spiderman" and "Spider-Man", "wall e" and "WALL·E".
        func begins(at start: Int) -> Bool {
            joined(query.text, begins: title.text[start...]) || joined(query.same, begins: title.same[start...])
        }
        func word(_ typed: Int, begins at: Int) -> Bool {
            title.text[at].hasPrefix(query.text[typed]) || title.same[at] == query.same[typed]
        }
        if begins(at: 0) || (query.text.count == 1 && word(0, begins: 0)) { return 1 }
        if title.text.indices.dropFirst().contains(where: begins(at:)) { return 2 }
        // Every word begins one of the title's, in any order.
        var left = Array(title.text.indices)
        for typed in query.text.indices.sorted(by: { query.text[$0].count > query.text[$1].count }) {
            guard let found = left.firstIndex(where: { word(typed, begins: $0) }) else { return nil }
            left.remove(at: found)
        }
        return 2
    }

    /// Short ones have to keep to one word: "the god" isn't "Go, Dog. Go!".
    private static func joined(_ query: [String], begins title: ArraySlice<String>) -> Bool {
        let typed = query.joined()
        return typed.count >= 4 && title.joined().hasPrefix(typed)
    }

    /// How many slips away a title is from what was typed, or nil when it is
    /// something else. A missing, extra, wrong or swapped letter is one slip.
    /// The last word may be unfinished. The first letter has to be right.
    public static func slips(_ query: Words, from title: Words) -> Int? {
        let typed = query.text.joined()
        guard typed.count >= 4, !title.isEmpty else { return nil }
        var total: Int? = 0
        var left = Array(title.text.indices)
        for (index, word) in query.text.enumerated() {
            var best = allowed(word.count) + 1
            var at: Int?
            for (position, candidate) in left.enumerated() {
                let slips = query.same[index] == title.same[candidate] ? 0
                    : distance(word, title.text[candidate], limit: best - 1, unfinished: index == query.text.count - 1)
                if let slips, slips < best {
                    best = slips
                    at = position
                }
            }
            guard let at else {
                total = nil
                break
            }
            left.remove(at: at)
            total? += best
        }
        // The spaces were wrong as well: "brave hart".
        let joined = distance(typed, title.text.joined(), limit: allowed(typed.count), unfinished: false)
        return [total, joined].compactMap(\.self).min()
    }

    /// The slips a word of this length may have. Short words are too alike for any.
    private static func allowed(_ length: Int) -> Int { length < 4 ? 0 : length < 8 ? 1 : 2 }

    private static func distance(_ typed: String, _ word: String, limit: Int, unfinished: Bool) -> Int? {
        if typed == word { return 0 }
        guard limit >= 1, typed.first == word.first else { return nil }
        let typed = Array(typed)
        let whole = word.count
        guard typed.count <= whole + limit, unfinished || whole <= typed.count + limit else { return nil }
        // Letters by letters, keeping the last two rows; two for swapped neighbours.
        let target = Array(word.prefix(typed.count + limit))
        var before: [Int] = []
        var previous = Array(0...target.count)
        for row in 1...typed.count {
            var current = [row]
            for column in stride(from: 1, through: target.count, by: 1) {
                let same = typed[row - 1] == target[column - 1] ? 0 : 1
                var value = min(previous[column] + 1, current[column - 1] + 1, previous[column - 1] + same)
                if row > 1, column > 1, typed[row - 1] == target[column - 2], typed[row - 2] == target[column - 1] {
                    value = min(value, before[column - 2] + 1)
                }
                current.append(value)
            }
            if current.min()! > limit { return nil }
            before = previous
            previous = current
        }
        let distance = unfinished ? previous.min()! : target.count == whole ? previous[target.count] : limit + 1
        return distance <= limit ? distance : nil
    }
}
