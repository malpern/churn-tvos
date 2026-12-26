import Foundation
import Observation

/// Titles and people opened from Search on this Apple TV, newest first, kept
/// for each person watching. They are offered under the keyboard, where
/// choosing one is much quicker than typing it. They stay on this Apple TV.
@MainActor @Observable
final class RecentSearches {
    private(set) var names: [String] = []

    private static let key = "recentSearches"
    private static let most = 8
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var userId: String?

    init(defaults: UserDefaults) { self.defaults = defaults }

    private var everyone: [String: [String]] {
        get { defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:] }
        set { defaults.set(newValue, forKey: Self.key) }
    }

    /// Shows this person's, or nobody's.
    func show(for userId: String?) {
        self.userId = userId
        names = userId.flatMap { everyone[$0] } ?? []
    }

    func add(_ name: String) {
        guard let userId, !name.isEmpty else { return }
        names = Array(([name] + names.filter { $0 != name }).prefix(Self.most))
        everyone[userId] = names
    }

    func clear() {
        guard let userId else { return }
        forget(userId)
        names = []
    }

    func forget(_ userId: String) { everyone[userId] = nil }

    func forgetEveryone() {
        defaults.removeObject(forKey: Self.key)
        names = []
    }
}
