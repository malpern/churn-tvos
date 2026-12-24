import CryptoKit
import Foundation
import Network
import Testing
@testable import Churn

#if os(iOS)
/// What crosses the Wi-Fi, over a real connection on this machine only, on a
/// port of the test's own and without Bonjour. Not on the Mac, whose app may
/// not take connections and never plays the TV's part.
@MainActor
@Suite struct PlayOnTVWireTests {
    private final class Keys: SigningKeyStore {
        var key: Data?
        func loadKey() -> Data? { key }
        func saveKey(_ key: Data) throws { self.key = key }
        func deleteKey() { key = nil }
    }

    private func listening() async throws -> (PlayListener, NearbyTV) {
        let listener = PlayListener(service: nil)
        var port: NWEndpoint.Port?
        listener.ready = { port = $0 }
        listener.start()
        try #require(await eventually { port != nil })
        return (listener, NearbyTV(name: "Living Room", endpoint: .hostPort(host: "127.0.0.1", port: port!)))
    }

    @Test func theTVHearsWhatTheIPhoneAsksAndTheIPhoneHearsTheAnswer() async throws {
        let (listener, tv) = try await listening()
        defer { listener.stop() }
        var heard: [TVPlayAsk] = []
        listener.answer = { ask, asking in
            heard.append(ask)
            if heard.count == 1 { await asking() }
            return heard.count == 1 ? .playing : .denied
        }
        let player = TVPlayer(keys: Keys())
        var asked = 0
        #expect(try await player.play("j1", on: tv, as: "Sam's iPhone") { asked += 1 } == .playing)
        #expect(asked == 1)
        #expect(try await player.play("j2", on: tv, as: "Sam's iPhone") { asked += 1 } == .denied)
        #expect(asked == 1)
        #expect(heard.map(\.itemId) == ["j1", "j2"])
        // The same iPhone both times.
        #expect(Set(heard.map(\.key)).count == 1)
        #expect(heard.first?.shownDevice == "Sam's iPhone")
    }

    @Test func signingOutMakesItANewIPhone() async throws {
        let (listener, tv) = try await listening()
        defer { listener.stop() }
        var keys: Set<Data> = []
        listener.answer = { ask, _ in keys.insert(ask.key); return .playing }
        let player = TVPlayer(keys: Keys())
        _ = try await player.play("j1", on: tv, as: "iPhone") {}
        player.forgetKey()
        _ = try await player.play("j1", on: tv, as: "iPhone") {}
        #expect(keys.count == 2)
    }

    /// Recorded from another exchange, so it answers another challenge.
    @Test func aReplayedOrForgedRequestIsNeverAnswered() async throws {
        let (listener, tv) = try await listening()
        defer { listener.stop() }
        var heard = 0
        listener.answer = { _, _ in heard += 1; return .playing }
        let line = LineConnection(NWConnection(to: tv.endpoint, using: .tcp))
        defer { line.close() }
        _ = try await line.read(TVChallenge.self)
        try await line.send(try TVPlayAsk(itemId: "j1", device: "iPhone", answering: .fresh(), with: .init()))
        await #expect(throws: (any Error).self) { try await line.read(TVPlayAnswer.self) }
        #expect(heard == 0)
    }

    @Test func endlessNonsenseIsHungUpOn() async throws {
        let (listener, tv) = try await listening()
        defer { listener.stop() }
        let line = LineConnection(NWConnection(to: tv.endpoint, using: .tcp))
        defer { line.close() }
        _ = try await line.read(TVChallenge.self)
        try await line.send(String(repeating: "x", count: 20_000))
        await #expect(throws: (any Error).self) { try await line.read(TVPlayAnswer.self) }
    }

    @Test func cancellingTellsTheTVTheIPhoneLeft() async throws {
        let (listener, tv) = try await listening()
        defer { listener.stop() }
        var left: [String] = [], waiting = false
        listener.left = { left.append($0.itemId) }
        listener.answer = { _, asking in
            await asking()
            waiting = true
            _ = await eventually { !left.isEmpty }
            return .busy
        }
        let player = TVPlayer(keys: Keys())
        let asking = Task { try await player.play("j1", on: tv, as: "iPhone") {} }
        #expect(await eventually { waiting })
        asking.cancel()
        #expect(await eventually { left == ["j1"] })
        await #expect(throws: (any Error).self) { try await asking.value }
    }

}
#endif

