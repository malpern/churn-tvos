import Foundation
import Testing
@testable import Churn

@MainActor
@Suite struct RecentSearchesTests {
    private let defaults = freshDefaults()

    @Test func theLastOpenedIsFirstAndEachIsThereOnce() {
        let recent = RecentSearches(defaults: defaults)
        recent.show(for: "sam")
        for name in ["Heat", "Arrival", "Heat"] { recent.add(name) }
        #expect(recent.names == ["Heat", "Arrival"])
        for number in 1...20 { recent.add("Film \(number)") }
        #expect(recent.names.count == 8)
        #expect(recent.names.first == "Film 20")
    }

    @Test func eachPersonHasTheirOwnAndTheyAreKept() {
        let recent = RecentSearches(defaults: defaults)
        recent.show(for: "sam")
        recent.add("Heat")
        recent.show(for: "alex")
        #expect(recent.names.isEmpty)
        recent.add("Up")
        let later = RecentSearches(defaults: defaults)
        later.show(for: "sam")
        #expect(later.names == ["Heat"])
        later.clear()
        #expect(later.names.isEmpty)
        later.show(for: "alex")
        #expect(later.names == ["Up"])
    }

    @Test func nobodyWatchingKeepsNothing() {
        let recent = RecentSearches(defaults: defaults)
        recent.add("Heat")
        #expect(recent.names.isEmpty)
        recent.show(for: "sam")
        recent.add("Heat")
        recent.forgetEveryone()
        recent.show(for: "sam")
        #expect(recent.names.isEmpty)
    }

    @Test func leavingThisAppleTVForgetsThem() async {
        let rig = TVRig(signedIn: household())
        await rig.model.start()
        rig.model.recentSearches.add("Heat")
        #expect(rig.model.recentSearches.names == ["Heat"])
        rig.model.signOut()
        #expect(rig.model.recentSearches.names.isEmpty)
        #expect(rig.defaults.dictionary(forKey: "recentSearches") == nil)
    }
}
