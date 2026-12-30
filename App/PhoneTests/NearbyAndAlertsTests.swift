import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// TVs signing in that this iPhone or Mac hears about: by Churn's push alert,
/// or on the Wi-Fi (Bonjour).
@MainActor
@Suite struct NearbyAndAlertsTests {
    static func tv(_ code: String, _ name: String) -> [String: Any] {
        ["code": code, "deviceName": name, "expiresAt": "2099-01-01T00:00:00Z"]
    }

    func waiting(_ rig: PhoneRig, _ devices: [[String: Any]]) {
        rig.churn.answer("GET tv/pairings/waiting", ["pairings": devices])
    }

    // MARK: Push alerts

    @Test func signingInRegistersForAlertsAndListensNearby() async {
        let rig = await PhoneRig.ready()
        #expect(rig.push.registered == 1)
        #expect(rig.nearby.running)
    }

    @Test func theTokenGoesToChurnThenNoticesAreAsked() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("POST sign-in-alerts", status: 204, [:] as [String: Any])
        let asked = rig.notices.asked
        await rig.push.tokenChanged(Data([0x0a, 0xff, 0x00, 0x7b, 1, 2, 3, 4]))
        #expect(rig.churn.requested("POST sign-in-alerts"))
        #expect(rig.notices.asked == asked + 1)
    }

    @Test(arguments: [404, 501])
    func aChurnThatCantAlertAsksNoPermission(status: Int) async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("POST sign-in-alerts", status: status, [:] as [String: Any])
        let asked = rig.notices.asked
        await rig.push.tokenChanged(Data([1, 2, 3, 4, 5, 6, 7, 8]))
        #expect(rig.notices.asked == asked)
    }

    @Test func foregroundRenewsPushAfterFailureOrServerRestart() async {
        let rig = await PhoneRig.ready()
        let token = Data([1, 2, 3, 4, 5, 6, 7, 8])
        rig.churn.answer("POST sign-in-alerts", status: 503, [:] as [String: Any])
        await rig.push.tokenChanged(token)
        await rig.model.becameActive()
        #expect(rig.push.registered == 2)
        rig.churn.answer("POST sign-in-alerts", status: 204, [:] as [String: Any])
        await rig.push.tokenChanged(token)
        await rig.model.becameActive()
        #expect(rig.push.registered == 3)
    }

    @Test func anAlertChecksForTheWaitingTVAtOnce() async {
        let rig = await PhoneRig.ready()
        waiting(rig, [Self.tv("ABC123", "Living Room TV")])
        rig.push.signInAlert()
        #expect(await eventually { rig.model.waitingDevice?.code == "ABC123" })
    }

    @Test func theDemoRegistersNothing() async {
        let rig = PhoneRig(demo: true)
        await rig.model.start()
        #expect(rig.push.registered == 0)
        #expect(!rig.nearby.running)
    }

    // MARK: Nearby

    @Test func aTVInTheRoomIsOfferedFirst() async {
        let rig = await PhoneRig.ready()
        waiting(rig, [Self.tv("AAA111", "Bedroom TV"), Self.tv("BBB222", "Living Room TV")])
        rig.nearby.hear(["BBB222"])
        #expect(await eventually { rig.model.waitingDevice?.code == "BBB222" })
        #expect(rig.model.isNearby(rig.model.waitingDevice!))
    }

    @Test func hearingANewCodeChecksAtOnce() async {
        let rig = await PhoneRig.ready()
        waiting(rig, [Self.tv("ABC123", "Living Room TV")])
        let before = rig.churn.requests.filter { $0 == "GET tv/pairings/waiting" }.count
        rig.nearby.hear(["ABC123"])
        #expect(await eventually { rig.model.waitingDevice?.code == "ABC123" })
        #expect(rig.churn.requests.filter { $0 == "GET tv/pairings/waiting" }.count > before)
    }

    @Test func aTVGoingQuietAsksNothing() async {
        let rig = await PhoneRig.ready()
        rig.nearby.hear(["ABC123"])
        _ = await eventually { rig.churn.requested("GET tv/pairings/waiting") }
        let before = rig.churn.requests.count
        rig.nearby.hear([])
        try? await Task.sleep(for: .milliseconds(50))
        #expect(rig.churn.requests.count == before)
        #expect(rig.model.nearbyCodes.isEmpty)
    }

    @Test func anOfferedTVStaysPutWhenAnotherIsHeard() async {
        let rig = await PhoneRig.ready()
        waiting(rig, [Self.tv("AAA111", "Bedroom TV")])
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice?.code == "AAA111")
        waiting(rig, [Self.tv("AAA111", "Bedroom TV"), Self.tv("BBB222", "Living Room TV")])
        rig.nearby.hear(["BBB222"])
        try? await Task.sleep(for: .milliseconds(50))
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice?.code == "AAA111")
    }

    @Test func signingOutStopsListeningAndAlerts() async {
        let rig = await PhoneRig.ready()
        rig.nearby.hear(["ABC123"])
        rig.model.signOut()
        #expect(!rig.nearby.running)
        #expect(rig.model.nearbyCodes.isEmpty)
        #expect(await eventually { rig.churn.requested("DELETE sign-in-alerts") })
    }

    // MARK: Sign In and Don't Allow on the alert

    static let alertDevice = WaitingDevice(code: "ABC123", deviceName: "Living Room TV", expiresAt: "", alertUserId: "sam")

    @Test(arguments:[true,false]) func oldAlertCannotAnswerAsTheNewAccount(allow: Bool) async throws {
        let rig = PhoneRig(signedIn: household([("sam","Sam"),("lee","Lee")],current:"sam"))
        for data in [["code":"ABC123","userId":"lee"], ["code":"ABC123"]] {
            let device = try #require(RemotePush.device(["churnSignIn":data]))
            await rig.push.answered(device, allow)
            #expect((rig.model.deviceProblem != nil) == (data["userId"] == nil))
        }
        #expect(rig.churn.requests.isEmpty)
    }

    @Test(arguments:[true,false]) func legacyAlertRequiresInAppApproval(allow: Bool) async throws {
        let rig = await PhoneRig.ready()
        waiting(rig, [Self.tv("ABC123", "Living Room TV")])
        let legacy = try #require(RemotePush.device(["churnSignIn":["code":"ABC123"]]))
        await rig.push.answered(legacy,allow)
        #expect(rig.model.waitingDevice?.code == "ABC123")
        #expect(rig.model.deviceProblem == nil)
        #expect(!rig.churn.requested("POST tv/pair/ABC123/approve"))
        #expect(!rig.churn.requested("POST tv/pair/ABC123/deny"))
    }

    @Test(arguments: [true, false]) func authenticatedRenewalHintRestoresPush(active: Bool) async {
        let rig = await PhoneRig.ready()
        rig.model.appIsActive = { active }
        rig.churn.answer("GET auth/session", ["authenticated":true,"user":StubChurn.sam],
                         headers:["Churn-Registration-Required":"true"])
        let before = rig.push.registered
        await rig.push.answered(Self.alertDevice,true)
        #expect(rig.push.registered == before + (active ? 1 : 0))
    }

    @Test func signInOnTheAlertApprovesIt() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET auth/session", ["authenticated":true,"user":StubChurn.sam])
        rig.churn.answer("POST tv/pair/ABC123/approve", ["status": "approved", "device": [:] as [String: Any]])
        await rig.push.answered(Self.alertDevice, true)
        #expect(rig.churn.requested("POST tv/pair/ABC123/approve"))
        // iOS had the phone unlocked; the app doesn't ask for Face ID again.
        #expect(rig.owner.reasons.isEmpty)
        #expect(rig.model.deviceProblem == nil)
    }

    @Test func dontAllowOnTheAlertRefusesIt() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET auth/session", ["authenticated":true,"user":StubChurn.sam])
        rig.churn.answer("POST tv/pair/ABC123/deny", ["status": "denied"])
        await rig.push.answered(Self.alertDevice, false)
        #expect(rig.churn.requested("POST tv/pair/ABC123/deny"))
        #expect(!rig.churn.requested("POST tv/pair/ABC123/approve"))
    }

    @Test func launchedInTheBackgroundItUsesTheSavedSignIn() async {
        // Not started: no library opened, as when iOS wakes the app for the button.
        let rig = PhoneRig(signedIn: household([("sam","Sam"),("lee","Lee")],current:"sam"))
        rig.churn.answer("GET auth/session", ["authenticated":true,"user":StubChurn.sam])
        rig.churn.answer("POST tv/pair/ABC123/approve", ["status": "approved", "device": [:] as [String: Any]])
        await rig.push.answered(Self.alertDevice, true)
        #expect(rig.churn.requested("POST tv/pair/ABC123/approve"))
    }

    @Test func anAnsweredAlertIsNotOfferedAgain() async {
        let rig = await PhoneRig.ready()
        waiting(rig, [Self.tv("ABC123", "Living Room TV")])
        rig.churn.answer("GET auth/session", ["authenticated":true,"user":StubChurn.sam])
        rig.churn.answer("POST tv/pair/ABC123/approve", ["status": "approved", "device": [:] as [String: Any]])
        await rig.push.answered(Self.alertDevice, true)
        await rig.model.checkWaitingDevices()
        #expect(rig.model.waitingDevice == nil)
    }

    @Test func aFailedSignInIsShownWhenTheAppOpens() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET auth/session", ["authenticated":true,"user":StubChurn.sam])
        rig.churn.answer("POST tv/pair/ABC123/approve", status: 404,
                         ["error": ["code": "not_found", "message": "gone"]])
        await rig.push.answered(Self.alertDevice, true)
        #expect(rig.model.deviceProblem == "Living Room TV stopped waiting. Start again on it.")
    }

    @Test func signOutDuringStartupCannotReinstallPush() async {
        let rig = PhoneRig(signedIn: household())
        let release = AsyncStream<Void>.makeStream()
        _ = rig.churn.suspend("GET auth/session", until:release.stream)
        let opening = Task { await rig.model.start() }
        let started = await eventually { rig.churn.requested("GET auth/session") }
        rig.model.signOut()
        release.continuation.finish()
        await opening.value
        #expect(started)
        #expect(rig.model.phase != .ready)
        #expect(rig.push.registered == 0)
    }

    @Test func backgroundFetchAloneDoesNotReenableAlerts() async {
        let rig = PhoneRig(signedIn: household())
        _ = await rig.model.checkInBackground()
        #expect(rig.push.registered == 0)
        await rig.model.becameActive()
        #expect(rig.push.registered == 1)
    }

    @Test func failedKeychainDeletionCannotRestoreTheOldRecipient() async {
        let rig = await PhoneRig.ready()
        rig.store.failsToDelete = true
        rig.model.signOut()
        let reopened = PhoneRig(signedIn:rig.store.saved,defaults:rig.defaults)
        await reopened.push.answered(Self.alertDevice,true)
        _ = await reopened.model.checkInBackground()
        await reopened.model.start()
        #expect(!reopened.churn.requested("GET auth/session"))
        #expect(!reopened.churn.requested("POST tv/pair/ABC123/approve"))
        #expect(reopened.model.phase != .ready)
    }

    @Test func signedOutTheButtonsDoNothing() async {
        let rig = PhoneRig()
        await rig.push.answered(Self.alertDevice, true)
        #expect(rig.churn.requests.isEmpty)
    }

    @Test(arguments: [true,false], ["mismatch","expired","signOut","cancel"])
    func alertCannotActAfterSessionChange(allow:Bool, change:String) async {
        let rig = await PhoneRig.ready()
        var user = StubChurn.sam
        if change == "mismatch" { user["id"] = "lee" }
        rig.churn.answer("GET auth/session", ["authenticated":change != "expired","user":user])
        let release = AsyncStream<Void>.makeStream()
        let started = rig.churn.suspend("GET auth/session",until:release.stream)
        let action = Task { await rig.push.answered(Self.alertDevice,allow) }
        for await _ in started { break }
        if change == "signOut" { rig.model.signOut() }
        if change == "cancel" { action.cancel() }
        release.continuation.finish()
        await action.value
        #expect(!rig.churn.requested("POST tv/pair/ABC123/approve"))
        #expect(!rig.churn.requested("POST tv/pair/ABC123/deny"))
    }

    @Test func theAlertsButtonsAndPayloadAreRead() {
        #expect(RemotePush.answer(RemotePush.allowAction) == true)
        #expect(RemotePush.answer(RemotePush.denyAction) == false)
        #expect(RemotePush.answer("com.apple.UNNotificationDefaultActionIdentifier") == nil)
        let device = RemotePush.device(["churnSignIn": ["code": "ABC123", "deviceName": "Living Room TV", "userId":"sam"]])
        #expect(device?.alertUserId == "sam")
        #expect(device?.code == "ABC123")
        #expect(device?.deviceName == "Living Room TV")
        #expect(RemotePush.device(["churnSignIn": ["code": "XYZ789"]])?.deviceName == "the TV")
        #expect(RemotePush.device(["churnSignIn": ["code": ""]]) == nil)
        #expect(RemotePush.device([:]) == nil)
    }
}