@Suite struct TVPlayAskTests {
    @Test func everyPartOfARequestIsSigned() throws {
        let challenge = TVChallenge.fresh(), key = Curve25519.Signing.PrivateKey()
        let ask = try TVPlayAsk(itemId: "j1", device: "iPhone", answering: challenge, with: key)
        #expect(ask.answers(challenge))
        #expect(!ask.answers(.fresh()))
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        for (field, value) in [("itemId", "j2"), ("device", "TV"), ("key", other)] {
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ask)) as! [String: Any]
            json[field] = value
            let changed = try JSONDecoder().decode(TVPlayAsk.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(!changed.answers(challenge), "\(field) can be changed")
        }
    }

    @Test(arguments: [("  Sam's\niPhone\u{7} ", "Sam's iPhone"), ("\n", "iPhone"), (String(repeating: "a", count: 90), String(repeating: "a", count: 40))])
    func theNameTheTVShowsIsOneShortLine(sent: String, shown: String) throws {
        #expect(try TVPlayAsk(itemId: "j1", device: sent, answering: .fresh(), with: .init()).shownDevice == shown)
    }
}

/// The iPhone's side: the button, and what it says.
@MainActor
@Suite struct PlayOnTVPhoneTests {
    @Test func theButtonAppearsWithATVAndStaysOnceOneWasUsed() async {
        let rig = await PhoneRig.ready()
        #expect(rig.tvs.running)
        #expect(!rig.model.offersTV)
        rig.tvs.hear(["Living Room"])
        #expect(rig.model.offersTV)
        rig.tvs.hear([])
        #expect(!rig.model.offersTV)

        rig.tvs.hear(["Living Room"])
        rig.model.playOnTV("j1", rig.model.tvs.first)
        #expect(await eventually { rig.model.tvPlay?.stage == .playing })
        #expect(rig.tvs.asked.map(\.itemId) == ["j1"])
        #expect(rig.tvs.asked.first?.device.hasPrefix("Sam's ") == true)
        #expect(rig.model.outcome?.succeeded == true)
        rig.tvs.hear([])
        #expect(rig.model.offersTV)
        #expect(rig.defaults.bool(forKey: "usedPlayOnTV"))
    }

    @Test func withoutATVItSaysToOpenChurnThere() async {
        let rig = await PhoneRig.ready()
        rig.model.playOnTV("j1", nil)
        guard case .failed = rig.model.tvPlay?.stage else { Issue.record("No message"); return }
        #expect(rig.tvs.asked.isEmpty)
    }

    @Test(arguments: [TVPlayAnswer.denied, .notFound, .busy, .unavailable])
    func aRefusalIsSaidAndDoesntCountAsUsed(answer: TVPlayAnswer) async {
        let rig = await PhoneRig.ready()
        rig.tvs.hear(["Living Room"])
        rig.tvs.answers = [.asking, answer]
        rig.model.playOnTV("j1", rig.model.tvs.first)
        #expect(await eventually { rig.model.tvPlay?.busy == false })
        #expect(rig.model.tvPlay?.text.contains("Living Room") == true)
        #expect(rig.model.outcome?.succeeded == false)
        #expect(!rig.defaults.bool(forKey: "usedPlayOnTV"))
    }

    @Test func onlyOneRequestAtATimeAndItCanBeCancelled() async {
        let rig = await PhoneRig.ready()
        rig.tvs.hear(["Living Room", "Bedroom"])
        rig.tvs.answers = [.asking, .playing]
        rig.tvs.pause = .seconds(30)
        rig.model.playOnTV("j1", rig.model.tvs[0])
        #expect(await eventually { rig.model.tvPlay?.stage == .asking })
        rig.model.playOnTV("j2", rig.model.tvs[1])
        #expect(rig.tvs.asked.count == 1)
        rig.model.cancelTVPlay()
        #expect(rig.model.tvPlay == nil)
        #expect(!rig.defaults.bool(forKey: "usedPlayOnTV"))
    }

    @Test func signingOutForgetsTheKeyAndStopsLooking() async {
        let rig = await PhoneRig.ready()
        rig.tvs.hear(["Living Room"])
        rig.model.playOnTV("j1", rig.model.tvs.first)
        #expect(await eventually { rig.model.offersTV && rig.model.tvPlay?.busy == false })
        rig.model.signOut()
        #expect(rig.tvs.forgotten == 1 && !rig.tvs.running)
        #expect(!rig.model.offersTV && rig.model.tvPlay == nil)
    }
}
