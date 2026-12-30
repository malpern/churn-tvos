import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// A TV showing its code: the signed-in iPhone or Mac offers to sign it in.
@MainActor
@Suite struct SigningInATVTests {
    static var livingRoom: [String: Any] {
        ["code": "ABC123", "deviceName": "Living Room TV", "expiresAt": "2099-01-01T00:00:00Z"]
    }

    func waiting(_ rig: PhoneRig, _ devices: [[String: Any]] = [livingRoom]) {
        rig.churn.answer("GET tv/pairings/waiting", ["pairings": devices])
    }

    @Test(.timeLimit(.minutes(1))) func cancelledPollCannotDismissANewerOffer() async {
        let rig = await PhoneRig.ready()
        waiting(rig, [])
        let release = AsyncStream<Void>.makeStream()
        let started = rig.churn.suspend("GET tv/pairings/waiting", until: release.stream, completed: true)
        let old = Task { await rig.model.refreshDownloads() }
        defer { release.continuation.finish(); old.cancel() }
        for await _ in started { break }
        waiting(rig)
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice?.code == "ABC123")
        old.cancel()
        release.continuation.finish()
        await old.value
        #expect(rig.model.waitingDevice?.code == "ABC123")
    }

    @Test func aWaitingTVIsOffered() async {
        let rig = await PhoneRig.ready()
        waiting(rig)
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice?.deviceName == "Living Room TV")
        #expect(rig.model.waitingDevice?.code == "ABC123")
    }

    /// A Mac that shares its films has a panel of its own for this.
    @Test func aDeviceAskedAboutElsewhereIsNotOfferedTwice() async {
        let rig = await PhoneRig.ready()
        waiting(rig)
        await rig.model.checkWaitingDevices()
        rig.model.asksElsewhere = { true }
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice == nil)
        rig.model.asksElsewhere = { false }
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice != nil)
    }

    @Test func allowingAsksForFaceIDThenSignsItIn() async throws {
        let rig = await PhoneRig.ready()
        waiting(rig)
        rig.churn.answer("POST tv/pair/ABC123/approve", ["status": "approved", "device": [:] as [String: Any]])
        await rig.model.checkWaitingDevices()
        let device = try #require(rig.model.waitingDevice)
        await rig.model.allow(device).value
        #expect(rig.owner.reasons == ["Sign in Living Room TV to Churn"])
        #expect(rig.churn.requested("POST tv/pair/ABC123/approve"))
        #expect(rig.model.waitingDevice == nil)
        #expect(rig.model.deviceProblem == nil)
    }

    /// Signed in as whoever runs this Churn.
    private func administrator() async -> PhoneRig {
        let rig = PhoneRig(signedIn: household())
        rig.churn.answer("GET auth/session", ["authenticated": true, "user": ["id": "sam", "name": "Sam", "isAdmin": true]])
        await rig.model.start()
        return rig
    }

    @Test func whoeverRunsChurnCanSignItInForSomeoneNew() async throws {
        let rig = await administrator()
        waiting(rig)
        rig.churn.answer("GET tv/people", ["people": [["id": "p1", "name": "Sam"]]])
        rig.churn.answer("POST tv/people", ["id": "p2", "name": "Robin"])
        rig.churn.answer("POST tv/pair/ABC123/approve", ["status": "approved", "device": [:] as [String: Any]])
        await rig.model.checkWaitingDevices()
        #expect(rig.model.household?.map(\.name) == ["Sam"])
        await rig.model.allow(try #require(rig.model.waitingDevice), for: .someoneNew("Robin")).value
        #expect(rig.owner.reasons == ["Sign in Living Room TV to Churn"])
        #expect(rig.churn.body(of: "POST tv/pair/ABC123/approve")?["personId"] as? String == "p2")
        #expect(rig.model.deviceProblem == nil)
    }

    /// Never signed in as this person instead.
    @Test func aPersonWhoCouldNotBeAddedLeavesTheTVWaiting() async throws {
        let rig = await administrator()
        waiting(rig)
        rig.churn.answer("GET tv/people", ["people": [] as [Any]])
        rig.churn.answer("POST tv/people", status: 502, [:] as [String: Any])
        await rig.model.checkWaitingDevices()
        await rig.model.allow(try #require(rig.model.waitingDevice), for: .someoneNew("Robin")).value
        #expect(!rig.churn.requested("POST tv/pair/ABC123/approve"))
        #expect(rig.model.deviceProblem != nil)
        // Asked again once that has been read, and not on top of it.
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice == nil)
        rig.model.deviceProblem = nil
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice != nil)
    }

    /// Without the choice it would quietly become whoever runs Churn's.
    @Test func nothingIsAskedUntilItsKnownWhoElseIsHere() async {
        let rig = await administrator()
        waiting(rig)
        rig.churn.answer("GET tv/people", status: 503, ["error": ["code": "jellyfin_unreachable", "message": "No."]])
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice == nil)
        rig.churn.answer("GET tv/people", ["people": [["id": "p1", "name": "Robin"]]])
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice != nil)
        #expect(rig.model.household?.map(\.name) == ["Robin"])
    }

    @Test func anOlderChurnOffersNobodyElse() async {
        let rig = await administrator()
        waiting(rig)
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice != nil)
        #expect(rig.model.household == nil)
    }

    @Test func withoutFaceIDNothingIsSignedInAndItIsOfferedAgain() async throws {
        let rig = await PhoneRig.ready()
        rig.owner.passes = false
        waiting(rig)
        await rig.model.checkWaitingDevices()
        let allowing = rig.model.allow(try #require(rig.model.waitingDevice))
        // The prompt goes at once, and isn't brought back while Face ID is up.
        #expect(rig.model.waitingDevice == nil)
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice == nil)
        await allowing.value
        #expect(!rig.churn.requested("POST tv/pair/ABC123/approve"))
        // Cancelled or failed: the TV is still waiting, so it is offered again.
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice?.code == "ABC123")
    }

    @Test func notNowIsNotAskedAgainButANewCodeIs() async throws {
        let rig = await PhoneRig.ready()
        waiting(rig)
        await rig.model.checkWaitingDevices()
        rig.model.putOff(try #require(rig.model.waitingDevice))
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice == nil)
        var startedOver = Self.livingRoom
        startedOver["code"] = "XYZ789"
        waiting(rig, [Self.livingRoom, startedOver])
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice?.code == "XYZ789")
    }

    @Test func dontAllowTellsChurn() async throws {
        let rig = await PhoneRig.ready()
        waiting(rig)
        rig.churn.answer("POST tv/pair/ABC123/deny", status: 204, [:] as [String: Any])
        await rig.model.checkWaitingDevices()
        await rig.model.deny(try #require(rig.model.waitingDevice)).value
        #expect(rig.churn.requested("POST tv/pair/ABC123/deny"))
        #expect(rig.model.waitingDevice == nil)
        #expect(rig.owner.reasons.isEmpty)
    }

    @Test func answeredElsewhereSaysSo() async throws {
        let rig = await PhoneRig.ready()
        waiting(rig)
        rig.churn.answer("POST tv/pair/ABC123/approve", status: 409,
                         ["error": ["code": "pairing_already_decided", "message": "done"]])
        await rig.model.checkWaitingDevices()
        await rig.model.allow(try #require(rig.model.waitingDevice)).value
        #expect(rig.model.deviceProblem == "Living Room TV was already answered, here or on another device.")
    }

    @Test func anOlderChurnOffersNothing() async {
        let rig = await PhoneRig.ready()
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice == nil)
        #expect(rig.churn.requested("GET tv/pairings/waiting"))
    }

    @Test func signedOutNothingIsAsked() async {
        let rig = PhoneRig()
        waiting(rig)
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice == nil)
        #expect(rig.churn.requests.isEmpty)
    }

    @Test func comingBackChecksForAWaitingTV() async {
        let rig = await PhoneRig.ready()
        waiting(rig)
        await rig.model.becameActive()
        #expect(rig.model.waitingDevice?.code == "ABC123")
    }

    @Test func signingOutForgetsTheWaitingTV() async {
        let rig = await PhoneRig.ready()
        waiting(rig)
        await rig.model.checkWaitingDevices()
        rig.model.signOut()
        #expect(rig.model.waitingDevice == nil)
    }
}
