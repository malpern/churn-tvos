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
    /// punctuation, "II" and "two" as 2, and without "the" and "and" (unless
    /// that is all there is).
    public static func words(_ text: String) -> [String] {
        var words: [String] = []
        var word = String.UnicodeScalarView()
        func finish() {
            if !word.isEmpty { words.append(String(word)) }
            word = String.UnicodeScalarView()
        }
        for scalar in text.decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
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
        return (telling.isEmpty ? words : telling).enumerated().map { index, word in
            numbers[word] ?? (index > 0 ? laterNumbers[word] : nil) ?? word
        }
    }

    /// How well a query finds a title: 0 is the title itself, 1 its beginning,
    /// 2 anywhere in it.
    public static func rank(_ query: [String], in title: [String]) -> Int? {
        guard !query.isEmpty, let first = title.first else { return nil }
        let typed = query.joined()
        let whole = title.joined()
        if typed == whole { return 0 }
        // With or without the spaces: "spiderman" and "Spider-Man", "wall e" and "WALL·E".
        if whole.hasPrefix(typed), typed.count >= 4 || first.hasPrefix(typed) { return 1 }
        if typed.count >= 4, title.indices.dropFirst().contains(where: { title[$0...].joined().hasPrefix(typed) }) {
            return 2
        }
        // Every word begins one of the title's, in any order.
        var left = title
        for word in query.sorted(by: { $0.count > $1.count }) {
            guard let found = left.firstIndex(where: { $0.hasPrefix(word) }) else { return nil }
            left.remove(at: found)
        }
        return 2
    }

    /// How many slips away a title is from what was typed, or nil when it is
    /// something else. A missing, extra, wrong or swapped letter is one slip.
    /// The last word may be unfinished. The first letter has to be right.
    public static func slips(_ query: [String], from title: [String]) -> Int? {
        let typed = query.joined()
        guard typed.count >= 4, !title.isEmpty else { return nil }
        var total: Int? = 0
        var left = title
        for (index, word) in query.enumerated() {
            var best = allowed(word.count) + 1
            var at: Int?
            for (position, candidate) in left.enumerated() {
                if let distance = distance(word, candidate, limit: best - 1, unfinished: index == query.count - 1),
                   distance < best {
                    best = distance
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
        let joined = distance(typed, title.joined(), limit: allowed(typed.count), unfinished: false)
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
