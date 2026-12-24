import CryptoKit
import Foundation
import Testing
@testable import Churn

/// An iPhone asking this TV to play something.
@MainActor
@Suite struct PhoneRequestTests {
    private let phone = Curve25519.Signing.PrivateKey()

    private func ask(_ id: String = "j1", from key: Curve25519.Signing.PrivateKey? = nil) throws -> TVPlayAsk {
        try TVPlayAsk(itemId: id, device: "Sam's iPhone", answering: .fresh(), with: key ?? phone)
    }

    private func ready() async -> TVRig {
        let rig = await TVRig.ready()
        for id in ["j1", "j2"] {
            rig.churn.answer("GET playback/items/\(id)", ["state": "ok", "item": [
                "id": id, "name": "Arrival", "type": "Movie", "streamUrl": "/s", "playbackMethod": "direct",
                "quality": "max", "subtitles": [] as [Any]]])
        }
        return rig
    }

    @Test func aNewIPhoneIsAskedAboutOnceThenPlaysAtOnce() async throws {
        let rig = await ready()
        var told = 0
        let request = try ask()
        let first = Task { await rig.model.answer(request, asking: { told += 1 }) }
        #expect(await eventually { rig.model.phones.asking != nil })
        #expect(rig.model.phones.asking?.device == "Sam's iPhone")
        #expect(rig.model.phones.asking?.title == "Arrival")
        #expect(rig.model.playing == nil && told == 1)
        rig.model.phones.allow()
        #expect(await first.value == .playing)
        #expect(rig.model.playing?.itemId == "j1")

        // Allowed: in place of what's on, without a question.
        #expect(await rig.model.answer(try ask("j2"), asking: { told += 1 }) == .playing)
        #expect(rig.model.playing?.itemId == "j2" && told == 1)
        // Remembered the next time the app opens.
        #expect(PhoneRequests(defaults: rig.defaults).allowed == [phone.publicKey.rawRepresentation])
    }

    @Test func refusingPlaysNothingAndKeepsTheQuestionAwayForAMinute() async throws {
        var time = Date(timeIntervalSince1970: 0)
        let phones = PhoneRequests(defaults: freshDefaults(), now: { time })
        let request = try ask()
        let first = Task { await phones.ask(request, title: "Arrival") }
        #expect(await eventually { phones.asking != nil })
        phones.refuse()
        #expect(await first.value == .denied)
        #expect(phones.allowed.isEmpty && !phones.canAsk)
        #expect(await phones.ask(request, title: "Arrival") == .busy)
        time += 61
        #expect(phones.canAsk)
    }

    @Test func aNewIPhoneNeverInterruptsWhatIsPlaying() async throws {
        let rig = await ready()
        rig.model.play(PlayRequest(itemId: "other", title: "Other"))
        #expect(await rig.model.answer(try ask(), asking: {}) == .busy)
        #expect(rig.model.phones.asking == nil && rig.model.playing?.itemId == "other")
    }

    @Test func theQuestionGoesWhenTheIPhoneLeavesOrSomethingPlays() async throws {
        let rig = await ready()
        let request = try ask()
        let first = Task { await rig.model.answer(request, asking: {}) }
        #expect(await eventually { rig.model.phones.asking != nil })
        rig.phones.left(try ask(from: .init()))
        #expect(rig.model.phones.asking != nil)
        rig.phones.left(request)
        #expect(await first.value == .busy)
        #expect(rig.model.playing == nil)

        let second = Task { await rig.model.answer(request, asking: {}) }
        #expect(await eventually { rig.model.phones.asking != nil })
        rig.model.play(PlayRequest(itemId: "other", title: "Other"))
        #expect(await second.value == .busy)
        #expect(rig.model.playing?.itemId == "other")
    }

    /// Telling the iPhone takes a moment, in which anything may happen.
    @Test func whileTheIPhoneIsBeingToldASecondIsBusyAndTheFirstKeepsItsQuestion() async throws {
        let rig = await ready()
        var told = false
        let request = try ask()
        let first = Task { await rig.model.answer(request, asking: { _ = await eventually { told } }) }
        #expect(await eventually { rig.model.phones.asking != nil })
        #expect(await rig.model.answer(try ask("j2", from: .init()), asking: {}) == .busy)
        #expect(rig.model.phones.asking?.key == request.key)
        // Allowed before the iPhone heard it was being asked about.
        rig.model.phones.allow()
        told = true
        #expect(await first.value == .playing)
        #expect(rig.model.playing?.itemId == "j1")
    }

    @Test(arguments: [true, false])
    func whatEndsAQuestionAlsoEndsItWhileTheIPhoneIsBeingTold(byLeaving: Bool) async throws {
        let rig = await ready()
        var told = false
        let request = try ask()
        let first = Task { await rig.model.answer(request, asking: { _ = await eventually { told } }) }
        #expect(await eventually { rig.model.phones.asking != nil })
        if byLeaving { rig.phones.left(request) } else { rig.model.play(PlayRequest(itemId: "other", title: "Other")) }
        #expect(rig.model.phones.asking == nil)
        told = true
        #expect(await first.value == .busy)
        #expect(rig.model.phones.asking == nil && rig.model.phones.allowed.isEmpty)
        #expect(rig.model.playing?.itemId == (byLeaving ? nil : "other"))
    }

    @Test func nobodyAnsweringEndsTheQuestion() async throws {
        let phones = PhoneRequests(defaults: freshDefaults(), patience: .milliseconds(20))
        #expect(await phones.ask(try ask(), title: "Arrival") == .busy)
        #expect(phones.asking == nil && phones.allowed.isEmpty)
    }

    @Test func aTitleThisChurnLacksIsNotFoundAndNotAskedAbout() async throws {
        let rig = await ready()
        #expect(await rig.model.answer(try ask("missing"), asking: {}) == .notFound)
        #expect(rig.model.phones.asking == nil)
    }

    @Test func aTVNobodyIsSignedInToPlaysNothing() async throws {
        let rig = TVRig()
        #expect(await rig.model.answer(try ask(), asking: {}) == .unavailable)
    }

    @Test func forgettingOrSigningOutMeansAskingAgain() async throws {
        let rig = await ready()
        let request = try ask()
        let first = Task { await rig.model.answer(request, asking: {}) }
        #expect(await eventually { rig.model.phones.asking != nil })
        rig.model.phones.allow()
        _ = await first.value
        #expect(!rig.model.phones.allowed.isEmpty)
        rig.model.signOut()
        #expect(rig.model.phones.allowed.isEmpty)
        #expect(PhoneRequests(defaults: rig.defaults).allowed.isEmpty)
    }

    @Test func itListensOnlyWhileOnScreen() async {
        let rig = await ready()
        rig.model.hearPhones(true)
        #expect(rig.phones.running)
        rig.model.hearPhones(false)
        #expect(!rig.phones.running)
    }
}
