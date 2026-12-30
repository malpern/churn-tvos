import ChurnAPI
import Foundation
import Testing
@testable import Churn

@MainActor
@Suite struct PhoneDestinationTests {
	@Test func explicitDestinationForMultiplePhonesAndBatchLimits() throws {
		let phones = try JSONDecoder().decode([DownloadPhone].self, from: Data(#"[{"id":"a","name":"iPhone"},{"id":"b","name":"iPhone"}]"#.utf8))
		#expect(SendMovies.initialPhone(phones).isEmpty)
		#expect(SendMovies.initialPhone([phones[0]]) == "a")
		#expect(SendMovies.initialPhone([phones[0]],retry:"b").isEmpty)
		#expect(SendMovies.initialPhone(phones,retry:"b")=="b")
		#expect(!SendMovies.canSend(to: "", selected: ["movie"]))
		#expect(!SendMovies.canSend(to: "b", selected: []))
		#expect(SendMovies.canSend(to: "b", selected: Set((0..<50).map { String($0) })))
		#expect(!SendMovies.canSend(to: "b", selected: Set((0..<51).map { String($0) })))
	}

	@Test func onlyTheSendingWindowPresentsConfirmation() {
		let first = MacNavigator(), second = MacNavigator()
		first.phoneConfirmation = .init(session:0, text: "Queued")
		#expect([first, second].compactMap { $0.phoneConfirmation?.text } == ["Queued"])
		#expect(second.phoneConfirmation == nil)
	}

	@Test func lockedKeychainCanRetry() async {
		let api=StubChurn(), route="GET auth/session"
		let store = MemoryPairingStore(household())
		store.pairingTemporarilyUnavailable = true
		let model = PhoneModel(services: PhoneServices(
			transport: api, store: store, defaults: freshDefaults(),
			cookies: MemoryCookieJar(), notices: FakeNotices(), activity: FakeActivity(),
			offline: OfflineLibrary(directory: freshFolder(), sessions: nil, artwork: StubChurn()),
			builtInServer: nil, demo: false, wait: { _ in try Task.checkCancellation() }))
		await model.start()
		#expect(model.waitingForUnlock)
		store.pairingTemporarilyUnavailable = false
		api.answer(route,["authenticated":true])
		await model.start()
		#expect(model.retryLaunch)
		api.answer(route,["authenticated":true,"user":StubChurn.sam])
		await model.start()
		#expect(!model.waitingForUnlock)
		#expect(model.phase == .ready)
		#expect(store.deletes == 0)
	}
}
