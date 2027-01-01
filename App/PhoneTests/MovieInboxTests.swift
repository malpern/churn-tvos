#if os(iOS)
import Foundation
import ChurnAPI
import ChurnPlayback
import Testing
@testable import Churn

@MainActor private func restored() async -> PhoneRig {
	let fx = paired()
	await fx.restore()
	return fx
}
@MainActor private func ready(wifi:Bool=false) async -> PhoneRig {
	let fx = await PhoneRig.ready()
	if wifi { fx.useWiFi() }
	return fx
}
@MainActor private func received() async -> PhoneRig {
	let fx = await offered()
	await fx.poll()
	return fx
}
@MainActor private func offered() async -> PhoneRig {
	let fx = await ready()
	fx.movie()
	return fx
}
@MainActor private func paired(_ d:UserDefaults=freshDefaults())->PhoneRig { PhoneRig(signedIn:household(),defaults:d) }
@MainActor private func paired(waiting gate:Signal)->PhoneRig { PhoneRig(signedIn:household(),reconnecting:Task { await gate.wait() }) }

private extension AsyncStream where Element == Void {
	func wait() async { for await _ in self { break } }
}

@MainActor private var episodeKey:String { "episodeSaves."+PhoneModel.scope(StubChurn.baseURL.absoluteString,"sam") }
private let logoutRoute = "POST auth/logout"
private let cleanupKey = "offlineCleanupRequired"
private let pairStart = "POST tv/pair/start"
private let pairPoll = "GET tv/pair/ABC123"
private let subtitles = "GET playback/items/j1/subtitles/2"
private let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n"
private let inbox = "POST iphone-downloads/inbox"
private let auth = "GET auth/session"
private let catalog = "GET library"
private let claim = "POST ready-alerts/claim"
private let sonarr="GET library/shows/sonarr/7"
private let episodeURL = "GET playback/items/ep"
private let video = "GET playback/items/j1"
private let feed = "GET activity"
private struct Signal: Sendable {
	private let pair = AsyncStream<Void>.makeStream()
	var stream:AsyncStream<Void> { pair.stream }
	func finish() { pair.continuation.finish() }
	func wait() async { await stream.wait() }
	func check(_ task:Task<Void,Never>) async {
		await withTaskCancellationHandler { await task.value } onCancel: { task.cancel(); finish() }
		finish()
	}
}

@MainActor private extension PhoneRig {
	var posted:[Arrival] { notices.allPosted }
	var film:OfflineTitle? { shelf.title("j1") }
	var movieIssue:String? { shelf.problems["j1"] }
	var episodeIssue:String? { shelf.problems["ep"] }
	var api:StubChurn { churn }
	var incoming:[MovieTransfer] { model.movieInbox }
	func pending() throws -> PhoneModel.EpisodeSave { try #require(saves.first) }
	func reloadSaves() { model.restoreEpisodeSaves() }
	var saves:[PhoneModel.EpisodeSave] { model.episodeSaves }
	func reply(_ route:String,status:Int=200,_ json:Any) { churn.answer(route,status:status,json) }
	func sent(_ route:String)->Bool { churn.requested(route) }
	func hold(_ route:String,_ gate:Signal)->AsyncStream<Void> { churn.suspend(route,until:gate.stream) }
	var hasEpisode:Bool { shelf.hasTransferOrCopy("ep") }
	var hasMovie:Bool { shelf.hasTransferOrCopy("j1") }
	var shelf: OfflineLibrary { model.offline }
	func approve() {
		reply(pairStart,Fixture.pairing())
		reply(pairPoll,Fixture.approved)
	}
	func pairHere() async -> Bool {
		approve()
		return await model.signInHere(StubChurn.baseURL){_ in}
	}
	func requireCleanup() { defaults.set(true,forKey:cleanupKey) }
	func logout() { model.signOut() }
	func idle() { reply(feed,["items":[] as [Any]]) }
	func useWiFi() { model.downloadWiFi = true }
	func reads(_ route:String)->Int { churn.requests.filter { $0 == route }.count }
	var libraryReads:Int { reads(catalog) }
	var received:[String]? { api.body(of:inbox)?["received"] as? [String] }
	func start() async { await model.start() }
	func activate() async { await model.becameActive() }
	func refresh() async { await model.refresh() }
	/// Real time, so a slow Mac needs plenty of it. It returns as soon as the refresh is done.
	func background(_ seconds:Int = 300) async { await model.phoneRefresh(until:.now + .seconds(seconds)) }
	func poll(_ seconds:Int?=nil) async { await model.checkQueuedDownloads(until:seconds.map { .now + .seconds($0) }) }
	func alerts() async { _ = await model.checkBackgroundArrivals() }
	func restore() async { await model.restoreBackgroundSession() }

	func downloadPair(_ client:ChurnClient) async throws {
		for id in ["j1","j2"] {
			try captions(id)
			await shelf.download(id,seriesId:nil,client:client,automaticWiFi:true)
		}
	}
	func episode() { churn.answer(episodeURL,Fixture.playback("ep")) }
	func videoReady() { churn.answer(video, Fixture.playback()) }

	func seedVideo(_ base: URL = StubChurn.baseURL, id:String = "j1") async {
		let client = ChurnClient(baseURL: base, token: "old", transport: churn)
		churn.answer("GET playback/items/"+id,Fixture.playback(id))
		await shelf.download(id, seriesId:nil, client:client)
	}

	func saveMovie(_ id:String = "j1") async throws {
		if let client = model.client {
			churn.answer("GET playback/items/"+id,Fixture.playback(id))
			await shelf.download(id, seriesId:nil, client:client)
		} else { await seedVideo(id:id) }
		let source = folder.appending(path: UUID().uuidString + ".mp4")
		try Data([1]).write(to:source)
		shelf.fileArrived(id, at:source, response:HTTPURLResponse(url:StubChurn.baseURL,statusCode:200,httpVersion:nil,headerFields:nil))
		shelf.finished(id,error:nil)
		try #require(shelf.playableURL(id) != nil)
		shelf.played(id, positionTicks: 120000000, sent: false)
	}

	func readyDune() async throws {
		try await restoreArrival()
		duneArrived()
	}
	func duneArrived() { churn.answer(catalog, ["state":"ok","items":StubChurn.library + [Fixture.duneInLibrary]]) }
	func restoreArrival(cold:Bool = false) async throws {
		var list = ArrivalList()
		list.add(try decode(Fixture.dune), at: .now)
		defaults.set(try JSONEncoder().encode(list), forKey:"arrivals.sam")
		if !cold { await restore() }
	}
	func switchAccount() async {
		let ready = Signal()
		model.onceReady { ready.finish() }
		var person = StubChurn.sam
		person["id"] = "other"
		churn.answer(auth, ["authenticated":true,"user":person])
		churn.answer(pairStart, Fixture.pairing())
		churn.answer(pairPoll, ["status":"approved","token":"next","user":person])
		model.signIn(presenting: FakeApprovalPage())
		await ready.wait()
		#expect(store.saved?.current?.userId == "other")
	}
	func captions(_ id:String) throws {
		var reply = Fixture.playback(id)
		var item = try #require(reply["item"] as? [String: Any])
		item["subtitles"] = [["index":2,"title":"English","language":"eng","url":"/api/v1/playback/items/"+id+"/subtitles/2"]]
		reply["item"] = item
		churn.answer("GET playback/items/"+id, reply)
	}
	func seedCookie() throws {
		let client = ChurnClient(baseURL:StubChurn.baseURL,token:"token-sam",transport:api)
		cookies.setCookie(try #require(client.sessionCookie))
	}
	func otherUser() { signedIn(["id":"other","name":"Other","isAdmin":false]) }
	func signedIn(_ person:[String:Any]) { churn.answer(auth,["authenticated":true,"user":person]) }
	func emptyInbox(_ id:String="p") { api.answer(inbox,["phoneId":id,"requests":[]] as [String:Any]) }
	func inboxOutage() { churn.answer(inbox,status:503,[:]) }
	func permission(_ on:Bool) { reply(auth,["authenticated":true,"user":StubChurn.sam,"downloads":on]) }
	func disconnect() { api.offline=true }
	func reconnect() { api.offline=false }
	func revoke() { churn.answer(auth, status:401, [:]) }
	func playbackOutage() { churn.answer(video, status:503, [:]) }
	func movie(phone:String="p", id:String="one", item:String="j1") {
		churn.answer(inbox, ["phoneId": phone, "requests": [["id": id, "itemId": item]]])
	}
}

extension OfflineLibraryTests {
	@Test func manualWiFi() async throws {
		let fx = await ready()
		try fx.captions("j1")
		await fx.shelf.download("j1",seriesId:nil,client:try #require(fx.client))
		#expect(!fx.api.restricted(video))
		#expect(fx.film?.wifiOnly == true)
		for route in [subtitles,"GET library/images/j1"] { #expect(fx.api.restricted(route)) }
		fx.permission(false)
		fx.useWiFi()
		fx.reply(subtitles,vtt)
		await fx.poll()
		#expect(fx.shelf.captions("j1") != nil)
	}

	@Test(arguments:[true,false]) func retryKeepsWiFi(auto:Bool) async {
		var starts = [Bool]()
		let shelf = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, startAutomaticTransfer: { _, wifi in
			starts.append(wifi)
			if starts.count == (auto ? 2:1) { throw URLError(.cannotCreateFile) }
		})
		churn.answer(video, Fixture.playback())
		await shelf.allowCellular(true, client: client)
		await shelf.download("j1", seriesId: nil, client: client, automaticWiFi:auto)
		shelf.finished("j1", error: URLError(.networkConnectionLost))
		await shelf.download("j1", seriesId:nil, client:client,automaticWiFi:!auto)
		#expect(shelf.title("j1")?.automaticWiFi == true)
		await shelf.download("j1", seriesId:nil, client:client)
		#expect(starts == (auto ? [true,true,true]:[true,true]))
	}

	@Test func posterFairness() async {
		let shelf = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, startAutomaticTransfer: { _,_ in })
		for id in ["j1", "j2", "j3", "j4"] {
			churn.answer("GET playback/items/" + id, Fixture.playback(id))
			await shelf.download(id, seriesId:nil, client:client, automaticWiFi:true)
		}
		let now = Date(timeIntervalSince1970: 1800000000)
		await shelf.resumeExtras(client, now:now) { true }
		#expect(shelf.shelf.titles.filter { $0.retryExtrasAfter != nil }.count == 3)
		let reopened = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
		await reopened.resumeExtras(client, now:now.addingTimeInterval(7200)) { true }
		#expect(reopened.shelf.titles.filter { $0.retryExtrasAfter != nil }.count == 4)
	}
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct MovieInboxTests {
	@Test func respectsLowDataMode() {
		let base = URLSessionConfiguration.ephemeral
		base.allowsConstrainedNetworkAccess = true
		#expect(!OfflineLibrary.wifiOnly(base).allowsConstrainedNetworkAccess)
	}


	@Test func preservesManualError() async throws {
		let fx = await ready()
		let client = try #require(fx.client)
		fx.playbackOutage()
		await fx.shelf.download("j1", seriesId: nil, client: client)
		try #require(fx.movieIssue != nil)
		fx.movie()
		await fx.poll()
		#expect(fx.movieIssue != nil)
		await fx.model.dismissTransfer(try #require(fx.incoming.first))
		#expect(fx.movieIssue != nil)
	}

	@Test func fairBackgroundTurns() async {
		let model = await PhoneRig.ready().model
		for expected in [1, 2, 3, 1] {
			for key in ["episodes","movies"] {
				#expect(model.backgroundOrder([1,2,3],queue:key,background:true).first == expected)
			}
			#expect(model.backgroundOrder([1, 2, 3], queue: "movies", background: false).first == 1)
		}
	}

	@Test func cellularCannotRestart() async throws {
		let fx = await ready()
		let offline = fx.shelf
		fx.reply(inbox, ["phoneId": "12345678a", "requests": [
			["id": "one", "itemId": "j1"], ["id": "two", "itemId": "j3"], ["id": "three", "itemId": "unknown"]
		]])
		fx.videoReady()
		await offline.allowCellular(true, client: fx.client)
		await fx.poll()
		#expect(fx.model.downloadPhoneCode == "12345678a")
		#expect(fx.incoming.count == 3)
		#expect(!fx.sent(video))
		fx.useWiFi()
		await fx.poll()
		let movie = try #require(offline.title("j1"))
		#expect(movie.wifiOnly == true)
		#expect(movie.automaticWiFi == true)
		#expect(!fx.sent("GET playback/items/j3"))
		#expect(!fx.sent("GET playback/items/unknown"))
		#expect(fx.received == ["one"])
		offline.onCellular = true
		await offline.allowCellular(true, client: fx.client)
		#expect(offline.title("j1")?.downloadID == movie.downloadID)
		await fx.poll()
		#expect(offline.title("j1")?.downloadID == movie.downloadID)
		fx.logout()
		#expect(fx.incoming.isEmpty)
	}

	@Test func retryUsesWiFi() async throws {
		let fx = await ready()
		let client = try #require(fx.client)
		fx.videoReady()
		await fx.shelf.allowCellular(true, client: client)
		await fx.shelf.download("j1", seriesId: nil, client: client, automaticWiFi: true)
		fx.shelf.finished("j1", error: ChurnError.invalidAddress)
		#expect(!fx.hasMovie)
		await fx.shelf.download("j1", seriesId: nil, client: client)
		#expect(fx.hasMovie)
		#expect(fx.film?.wifiOnly == true)
		#expect(fx.api.restricted(video))
	}

	@Test func wifiLossRetries() async {
		let fx = await offered()
		fx.videoReady()
		fx.api.lose(video)
		fx.useWiFi()
		await fx.poll()
		#expect(fx.movieIssue == nil)
		#expect(fx.failedRequests.isEmpty)
		await fx.poll()
		#expect(fx.hasMovie)
	}

	@Test func durableCancellation() async throws {
		let fx = await received()
		let entry = try #require(fx.incoming.first)
		fx.inboxOutage()
		fx.reply(logoutRoute, status:503, [:])
		await fx.model.dismissTransfer(entry)
		fx.logout()
		let next = paired(fx.defaults)
		await next.start()
		next.movie()
		next.useWiFi()
		await next.poll()
		#expect(next.received == ["one"])
		#expect(!next.api.requested(video))
	}

	@Test(arguments:[true,false]) func defersCleanup(expired:Bool) async {
		let gate = Signal()
		defer { gate.finish() }
		let fx = expired ? paired() : paired(waiting:gate)
		fx.requireCleanup()
		await fx.model.phoneRefresh(until:expired ? .now : .now + .seconds(30)) { true }
		#expect(fx.phase == .launching)
		#expect(fx.defaults.bool(forKey:cleanupKey))
		if expired { #expect(!fx.downloadWiFi) }
	}

	@Test func waitingCancellation() async throws {
		let fx = await ready()
		fx.movie(phone:"phone")
		await fx.poll()
		let entry = try #require(fx.incoming.first)
		await fx.model.dismissTransfer(entry)
		#expect(fx.incoming.isEmpty)
		#expect(fx.received == ["one"])
		#expect(!fx.sent(video))
	}

	@Test func persistentMovieError() async {
		let fx = await ready(wifi:true)
		fx.movie(phone:"phone")
		fx.playbackOutage()
		await fx.poll()
		#expect(fx.movieIssue != nil)
		let next = paired(fx.defaults)
		await next.start()
		next.movie(phone:"phone")
		next.videoReady()
		next.useWiFi()
		await next.poll()
		#expect(!next.api.requested(video))
	}

	@Test func manualCancellation() async throws {
		let fx = await ready()
		try fx.captions("j1")
		let client = try #require(fx.client)
		let gate = Signal()
		let start = fx.api.suspend(video,until:gate.stream,completed:true)
		let task = Task { await fx.shelf.download("j1",seriesId:nil,client:client) }
		await start.wait()
		task.cancel()
		gate.finish()
		await task.value
		#expect(fx.sent(subtitles) || fx.film?.pendingCaptions == true)
	}

	@Test func subtitlesAfterCancellation() async throws {
		let art = PausedArtwork()
		let fx = PhoneRig(signedIn: household(), artwork: art)
		await fx.start()
		fx.useWiFi()
		fx.movie(phone:"phone")
		try fx.captions("j1")
		fx.reply(subtitles, vtt)
		let poll = Task { await fx.poll() }
		await art.started.wait()
		let transfer = try #require(fx.film?.downloadID)
		poll.cancel()
		art.resume.finish()
		await poll.value
		await fx.poll()
		#expect(fx.film?.downloadID == transfer)
		#expect(fx.api.restricted(subtitles))
		#expect(fx.shelf.captions("j1")?.contains("Hello") == true)
	}

	@Test func artworkCancellation() async throws {
		let art = PausedArtwork()
		let fx = PhoneRig(signedIn: household(), artwork: art)
		await fx.start()
		fx.useWiFi()
		fx.movie(phone:"phone")
		fx.videoReady()
		let poll = Task { await fx.poll() }
		await art.started.wait()
		let removed = fx.incoming.isEmpty
		await fx.shelf.remove("j1")
		art.resume.finish()
		await poll.value
		#expect(removed)
		#expect(fx.received == ["one"])
	}

	@Test func validatesOnActivation() async {
		let fx = await restored()
		fx.revoke()
		await fx.model.refreshDownloads(active:false)
		#expect(fx.client != nil)
		await fx.activate()
		#expect(fx.client == nil)
		#expect(fx.store.load() == nil)
	}

	@Test func confirmsCachedRequest() async {
		let fx = await received()
		fx.inboxOutage()
		fx.videoReady()
		fx.useWiFi()
		await fx.poll()
		#expect(!fx.hasMovie)
		fx.emptyInbox()
		await fx.poll()
		#expect(fx.incoming.isEmpty)
		#expect(!fx.hasMovie)
	}

	@Test func logoutCookieIsolation() async throws {
		let fx = await ready()
		let client = try #require(fx.client)
		let other = client.signedIn(with: "next")
		fx.cookies.setCookie(try #require(other.sessionCookie))
		fx.reply(logoutRoute, [:])
		try await client.signOutPhone()
		#expect(fx.api.cookieFree(logoutRoute))
	}

	@Test(arguments:[true,false]) func cleanupBeforeRestore(paired:Bool) async throws {
		let fx = PhoneRig(signedIn: paired ? household() : nil)
		await fx.seedVideo()
		try #require(fx.film != nil)
		fx.requireCleanup()
		if paired { await fx.restore() } else { await fx.start() }
		#expect(fx.film == nil)
		#expect(!fx.defaults.bool(forKey: cleanupKey))
	}

	@Test func revocationClearsTransfers() async throws {
		let fx = paired()
		let saved = TopShelfSnapshot(inProgress: [.init(id: "j2", title: "Paddington 2", subtitle: nil, progress: 0.5,
														pageId: "j2", imageItemId: "j2", imageKind: "Backdrop")],
									 upNext: [])
		try fx.widgets.save(saved)
		let client = ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: fx.churn)
		fx.videoReady()
		await fx.shelf.download("j1", seriesId: nil, client: client)
		try #require(fx.hasMovie)
		fx.revoke()
		await fx.start()
		#expect(fx.widgets.load() == .empty)
		#expect(fx.notices.clears > 0)
		#expect(!fx.hasMovie)
	}

	@Test func selectedDestination() async throws {
		let fx = await ready()
		let client = try #require(fx.client)
		fx.reply("GET iphone-downloads", ["phones": [["id": "one", "name": "iPhone"]]])
		let phones = try await client.downloadPhones()
		#expect(phones.map(\.id) == ["one"])
		fx.reply("POST iphone-downloads", status: 204, [:])
		try await client.queueMovies(["j1", "j2"], on: "one")
		let body = fx.api.body(of: "POST iphone-downloads")
		#expect(body?["phoneId"] as? String == "one")
		#expect(body?["itemIds"] as? [String] == ["j1", "j2"])
	}
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct EpisodeSaveTests {
	private let library = "GET library/shows/jellyfin/j3"
	private let grab = "POST library/shows/sonarr/7/releases/grab"

	private func available(_ fx:PhoneRig) { fx.reply(library,show(ready:true)) }
	private func show(_ id: Int = 7, ready: Bool = false, number: Int = 1, status:String? = nil,item:String="ep") -> [String: Any] {
		var episode: [String: Any] = ["key": "e", "title": "Pilot", "seasonNumber": 28, "episodeNumber": number,
									  "airDate": "2020-01-01", "availability": ready ? "jellyfin" : "missing"]
		if let status { episode["download"] = ["status":status=="failed" ? "warning":status,"failed":status=="failed","progress":90] }
		if ready { episode["jellyfinId"] = item }
		return ["sonarrId": id, "series": ["title": "Show"],
				"seasons": [["seasonNumber": 28, "name": "Season 28", "episodeCount": 1, "availableCount": ready ? 1 : 0]],
				"episodes": [episode]]
	}

	private func onWiFi() async throws -> PhoneRig {
		let fx=try await request()
		fx.useWiFi()
		return fx
	}

	private func request(logout:Bool=false,late:Bool=false,revoked:Bool=false,outage:Bool=false,rejected: Bool = false, fromSearch: Bool = false) async throws -> PhoneRig {
		let fx = revoked || outage ? await restored() : await ready()
		fx.reply(library, show())
		let release: [String: Any] = ["id": "one", "title": "Show.S28E01.1080p.WEB-DL.x264", "canGrab": true,
									  "seeders": 40, "sizeBytes": 2000000000, "mappedEpisodeCount": 1, "searchSeasonNumber": 28]
		fx.reply("GET library/shows/sonarr/7/releases", ["state": "ready", "fetchedAt": "2026-12-06T11:00:00.000Z",
																  "groups": [["tier": 2, "label": "1080p", "releases": [release]]]])
		fx.reply(grab, status: rejected ? 502 : 204, [:])
		let source: ShowGetting.Source
		if fromSearch {
			let result = try JSONDecoder().decode(SearchResult.self, from: Data(#"{"key":"show","kind":"series","title":"Localized","tvdbId":400001}"#.utf8))
			source = .search(result)
			fx.reply("POST requests", ["status": "added", "title": "Localized", "id": 7])
			fx.reply(sonarr, show())
		} else {
			source = .jellyfin("j3")
		}
		let getting = try #require(fx.model.showGetting(source))
		await getting.load()
		let episode = try #require(getting.detail?.episodes.first)
		if outage { fx.api.lose(auth) }
		if revoked { fx.revoke() }
		let gate=Signal()
		let started = late ? fx.api.suspend("GET library/shows/sonarr/7/releases",until:gate.stream,completed:true) : nil
		let tap=fx.model.getAndSave(episode,getting:getting,seriesId:fromSearch ? nil : "j3")
		await started?.wait()
		if logout { fx.logout() }
		gate.finish()
		await tap.value
		if outage {
			#expect(getting.notice != nil)
			#expect(!fx.sent(grab))
			return fx
		}
		if logout || revoked { return fx }
		try #require(fx.sent(grab))
		return fx
	}

	@Test func lateLogout() async throws {
		let fx = try await request(logout:true,late:true)
		#expect(!fx.sent(grab))
	}

	@Test func changedTransferOwner() async {
		let fx=paired()
		fx.disconnect()
		await fx.start()
		fx.reconnect()
		fx.otherUser()
		#expect((try? await fx.model.transferClient(fx.model.signOuts)) == nil)
	}

	@Test func validationOutage() async throws { _ = try await request(outage:true) }

	@Test func libraryOutage() async {
		let fx = await restored()
		fx.idle()
		fx.reply(catalog,status:503,[:])
		await fx.model.refreshDownloads()
		await fx.model.refreshDownloads()
		#expect(fx.libraryReads == 1)
	}

	private func age(_ fx:PhoneRig) throws {
		var row=try fx.pending()
		row.retryUntil = .distantPast
		fx.defaults.set(try JSONEncoder().encode([row]),forKey:episodeKey)
		fx.reloadSaves()
	}

	@Test func revokedDuringCaptions() async throws {
		let fx=await ready(wifi:true)
		fx.movie()
		try fx.captions("j1")
		let gate=Signal()
		let started=fx.hold(subtitles,gate)
		let task=Task { await fx.poll() }
		await started.wait()
		fx.permission(false)
		_ = try? await fx.model.transferClient(fx.model.signOuts)
		gate.finish()
		await task.value
		#expect(!fx.sent("GET library/images/j1"))
	}

	@Test func disabledDownloads() async throws {
		let fx=try await request()
		fx.movie()
		await fx.poll()
		fx.useWiFi()
		available(fx)
		fx.episode()
		fx.videoReady()
		for on in [false,true] {
			fx.permission(on)
			await fx.poll()
			#expect(fx.hasMovie==on && fx.hasEpisode==on)
			if !on { #expect(!fx.incoming.isEmpty && !fx.saves.isEmpty) }
		}
	}

	@Test func freshCancellation() async throws {
		let fx=try await request()
		fx.useWiFi()
		for state in ["cancelled","downloading"] {
			fx.reply(library,show(status:state))
			await fx.poll()
			try #require(fx.saves.count==1)
		}
		available(fx)
		fx.episode()
		await fx.poll()
		#expect(fx.hasEpisode)
	}

	@Test func backgroundTakesOver() async throws {
		let fx=try await request()
		fx.useWiFi()
		let started=fx.api.suspend(library)
		let poll=Task { await fx.poll() }
		await started.wait()
		poll.cancel()
		available(fx)
		fx.episode()
		await fx.poll(30)
		await poll.value
		#expect(fx.hasEpisode)
	}

	@Test(arguments:[true,false]) func abandonedTap(logout:Bool) async throws {
		let fx=try await request(logout:logout,revoked:!logout)
		#expect(!fx.sent(grab))
		#expect(fx.saves.isEmpty)
	}

	@Test(arguments:["cancelled","failed","expired","account","again"]) func abandonedEpisode(_ reason:String) async throws {
		let fx = try await request(fromSearch:true)
		try age(fx)
		fx.useWiFi()
		if reason == "account" {
			fx.otherUser()
			_ = fx.api.suspend(feed)
		} else if reason == "expired" {
			var record = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fx.saves)) as? [[String:Any]])
			record[0]["expires"] = 0
			let key=episodeKey
			fx.defaults.set(try JSONSerialization.data(withJSONObject:record),forKey:key)
			fx.disconnect()
			fx.reloadSaves()
			#expect(fx.saves.isEmpty)
		} else {
			fx.reply(sonarr,show(status:reason=="again" ? "failed":reason))
			await fx.poll()
			func getAgain() async throws {
				let getting=try #require(fx.model.showGetting(.jellyfin("j3")))
				await getting.load()
				let episode=try #require(getting.detail?.episodes.first)
				await fx.model.getAndSave(episode,getting:getting,seriesId:"j3").value
			}
			if reason=="again" {
				let old=try fx.pending().expires
				try await getAgain()
				#expect((fx.saves.first?.expires ?? .distantPast)>old)
				#expect(fx.failedRequests.isEmpty && fx.saves.count==1)
				let id=try fx.pending().id
				let gate=Signal()
				let started=fx.hold(grab,gate)
				let task=Task { try await getAgain() }
				await started.wait()
				fx.model.cancelSave(id)
				gate.finish()
				try await task.value
				#expect(fx.saves.isEmpty)
				return
			}
			if reason=="failed" {
				let next=paired(fx.defaults)
				await next.start()
				let request=try #require(next.episodeSaves.first)
				let retryRoute="POST library/shows/sonarr/7/releases/refresh"
				var last=next.failedRequests
				try #require(!last.isEmpty)
				next.api.answer(retryRoute,["state":"ready","groups":[]] as [String:Any])
				for number in [2,1,0] {
					next.api.answer(sonarr,number==0 ? show(status:"cancelled"):show(number:number))
					await next.model.retryEpisode(request)
					if number==0 { #expect(!next.failedRequests.isEmpty) } else { #expect(next.failedRequests != last) }
					last=next.failedRequests
				}
				next.api.answer(sonarr,show(status:"downloading"))
				await next.model.retryEpisode(request)
				#expect((next.episodeSaves.first?.expires ?? .distantPast)>request.expires)
				fx.reply(retryRoute,["state":"searching","groups":[]] as [String:Any])
				let gate=Signal()
				let started=fx.hold(grab,gate)
				let retry=Task { await fx.model.retryEpisode(request) }
				await started.wait()
				defer { gate.finish() }
				try await getAgain()
				#expect(fx.reads(grab)==2)
				fx.reply(library,show(number:2))
				try await getAgain()
				let other=try #require(fx.saves.first{$0.number==2})
				fx.model.cancelSave(other.id)
				await fx.model.retryEpisode(request)
				fx.model.cancelSave(request.id)
				#expect(fx.saves.count == 1)
				gate.finish()
				await retry.value
				#expect((fx.saves.first?.expires ?? .distantPast)>request.expires)
				for status in ["failed","downloading"] {
					fx.reply(sonarr,show(status:status))
					await fx.poll()
					#expect(fx.failedRequests.isEmpty)
				}
				#expect(fx.reads(grab)==3)
				#expect(fx.failedRequests.isEmpty)
				fx.model.cancelSave(request.id)
			}
		}
		available(fx)
		fx.episode()
		await fx.poll(20)
		if reason=="account" {
			fx.signedIn(StubChurn.sam)
			_ = await fx.pairHere()
			#expect(fx.saves.count==1)
			return
		}
		#expect(!fx.sent(episodeURL))
		#expect(fx.saves.isEmpty)
	}

	@Test(arguments:["failed","cancelled","downloading"]) func missingSearch(_ status:String) async throws {
		let fx=try await request(fromSearch:true)
		try age(fx)
		fx.useWiFi()
		fx.reply(catalog,["state":"ok","items":[["id":"j3","type":"Series","name":"Localized","tvdbId":400001]]])
		fx.reply(library,show(status:status))
		if status=="downloading" {
			fx.reply(sonarr,show(status:"cancelled"))
			await fx.poll()
			#expect(!fx.saves.isEmpty)
			return
		}
		fx.reply(sonarr,status:404,[:])
		await fx.poll()
		#expect(status=="failed" ? !fx.failedRequests.isEmpty : fx.saves.isEmpty)
	}

	@Test(arguments:["failed","cancelled"],[1,2]) func originalSeries(_ status:String,_ number:Int) async throws {
		let fx = try await request()
		try age(fx)
		fx.useWiFi()
		fx.reply(library,show())
		await fx.poll()
		fx.reply(sonarr,status:503,[:])
		fx.reply(library,show(status:status))
		await fx.poll()
		#expect(fx.saves.count == 1 && fx.failedRequests.isEmpty)
		fx.reply(sonarr,show(number:number))
		await fx.poll()
		#expect(status=="failed" ? !fx.failedRequests.isEmpty : fx.saves.isEmpty)
		if status=="failed" {
			fx.reply(library,show(status:"downloading"))
			await fx.poll()
			#expect(fx.failedRequests.isEmpty)
		}
	}

	@Test func lostShowResponse() async throws {
		let fx = try await onWiFi()
		fx.api.lose(library)
		let reads = fx.libraryReads
		await fx.poll()
		await fx.poll()
		#expect(fx.libraryReads == reads)
	}

	@Test func episodeRevocation() async throws {
		let fx = try await onWiFi()
		available(fx)
		fx.reply(auth, ["authenticated":false])
		await fx.poll()
		#expect(!fx.sent(episodeURL))
		#expect(fx.store.saved == nil)
	}

	@Test(arguments:["downloading","completed"]) func knownDownload(_ status:String) async throws {
		let fx = try await onWiFi()
		fx.reply(library,show(status:status))
		await fx.poll()
		#expect((fx.saves.first?.needsLookup == true) == (status=="completed"))
	}

	@Test func saveAfterImport() async throws {
		let fx = try await request()
		let pending = try fx.pending()
		fx.reloadSaves()
		#expect(fx.saves.first?.id == pending.id)
		fx.episode()
		available(fx)
		await fx.poll()
		fx.useWiFi()
		for detail in [show(status:"failed"),show(status:"warning"), show(), show(8, ready: true), show(ready: true, number: 2)] {
			fx.reply(library, detail)
			await fx.poll()
		}
		#expect(!fx.sent(episodeURL))
		await fx.shelf.allowCellular(true, client: fx.client)
		available(fx)
		await fx.poll()
		let title = try #require(fx.shelf.title("ep"))
		#expect(title.wifiOnly == true)
		#expect(fx.saves.isEmpty)
		fx.reloadSaves()
		await fx.poll()
		#expect(fx.reads(episodeURL) == 1)
	}

	@Test(arguments:[0,1,2,3,4]) func renamedSeries(_ mode:Int) async throws {
		let search=mode>0 && mode != 4
		let fx = try await request(fromSearch:search)
		fx.useWiFi()
		if mode==4 { fx.reply(library,status:404,[:]) }
		if !search { await fx.poll() }
		fx.reply(catalog,["state":"ok","items":[["id":"other","name":"New","type":"Series","tvdbId":400001]]])
		if mode==3 {
			fx.reply(catalog,["state":"ok","items":[["id":"decoy","name":fx.saves.first?.name ?? "Show","type":"Series"],["id":"other","name":"New","type":"Series"]]])
			fx.reply("GET library/shows/jellyfin/decoy",show(99))
		}
		if mode>=2 && mode != 3 {
			fx.reply(catalog,["state":"ok","items":[]] as [String:Any])
			fx.reply(sonarr,show(ready:true))
		} else { fx.reply("GET library/shows/jellyfin/other",show(ready:true,status:mode==0 ? "failed" : "cancelled")) }
		fx.episode()
		fx.useWiFi()
		await fx.poll()
		#expect(fx.hasEpisode)
		if mode==4 { #expect(fx.shelf.title("ep")?.seriesId == nil) }
	}

	@Test(arguments:[true,false]) func independentEpisodeLookup(_ cancel:Bool) async throws {
		let fx = try await onWiFi()
		try age(fx)
		await fx.poll()
		let known = try fx.pending()
		let pending = PhoneModel.EpisodeSave(id: UUID(), show: 10, seriesId: nil, tvdbId: nil, name: "Other", season: 1, number: 1)
		fx.defaults.set(try JSONEncoder().encode([known,pending]), forKey: episodeKey)
		fx.reloadSaves()
		try #require(fx.saves.count == 2)
		if cancel {
			fx.reply(sonarr,show(status:"cancelled"))
			let started=fx.api.suspend("GET library/shows/sonarr/10")
			let task=Task { await fx.poll() }
			await started.wait()
			task.cancel()
			await task.value
			#expect(fx.saves.count==2)
			return
		}
		available(fx)
		fx.episode()
		await expectSave(fx,stall:catalog)
	}

	@Test func submittedBeforeExpiry() async throws {
		let task = Task {
			try await ReadyNotifications.submit { withUnsafeCurrentTask { $0?.cancel() } }
		}
		#expect(try await task.value)
	}

	@Test(arguments:[true,false]) func staleCancellation(_ slow:Bool) async throws {
		let fx = try await onWiFi()
		fx.reply(library,show())
		await fx.poll()
		fx.reply(library,show(ready:true))
		fx.reply(sonarr,show(status:"cancelled"))
		fx.episode()
		let original = Signal(), alternate = Signal()
		let first = fx.hold(library, original), second = fx.hold(sonarr, alternate)
		let task = Task { await fx.poll() }
		await first.wait()
		await second.wait()
		if slow { alternate.finish() } else { original.finish() }
		_ = await eventually { slow ? fx.saves.isEmpty || fx.model.pendingTerminal : fx.hasEpisode }
		original.finish()
		alternate.finish()
		await task.value
		#expect(fx.hasEpisode)
	}

	private func expectSave(_ fx:PhoneRig,stall:String) async {
		let started = fx.api.suspend(stall)
		fx.useWiFi()
		let task = Task { await fx.poll(60) }
		await started.wait()
		_ = await eventually { fx.hasEpisode }
		let saved = fx.hasEpisode
		task.cancel()
		await task.value
		#expect(saved)
	}

	@Test(arguments:["local","search","stale"]) func replacedEpisode(_ mode:String) async throws {
		let stale=mode=="stale", search=mode=="search"
		let fx = try await request(fromSearch:search)
		let library=search ? sonarr:self.library
		fx.useWiFi()
		fx.reply(library,show(ready:true))
		fx.reply(episodeURL,status:503,[:])
		if stale {
			let client = try #require(fx.client)
			await fx.shelf.download("ep",seriesId:"j3",client:client,automaticWiFi:true)
			try #require(fx.episodeIssue != nil)
		} else {
			await fx.poll()
			try #require(!fx.failedRequests.isEmpty)
			fx.reply(library,show())
			await fx.poll()
			#expect(fx.saves.first?.itemID == nil)
			#expect(fx.failedRequests.isEmpty)
		}
		let id = stale ? "ep" : "new"
		fx.reply(library,show(ready:true,item:id))
		fx.reply("GET playback/items/"+id,Fixture.playback(id))
		await fx.poll()
		#expect(fx.shelf.hasTransferOrCopy(id))
	}

	@Test(arguments: ["first","same","other","gone","slow","failed","cancelled","duplicate","downloading"]) func reimportedSeries(mode:String) async throws {
		let fx = try await request()
		fx.reply(library,status:mode=="gone" ? 404 : 200, mode=="same" ? show() : show(8,ready:true))
		if mode=="first" { try age(fx); fx.reply(library,show(status:"cancelled")) }
		let shows=(mode=="duplicate" ? ["old","replacement"]:["replacement"]).map { ["id":$0,"type":"Series","name":"Show"] }
		fx.reply(catalog,["state":"ok","items":shows])
		fx.reply("GET library/shows/jellyfin/old",show(status:"cancelled"))
		fx.reply("GET library/shows/jellyfin/replacement", show(ready: true))
		fx.episode()
		fx.useWiFi()
		await fx.poll()
		if mode=="slow" { return await expectSave(fx,stall:library) }
		if mode=="failed" || mode=="cancelled" || mode=="downloading" { fx.reply(library,show(status:mode)) }
		await fx.poll()
		#expect(fx.hasEpisode)
	}

	@Test(arguments:[200,503]) func reboundDuringPlayback(_ status:Int) async throws {
		let fx = try await onWiFi()
		available(fx)
		fx.reply(episodeURL,status:status,Fixture.playback("ep"))
		let gate = Signal()
		let start = fx.hold(episodeURL,gate)
		let task = Task { await fx.poll() }
		await start.wait()
		var row = try fx.pending()
		row.seriesId = "replacement"
		row.itemID = "new"
		fx.defaults.set(try JSONEncoder().encode([row]),forKey:episodeKey)
		fx.reloadSaves()
		gate.finish()
		await task.value
		#expect(fx.saves.first?.itemID == "new")
		#expect(!fx.hasEpisode)
		#expect(fx.failedRequests.isEmpty)
	}

	@Test func lookupDeadline() async throws {
		let fx = try await request()
		available(fx)
		let playback = episodeURL
		fx.reply(playback, Fixture.playback("ep"))
		let started = fx.api.suspend(playback)
		fx.useWiFi()
		await fx.model.checkQueuedDownloads(until: .now + .seconds(60)) { _ in
			for await _ in started { return }
		}
		#expect(fx.sent(playback))
		#expect(!fx.hasEpisode)
		#expect(fx.saves.count == 1)
		#expect(fx.episodeIssue == nil)
	}

	@Test func expiredBudget() async throws {
		let fx = try await request()
		available(fx)
		fx.useWiFi()
		await fx.poll(-1)
		#expect(!fx.sent(episodeURL))
		#expect(fx.saves.count == 1)
	}

	@Test func rejectedRequest() async throws {
		let fx = try await request(rejected: true)
		#expect(fx.saves.isEmpty)
	}

	@Test func cancelPreservesLibrary() async throws {
		let fx = try await request()
		let pending = try fx.pending()
		fx.model.cancelSave(pending.id)
		fx.reloadSaves()
		#expect(fx.saves.isEmpty)
		#expect(!fx.api.requests.contains { $0.hasPrefix("DELETE") })
	}

	@Test func logoutClearsQueue() async throws {
		let fx = try await request()
		#expect(fx.saves.count == 1)
		fx.logout()
		#expect(fx.saves.isEmpty)
	}
}

private final class PausedArtwork: HTTPTransport {
	let started = Signal()
	let resume = Signal()

	func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
		started.finish()
		await resume.wait()
		throw URLError(.cancelled)
	}
}

private struct TimingOutArtwork: HTTPTransport {
	func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
		throw URLError(.timedOut)
	}
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PhoneQueueRecoveryTests {

	@Test func offlineRevocation() async {
		let gate = Signal()
		let signal = Signal()
		let fx = paired(waiting:gate)
		fx.shelf.onReconnectWait = { signal.finish() }
		fx.revoke()
		var ended = false
		let launch = Task {
			await fx.start()
			ended = true
			signal.finish()
		}
		await signal.wait()
		#expect(!ended)
		#expect(fx.store.saved == nil)
		gate.finish()
		await launch.value
		#expect(ended)
		#expect(fx.client == nil)
	}

	@Test func blockedRemoval() async throws {
		var denied = true
		let fx = PhoneRig(signedIn: household(), deleteItem: { url in
			if denied { throw CocoaError(.fileWriteNoPermission) }
			try FileManager.default.removeItem(at: url)
		})
		defer { try? FileManager.default.removeItem(at: fx.folder) }
		await fx.seedVideo()
		let folder = fx.folder.appending(path: "old.movpkg", directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		fx.shelf.willSave("j1", at: folder)
		fx.requireCleanup()
		#expect(!(await fx.pairHere()))
		for _ in 0..<2 {
			await fx.start()
			#expect(fx.store.saved != nil)
			#expect(fx.phase == .launching)
			#expect(fx.client == nil)
		}
		denied = false
		await fx.start()
		#expect(fx.phase == .ready)
		#expect(fx.film == nil)
	}

	@Test func joinedOpening() async {
		let gate = Signal()
		let wait = Task { await gate.wait() }
		let fx = PhoneRig(signedIn: household(), reconnecting: wait)
		fx.requireCleanup()
		var ready = false
		fx.model.onceReady { ready = true }
		let entered = Signal()
		fx.shelf.onReconnectWait = { entered.finish() }
		let background = Task { await fx.restore() }
		await entered.wait()
		let started = Signal()
		var activated = false
		let activation = Task {
			started.finish()
			await fx.activate()
			activated = true
		}
		await started.wait()
		#expect(!activated)
		#expect(!ready)
		gate.finish()
		await fx.start()
		await background.value
		await activation.value
		#expect(ready)
		#expect(fx.sent(auth))
		#expect(fx.sent(catalog))
	}

	@Test func logoutStopsLookups() async {
		let fx = await restored()
		// Sign out during resume after validation.
		let indexed = Signal()
		fx.spotlight.didUpdate = { indexed.finish() }
		let suspended = fx.api.suspend("GET library/resume")
		let refresh = Task { await fx.refresh() }
		await suspended.wait()
		await indexed.wait()
		await Task.yield()
		fx.logout()
		refresh.cancel()
		await refresh.value
		#expect(!fx.sent("GET apple-tvs"))
		#expect(fx.movies.isEmpty)
	}

	@Test(arguments:[true,false]) func revokedActions(background:Bool) async {
		let fx = paired()
		fx.revoke()
		var ran = false
		fx.model.onceReady { ran = true }
		if background {
			_ = await fx.model.checkInBackground()
			#expect(!ran)
			await fx.activate()
			#expect(fx.phase != .ready)
		} else {
			await fx.start()
			await fx.switchAccount()
		}
		#expect(!ran)
	}

	@Test func revalidateOnRefresh() async {
		let fx = await restored()
		fx.api.lose(auth)
		var count = 0
		fx.model.onceReady { count += 1 }
		await fx.activate()
		#expect(fx.sent(catalog))
		#expect(count == 1)
	}

	@Test(arguments:[false,true]) func foregroundTakeover(activate:Bool) async {
		let fx = paired()
		let gate = Signal()
		fx.api.lose(auth)
		let started = fx.hold(auth,gate)
		let background = Task { await fx.restore() }
		await started.wait()
		let foreground = Task {
			if activate { await fx.activate() } else { await fx.start() }
		}
		await gate.check(foreground)
		await background.value
		#expect(fx.phase == .ready)
		#expect(fx.libraryReads == 1)
	}

	@Test func abandonedRestore() async {
		let fx = paired()
		let gate = Signal()
		let started = fx.hold(auth,gate)
		let refresh = Task { await fx.background(30) }
		await started.wait()
		refresh.cancel()
		await refresh.value
		let retry = Task { await fx.restore() }
		await gate.check(retry)
		#expect(fx.phase == .ready)
		#expect(fx.reads(auth) == 2)
	}

	@Test func provisionalRestore() async {
		let fx = paired()
		let gate = Signal()
		let started = fx.hold(auth,gate)
		let task = Task { await fx.background(30) }
		await started.wait()
		let active = Task { await fx.start() }
		task.cancel()
		await gate.check(task)
		await active.value
		#expect(fx.phase == .ready)
	}

	@Test func joinedValidation() async {
		let fx = paired()
		let gate = Signal()
		let started = fx.hold(auth,gate)
		let foreground = Task { await fx.start() }
		await started.wait()
		let entered = Signal()
		let refresh = Task {
			entered.finish()
			await fx.model.phoneRefresh(until:.now + .seconds(30)) { true }
		}
		await entered.wait()
		gate.finish()
		await foreground.value
		await refresh.value
		#expect(fx.sent(inbox))
		#expect(fx.sent(feed))
	}

	@Test func artworkTimeout() async throws {
		let fx = PhoneRig(signedIn: household(), artwork: TimingOutArtwork())
		await fx.start()
		let shelf = fx.shelf
		let client = try #require(fx.client?.wifiOnly)
		try await fx.downloadPair(client)
		fx.reply("GET playback/items/j2/subtitles/2", vtt)
		await shelf.resumeExtras(client) { true }
		#expect(shelf.title("j1")?.retryExtrasAfter != nil)
		#expect(shelf.captions("j2")?.contains("Hello") == true)
	}

	@Test func rotateLookups() async throws {
		let fx = await ready()
		let shelf = fx.shelf
		let client = try #require(fx.client?.wifiOnly)
		try await fx.downloadPair(client)
		let first = try #require(shelf.shelf.titles.first?.id)
		let next = first == "j1" ? "j2" : "j1"
		do {
			let started = fx.api.suspend("GET playback/items/"+first)
			let task = Task { await shelf.resumeExtras(client) { true } }
			await started.wait()
			task.cancel()
			await task.value
		}
		fx.reply("GET playback/items/"+next+"/subtitles/2", vtt)
		let reopened = OfflineLibrary(directory: fx.folder, sessions:nil, artwork:fx.churn)
		let started = fx.api.suspend("GET playback/items/"+first)
		let task = Task { await reopened.resumeExtras(client) { true } }
		await started.wait()
		task.cancel()
		await task.value
		#expect(reopened.captions(next)?.contains("Hello") == true)
	}

	@Test func stopAfterEmptyResult() async {
		let fx = paired()
		fx.api.lose(feed)
		#expect(await fx.model.checkScheduledArrivals())
		fx.idle()
		#expect(!(await fx.model.checkScheduledArrivals()))
		let gate = Signal()
		fx.api.lose(auth)
		let started = fx.hold(auth,gate)
		let task = Task { await fx.model.checkScheduledArrivals() }
		await started.wait()
		await fx.refresh()
		gate.finish()
		#expect(await task.value)
	}

	@Test func logoutStopsChecks() async {
		let fx = PhoneRig()
		#expect(await !fx.model.checkScheduledArrivals())
		#expect(!fx.shouldScheduleRefresh)
	}

	@Test(arguments:[true,false]) func localPlaybackWins(savedFirst:Bool) async throws {
		let fx = await restored()
		try await fx.saveMovie()
		fx.disconnect()
		fx.model.showSearch("dune")
		fx.model.showOnItsWay()
		for id in savedFirst ? ["j1","j2"] : ["j2","j1"] { fx.model.open(.play(itemId:id)) }
		await fx.activate()
		#expect(fx.destination == .onItsWay)
		#expect(fx.playing?.itemId == "j1")
		#expect(fx.playing?.startSeconds == nil)
		fx.reconnect()
		try await fx.saveMovie("j2")
		fx.disconnect()
		fx.model.open(.play(itemId:"j2"))
		fx.reconnect()
		await fx.refresh()
		#expect(fx.playing?.itemId == "j1")
		#expect(fx.playCount == 1)
	}

	@Test func resumeShortcut() async throws {
		let fx = paired()
		try await fx.saveMovie()
		fx.disconnect()
		fx.model.onceReady(local: { fx.model.playSaved("j1") }) {
			if let item = fx.library.first(where: { $0.id == "j1" }) { fx.model.playOrOpen(item) }
		}
		await fx.start()
		#expect(fx.playing?.itemId == "j1")
		#expect(fx.playing?.startSeconds == nil)
	}

	@Test func unlockBetweenReads() async {
		let fx = paired()
		fx.store.lockOnce = true
		await fx.start()
		#expect(fx.phase == .launching)
		await fx.activate()
		#expect(fx.phase == .ready)
	}

	@Test(arguments:[true,false]) func warmIdentityLoss(logout:Bool) async {
		let fx = await ready()
		fx.reply(auth,["authenticated":true])
		await fx.activate()
		#expect(fx.phase != .ready && fx.client == nil)
		#expect(fx.store.deletes == 0)
		if logout {
			fx.reply(logoutRoute,[:])
			fx.logout()
			#expect(await eventually { fx.sent(logoutRoute) })
			return
		}
		fx.signedIn(StubChurn.sam)
		await fx.activate()
		#expect(fx.phase == .ready)
	}

	@Test func ownerBeforeSave() async {
		let fx=PhoneRig(), defaults=fx.defaults
		fx.signedIn(StubChurn.sam)
		fx.store.onSave={ h in
			#expect(defaults.stringArray(forKey:"offlineOwner") == [h.baseURL.absoluteString,"sam"])
		}
		fx.store.failsToSave=true
		#expect(!(await fx.pairHere()))
		#expect(defaults.object(forKey:"offlineOwner")==nil)
	}

	@Test(arguments:[true,false]) func shelfOwnership(background:Bool) async throws {
		let fx = paired()
		fx.defaults.set(["https://other.test","sam"],forKey:"offlineOwner")
		try fx.seedCookie()
		await fx.seedVideo()
		try #require(fx.film != nil)
		if background { await fx.restore() }
		else { await fx.start() }
		#expect(fx.phase != .ready)
		#expect(fx.needsDownloadDecision)
		fx.model.keepPreviousDownloads()
		#expect(fx.cookies.all.isEmpty)
		#expect(fx.defaults.stringArray(forKey:"offlineOwner") == ["https://other.test","sam"])
	}

	@Test func damagedCredentials() async {
		let fx = PhoneRig()
		fx.store.damaged = true
		await fx.start()
		#expect(!fx.waitingForUnlock)
		#expect(fx.message != nil)
		#expect(fx.store.deletes == 0)
	}

	@Test(arguments:[true,false]) func accountMismatch(background:Bool) async {
		let fx = paired()
		fx.shelf.validationFailed("old")
		fx.otherUser()
		if background {
			await fx.restore()
			await fx.activate()
		} else { await fx.start() }
		#expect(fx.phase != .ready)
		#expect(fx.user == nil)
		#expect(fx.shelf.problems.isEmpty)
	}

	@Test func demoIsolation() async {
		let fx = PhoneRig(demo:true)
		fx.logout()
		#expect(!fx.defaults.bool(forKey:cleanupKey))
	}

	@Test func cancelledRemoval() async throws {
		let fx = PhoneRig(signedIn:household(),deleteItem:{ _ in throw CocoaError(.fileWriteNoPermission) })
		defer { try? FileManager.default.removeItem(at:fx.folder) }
		await fx.seedVideo()
		let folder = fx.folder.appending(path:"private.movpkg",directoryHint:.isDirectory)
		try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
		fx.shelf.willSave("j1",at:folder)
		fx.defaults.set(["old","account"],forKey:"offlineOwner")
		await fx.start()
		await fx.model.removePreviousDownloads()
		try #require(fx.needsDownloadDecision)
		fx.model.keepPreviousDownloads()
		#expect(!fx.defaults.bool(forKey:cleanupKey))
		#expect(fx.store.saved == nil)
		#expect(fx.defaults.stringArray(forKey:"offlineOwner") == ["old","account"])
	}

	@Test(arguments:[true,false],[true,false]) func invalidApprover(_ allow:Bool,_ offline:Bool) async {
		let fx=paired()
		if offline { fx.api.lose(auth) } else { fx.otherUser() }
		await fx.push.answered(NearbyAndAlertsTests.alertDevice,allow)
		#expect(!fx.sent("POST tv/pair/ABC123/approve"))
		#expect(!fx.sent("POST tv/pair/ABC123/deny"))
		#expect(fx.deviceProblem != nil)
	}

	@Test func distinctAccounts() {
		let scope = PhoneModel.scope
		#expect(scope("https://a","b.c") != scope("https://a.b","c"))
	}

	@Test func interruptedLogout() async {
		final class Snapshot: UserDefaults, @unchecked Sendable {
			let restart = freshDefaults()
			override func set(_ value: Bool, forKey key: String) {
				super.set(value,forKey:key)
				if key == cleanupKey {
					restart.set(bool(forKey:"locallySignedOut"),forKey:"locallySignedOut")
					restart.set(value,forKey:key)
					for (k,v) in dictionaryRepresentation() where k.hasPrefix("episodeSaves.") || k == "cleanupAccount" { restart.set(v,forKey:k) }
				}
			}
		}
		let defaults = Snapshot(suiteName:UUID().uuidString)!
		let fx = paired(defaults)
		await fx.start()
		let key = episodeKey
		defaults.set(Data([1]),forKey:key)
		fx.logout()
		let next = paired(defaults.restart)
		await next.start()
		#expect(next.client == nil)
		#expect(defaults.restart.data(forKey:key) == nil)
	}

	@Test func failedKeychainDelete() async {
		let fx = await ready()
		fx.disconnect()
		fx.store.failsToDelete = true
		fx.logout()
		let next = PhoneRig(signedIn:fx.store.saved,defaults:fx.defaults)
		next.store.failsToDelete = true
		next.api.offline = true
		await next.model.restoreBackgroundSession()
		#expect(next.client == nil)
		await next.start()
		#expect(next.phase != .ready)
		#expect(!next.hasPhoneRegistration)
	}

	@Test func mismatchBlocksSync() async throws {
		let fx = await restored()
		let client = try #require(fx.client)
		fx.videoReady()
		await fx.shelf.download("j1",seriesId:nil,client:client)
		fx.shelf.played("j1",positionTicks:500,sent:false)
		fx.otherUser()
		await fx.alerts()
		#expect(!fx.sent("POST playback/items/j1/stop"))
		#expect(fx.spotlight.updates.isEmpty)
	}

	@Test func identityBeforePush() async {
		let fx = await restored()
		#expect(fx.push.registered == 0)
		#expect(fx.cookies.all.isEmpty)
		await fx.background()
		#expect(!fx.nearby.running && fx.push.registered == 0)
		await fx.activate()
		#expect(fx.push.registered > 0)
		#expect(!fx.cookies.all.isEmpty)
	}

	@Test func abandonedPairing() async {
		let fx = PhoneRig()
		fx.reply(pairStart,Fixture.pairing())
		fx.reply(pairPoll,["status":"approved","token":"t"])
		let gate = Signal()
		let started = fx.api.suspend(auth,until:gate.stream,completed:true)
		let attempt = Task { await fx.model.signInHere(StubChurn.baseURL) { _ in } }
		await started.wait()
		fx.model.changeServer()
		gate.finish()
		#expect(await attempt.value == false)
		#expect(fx.store.saved == nil)
		#expect(fx.phase == .address)
	}

	@Test func warmOutage() async {
		let fx = await ready()
		// Coming back to the app asks twice.
		fx.api.lose(auth, times: 2)
		await fx.activate()
		fx.revoke()
		await fx.refresh()
		#expect(fx.client == nil)
	}

	@Test func revokedWarmSession() async {
		let fx = PhoneRig(signedIn:household(),phoneDestination:false)
		await fx.start()
		fx.revoke()
		await fx.activate()
		#expect(fx.client == nil)
	}

	@Test(arguments:["missing","conflict","blank"]) func missingIdentity(_ mode:String) async throws {
		let fx = PhoneRig()
		fx.model.phase = .signIn(StubChurn.baseURL)
		fx.reply(pairStart,Fixture.pairing())
		fx.reply(pairPoll,["status":"approved","token":"t"])
		if mode=="blank" { fx.signedIn(["id":" ","name":"Other"]) }
		else if mode=="conflict" {
			fx.reply(pairPoll,Fixture.approved)
			fx.signedIn(["id":"other","name":"Other"])
		} else { fx.reply(auth,["authenticated":true]) }
		fx.model.signIn(presenting:FakeApprovalPage())
		try #require(await eventually { fx.phase == .ready || fx.message != nil })
		#expect(fx.store.saved == nil)
		fx.permission(false)
		fx.reply(catalog,status:503,[:])
		fx.model.signIn(presenting:FakeApprovalPage())
		#expect(await eventually { fx.store.saved?.current?.userId == "sam" })
		#expect(!fx.model.canDownload)
	}

	@Test func offlineLinks() async {
		let fx = paired()
		fx.disconnect()
		fx.model.open(.play(itemId:"j1"))
		fx.model.open(.title(itemId:"j3"))
		await fx.start()
		#expect(fx.playing == nil)
		#expect(fx.model.needsConnection?.itemId == "j1")
		fx.reconnect()
		await fx.activate()
		#expect(fx.playing == nil, "It said so, and doesn't start by itself")
		#expect(fx.destination != nil)
	}

	@Test(arguments:["deny","revoked","retry","seen"]) func mixedClaims(mode:String) async throws {
		let fx = paired()
		var list = ArrivalList()
		list.add(try decode(Fixture.dune), at:.now)
		list.add(try decode(Fixture.severance), at:.now)
		fx.defaults.set(try JSONEncoder().encode(list),forKey:"arrivals.sam")
		await fx.restore()
		fx.notices.deliveryFailed = true
		fx.reply(catalog,["state":"ok","items":[Fixture.duneInLibrary]])
		await fx.alerts()
		func bothArrived() {
			fx.reply(catalog,["state":"ok","items":[Fixture.duneInLibrary,["id":"j7","name":"Severance","type":"Series","tvdbId":371980]]])
		}
		if mode == "seen" {
			bothArrived()
			await fx.alerts()
			fx.notices.deliveryFailed = false
			fx.notices.prepare = {
				fx.notices.prepare = nil
				if let first = fx.arrivals.unseenReady.first { fx.model.saw(first) }
			}
			await fx.alerts()
			#expect(fx.posted.count == 1)
			return
		}
		if mode == "revoked" {
			await fx.activate()
			bothArrived()
			fx.notices.deliveryFailed = false
			fx.revoke()
			await fx.refresh()
			#expect(fx.posted.isEmpty)
			return
		}
		if mode == "deny" {
			bothArrived()
			fx.reply(claim,status:403,[:])
			await fx.alerts()
			fx.notices.deliveryFailed=false
			await fx.alerts()
			#expect(fx.posted.map(\.key)==[Fixture.duneKey])
			return
		}
		fx.notices.deliveryFailed = false
		bothArrived()
		fx.reply(claim,status:503,[:])
		let started = fx.api.suspend(claim)
		let task = Task { await fx.model.checkBackgroundArrivals() }
		await started.wait()
		#expect(fx.posted.count == 1)
		task.cancel()
		_ = await task.value
		await fx.alerts()
		#expect(fx.hasArrivalWork)
		fx.reply(claim,["keys":[String]()])
		await fx.alerts()
		#expect(!fx.hasArrivalWork && fx.posted.count == 1)
		#expect(fx.posted.contains { $0.key == Fixture.duneKey })
	}

	private var ownerInvite: Invitation {
		Invitation(url: URL(string:"churn://connect?server=http://Alexs-Mac-mini.local:4000&pass=one-time")!)!
	}

	@Test func returnToOwner() async throws {
		let fx = paired()
		await fx.seedVideo(ownerInvite.server)
		fx.defaults.set([ownerInvite.server.absoluteString,"sam"],forKey:"offlineOwner")
		await fx.start()
		try #require(fx.needsDownloadDecision)
		fx.model.keepPreviousDownloads()
		fx.reply(pairStart,Fixture.pairing())
		fx.reply("POST tv/pair/ABC123/use-invite",[:])
		fx.reply(pairPoll,Fixture.approved)
		fx.model.accept(ownerInvite)
		#expect(await eventually { fx.phase == .ready })
		#expect(fx.store.saved?.baseURL == ownerInvite.server)
		#expect(fx.film != nil)
	}

	@Test func invitationDuringRevocation() async {
		let gate = Signal()
		let signal = Signal()
		let fx = paired(waiting:gate)
		fx.shelf.onReconnectWait = { signal.finish() }
		fx.revoke()
		let launch=Task { await fx.start(); signal.finish() }
		await signal.wait()
		let hold = Signal()
		_ = fx.hold(pairStart,hold)
		fx.model.accept(ownerInvite)
		#expect(fx.phase == .finding)
		#expect(fx.defaults.string(forKey:"cleanupAccount") != nil)
		gate.finish()
		await launch.value
		#expect(await eventually { fx.sent(pairStart) })
		#expect(fx.phase == .finding)
		hold.finish()
	}

	@Test(arguments:[true,false],[true,false]) func missingRestoredUser(background:Bool, malformed:Bool) async throws {
		let fx = paired()
		try await fx.saveMovie()
		fx.reply(auth,["authenticated":malformed ? "invalid" as Any : true])
		if background {
			await fx.restore()
			fx.reply(feed, ["items":[Fixture.downloading()]])
			await fx.alerts()
			#expect(fx.downloads.items.isEmpty)
		} else { await fx.start() }
		#expect(fx.message != nil)
		#expect(fx.phase != .ready)
		await fx.refresh()
		#expect(!fx.sent(catalog))
		#expect(fx.store.deletes == 0)
		fx.api.lose(auth)
		await fx.activate()
		#expect(fx.phase != .ready)
		fx.signedIn(StubChurn.sam)
		await fx.activate()
		#expect(fx.sent(catalog))
	}

	@Test func provisionalShelf() async throws {
		let provisional = UUID().uuidString
		let fx = PhoneRig(signedIn: household([(provisional,"")], current: provisional))
		await fx.seedVideo()
		try #require(fx.film != nil)
		fx.signedIn(StubChurn.sam)
		await fx.start()
		#expect(fx.phase != .ready)
		#expect(fx.film != nil)
		#expect(!fx.defaults.bool(forKey:cleanupKey))
		#expect(fx.defaults.stringArray(forKey:"offlineOwner") == nil)
	}

	@Test func offlineDownloads() async {
		let fx = paired()
		fx.disconnect()
		fx.model.open(.title(itemId:"j1"))
		fx.model.showOnItsWay()
		await fx.start()
		#expect(fx.destination == .onItsWay)
		fx.reconnect()
		await fx.refresh()
		#expect(fx.destination == .onItsWay)
	}

	@Test func deferredAction() async {
		let fx = paired()
		fx.reply(catalog, status:503, [:])
		var runs = 0
		fx.model.onceReady { runs += 1 }
		await fx.start()
		#expect(runs == 0)
		fx.reply(catalog, ["state":"ok","items":[Fixture.duneInLibrary]])
		await fx.refresh()
		#expect(runs == 1)
	}

	@Test(arguments:[true,false]) func lockedPhone(background: Bool) async {
		let fx = paired()
		fx.store.pairingTemporarilyUnavailable = true
		await fx.start()
		#expect(fx.phase == .launching)
		#expect(fx.shouldScheduleRefresh)
		#expect(fx.client == nil)
		fx.store.pairingTemporarilyUnavailable = false
		if background { await fx.restore() }
		await fx.activate()
		#expect(!fx.waitingForUnlock)
		#expect(fx.phase == .ready)
		#expect(fx.store.deletes == 0)
	}

	@Test(arguments:[true,false]) func unownedShelf(remove:Bool) async throws {
		let fx = PhoneRig()
		await fx.seedVideo()
		try #require(fx.film != nil)
		fx.model.phase = .signIn(StubChurn.baseURL)
		if remove { #expect(!(await fx.pairHere())) }
		else {
			fx.approve()
			fx.model.signIn(presenting: FakeApprovalPage())
			try #require(await eventually { fx.needsDownloadDecision })
		}
		try #require(fx.needsDownloadDecision)
		#expect(fx.store.saved == nil)
		var played = false
		fx.model.onceReady { played = true }
		if remove { await fx.model.removePreviousDownloads() }
		else { fx.model.keepPreviousDownloads() }
		#expect((fx.film == nil) == remove)
		#expect(fx.phase == .address)
		if remove {
			fx.reply("POST tv/pair/ABC123/use-invite",[:])
			fx.model.accept(ownerInvite)
			try #require(await eventually { fx.phase == .ready })
			await fx.refresh()
			#expect(!played)
		}
	}

	@Test func unavailableStore() async {
		let fx = PhoneRig()
		fx.store.pairingTemporarilyUnavailable = true
		await fx.restore()
		#expect(fx.phase == .launching)
		#expect(fx.shouldScheduleRefresh)
	}

	@Test(arguments:[true,false]) func subtitleRetry(removed:Bool) async throws {
		let fx = await ready(wifi:true)
		fx.movie(phone:"phone")
		try fx.captions("j1")
		await fx.poll()
		let shelf = fx.shelf
		try #require(shelf.title("j1")?.pendingCaptions == true)
		let client = try #require(fx.client?.wifiOnly)
		let started = fx.api.suspend(video)
		let task = Task { await shelf.resumeExtras(client) { true } }
		await started.wait()
		task.cancel()
		await task.value
		if removed { fx.videoReady() }
		fx.reply(subtitles, vtt)
		await shelf.resumeExtras(client) { true }
		#expect(shelf.title("j1")?.pendingCaptions != true)
		if !removed { #expect(shelf.captions("j1")?.contains("Hello") == true) }
	}

	@Test func arrivalWithoutPairing() async throws {
		let fx = paired()
		try await fx.restoreArrival()
		try #require(fx.activeCount == 1)
		fx.requireCleanup()
		await fx.model.phoneRefresh(until: .now) { true }
		#expect(fx.shouldScheduleRefresh)
	}

	@Test(arguments:[0,1,2]) func offlineQueueLookup(_ mode:Int) async {
		let background = mode == 1
		let fx = paired()
		fx.disconnect()
		// Something to play that outlasts the offline launch, as one asked for
		// while Churn is just answering again does.
		fx.model.onceReady(playback:true) { fx.model.playSpoken("the bear") }
		fx.reply("GET library/resume", ["state":"ok","items":[Fixture.resume("e1",series:"j3")]])
		await fx.start()
		fx.reconnect()
		fx.useWiFi()
		if mode != 2 { fx.movie() }
		// This case needs a live background budget through the lookup. Keep its
		// deadline beyond the suite timeout and let completion cancel the waiter.
		// staleMovies and expiredBudget exercise cancellation and expiry separately.
		let expiry = Signal()
		defer { expiry.finish() }
		let deadlines = AsyncStream<ContinuousClock.Instant>.makeStream()
		let budget: ContinuousClock.Instant? = background ? .now + .seconds(120) : nil
		await fx.model.checkQueuedDownloads(until: budget) { deadline in
			deadlines.continuation.yield(deadline)
			await expiry.wait()
		}
		deadlines.continuation.finish()
		var observed = deadlines.stream.makeAsyncIterator()
		let deadline = await observed.next()
		#expect(deadline == budget)
		#expect(!fx.library.isEmpty)
		#expect((fx.push.registered > 0) == !background)
		#expect(fx.playCount == (background ? 0 : 1))
		await fx.refresh()
		#expect(fx.push.registered > 0)
		#expect(fx.playing?.itemId == "e1")
		#expect(fx.playCount == 1)
	}

	@Test func offlineValidation() async {
		let fx = paired()
		fx.disconnect()
		var calls: Int?
		fx.model.onceReady(playback:true,local:{ calls = fx.reads(auth); return true }) {}
		await fx.start()
		#expect(calls == 1)
		fx.reconnect()
		fx.api.lose(auth)
		let before = fx.api.requests
		await fx.model.refreshDownloads()
		#expect(Array(fx.api.requests.dropFirst(before.count)) == [auth])
	}

	@Test func simultaneousSaves() async {
		let fx = await ready()
		let gate = Signal()
		fx.videoReady()
		fx.reply("GET playback/items/j2",Fixture.playback("j2"))
		let start = fx.hold(video,gate)
		let first = fx.model.download("j1",seriesId:nil)
		await start.wait()
		await fx.model.download("j2",seriesId:nil)?.value
		gate.finish()
		await first?.value
		#expect(fx.hasMovie && fx.shelf.hasTransferOrCopy("j2"))
		#expect(fx.shelf.problems.isEmpty)
	}

	@Test func offlineTapError() async {
		let fx = await restored()
		fx.disconnect()
		await fx.activate()
		await fx.model.download("j1",seriesId:nil)?.value
		#expect(fx.shelf.problem("j1") != nil)
	}

	@Test func logoutBeforeTap() async {
		let fx = await ready()
		fx.videoReady()
		let tap = fx.model.download("j1",seriesId:nil)
		fx.logout()
		await tap?.value
		#expect(!fx.sent(video))
	}

	@Test(arguments:[503,429,200,403,404,408]) func unavailableSessionDuringPlayback(_ status: Int) async throws {
		let fx = await ready()
		try await fx.saveMovie()
		try #require(fx.model.playSaved("j1"))
		let session = fx.signOuts
		let reads = fx.libraryReads
		fx.reply(auth,status:status,["authenticated":"invalid"])
		await fx.activate()
		#expect(fx.playing?.itemId == "j1")
		#expect(fx.phase == .ready)
		#expect(fx.signOuts == session)
		#expect(fx.mustVerify)
		#expect(fx.libraryReads == reads)
		fx.signedIn(StubChurn.sam)
		await fx.activate()
		#expect(!fx.mustVerify)
		#expect(fx.playing?.itemId == "j1")
	}

	@Test(arguments:[503,429]) func unavailableSessionAtLaunch(_ status: Int) async throws {
		let fx = paired()
		try await fx.saveMovie()
		fx.reply(auth,status:status,[:])
		await fx.start()
		#expect(fx.model.playSaved("j1"))
		#expect(!fx.sent(catalog))
	}

	@Test func newerPositionWins() async throws {
		let fx = await ready()
		try await fx.saveMovie()
		let stop = "POST playback/items/j1/stop"
		fx.reply(stop, [:])
		let gate = Signal()
		let sent = fx.hold(stop,gate)
		let refresh = Task { await fx.refresh() }
		await sent.wait()
		fx.shelf.played("j1",positionTicks:240000000,sent:false)
		gate.finish()
		await refresh.value
		#expect(fx.shelf.shelf.unsent.first?.positionTicks == 240000000)
	}

	@Test func refreshReleasesLinks() async {
		let fx = await restored()
		var count = 0
		fx.model.onceReady { count += 1 }
		fx.disconnect()
		await fx.activate()
		#expect(count == 0)
		fx.reconnect()
		await fx.refresh()
		#expect(count == 1)
	}

	@Test func idleDiscovery() async {
		let fx = await restored()
		fx.reply(feed, ["items":[Fixture.downloading()]])
		await fx.background()
		#expect(fx.activeCount == 1)
	}

	@Test(arguments:[true,false]) func removedWhilePreparing(cancel:Bool) async throws {
		let fx = await ready(wifi:true)
		fx.movie()
		fx.videoReady()
		let gate = Signal()
		defer { gate.finish() }
		let suspended = fx.hold(video,gate)
		let poll = Task { await fx.poll() }
		await suspended.wait()
		let request = try #require(fx.incoming.first)
		if cancel {
			await fx.model.dismissTransfer(request)
			#expect(fx.incoming.isEmpty)
		} else {
			fx.reply(catalog,["state":"ok","items":[] as [String]])
			await fx.refresh()
		}
		gate.finish()
		await poll.value
		#expect(!fx.hasMovie)
	}

	@Test func idleCompletion() async {
		let fx = await restored()
		fx.idle()
		fx.reply(catalog, ["state":"ok", "items":StubChurn.library + [Fixture.duneInLibrary]])
		fx.model.lastLibraryCheck = .distantPast
		await fx.background()
		#expect(fx.sent("GET library/requested"))
		#expect(fx.movies.contains { $0.name == "Dune" })
	}

	@Test func cancelledInbox() async {
		let fx=await ready()
		fx.movie()
		let started=fx.api.suspend(inbox,completed:true)
		let task=Task { await fx.poll() }
		await started.wait()
		task.cancel()
		await task.value
		#expect(fx.incoming.isEmpty)
	}

	@Test func staleMovies() async {
		let fx = await received()
		fx.useWiFi()
		fx.videoReady()
		let started = fx.api.suspend(inbox)
		let deadline = ContinuousClock.now + .seconds(120)
		await fx.model.checkQueuedDownloads(until: deadline) { instant in
			#expect(instant == deadline)
			if instant == deadline { await started.wait() }
		}
		#expect(!fx.hasMovie)
		fx.emptyInbox()
		await fx.poll()
		#expect(fx.incoming.isEmpty)
		#expect(!fx.hasMovie)
	}

	@Test func logoutDuringLookup() async throws {
		let gate = Signal()
		defer { gate.finish() }
		let fx = paired(waiting:gate)
		await fx.start()
		let client = try #require(fx.client)
		let release = Signal()
		fx.videoReady()
		let started = fx.hold(video,release)
		let task = Task { await fx.shelf.download("j1",seriesId:nil,client:client) }
		await started.wait()
		fx.logout()
		release.finish()
		await task.value
		#expect(fx.film == nil)
	}

	@Test func offlineCancellation() async throws {
		let fx = await received()
		try #require(fx.incoming.count == 1)
		let cold = paired(fx.defaults)
		cold.churn.offline = true
		await cold.start()
		let movie = try #require(cold.movieInbox.first)
		await cold.model.dismissTransfer(movie)
		let online = paired(fx.defaults)
		online.churn.answer(inbox,["phoneId":"p","requests":[["id":"one","itemId":"j1"]]])
		await online.start()
		await online.poll()
		#expect(online.movieInbox.isEmpty)
		#expect(online.churn.body(of:inbox)?["received"] as? [String] == ["one"])
	}

	@Test func widgetExpiry() async {
		let fx = paired()
		fx.reply("GET library/resume",["state":"ok","items":[Fixture.resume("j1")]])
		let gate = Signal()
		let started = fx.hold("GET library/images/j1",gate)
		await fx.start()
		await started.wait()
		let waiter = Task { await fx.model.widgetsSaved() }
		waiter.cancel()
		await gate.check(waiter)
		await fx.model.widgetsSaved()
	}

	@Test func staleCancellation() async throws {
		let fx = await received()
		let request = try #require(fx.incoming.first)
		await fx.model.dismissTransfer(request)
		fx.useWiFi()
		for _ in 0..<3 { await fx.poll() }
		#expect(!fx.sent(video))
		#expect(fx.incoming.isEmpty)
		#expect(fx.received == ["one"])
	}

	@Test func boundedArrival() async {
		let fx = await ready()
		let gate = Signal()
		let started = fx.hold(feed,gate)
		let refresh = Task { await fx.model.phoneRefresh(until:.now, alertTimeout:{ _ in await started.wait() }) }
		await gate.check(refresh)
		#expect(fx.shouldScheduleRefresh)
	}

	@Test(arguments:["seen","exit","error"]) func notificationScope(_ mode:String) async throws {
		let signOut = mode=="exit"
		let fx = paired()
		try await fx.readyDune()
		let gate = Signal()
		let started = Signal()
		fx.notices.deliveryFailed = mode=="error"
		fx.notices.prepare = {
			started.finish()
			await gate.wait()
		}
		let refresh = Task { await fx.alerts() }
		await started.wait()
		if signOut { fx.logout() }
		if mode=="seen" { fx.model.saw(try #require(fx.arrivals.unseenReady.first)) }
		gate.finish()
		await refresh.value
		#expect(fx.posted.isEmpty)
		#expect(fx.activeCount == 0)
		#expect(fx.hasArrivalWork == (mode=="error"))
	}

	@Test(arguments:[404,501]) func upgradedClaim(_ status:Int) async throws {
		let fx=paired()
		fx.reply("GET meta",["api":["versions":[1],"current":1],"features":["ready-claim-replay"]])
		try await fx.readyDune()
		fx.reply(claim,status:status,[:])
		await fx.alerts()
		#expect(fx.posted.isEmpty && fx.hasArrivalWork)
	}

	@Test(arguments:[404,501]) func revokedLegacyClaim(_ status:Int) async throws {
		let fx=paired()
		try await fx.readyDune()
		fx.reply(claim,status:status,[:])
		let gate=Signal()
		let started=fx.hold(claim,gate)
		let call=Task { await fx.alerts() }
		await started.wait()
		fx.revoke()
		gate.finish()
		await call.value
		#expect(fx.posted.isEmpty)
	}

	@Test(arguments:[200,401,403]) func seenOrRevokedClaim(status:Int) async throws {
		let fx = paired()
		try await fx.readyDune()
		if status==401 { fx.reply("GET meta",status:404,[:]) }
		let gate = Signal()
		fx.reply(claim,status:status,["keys":[Fixture.duneKey]])
		let started = fx.hold(claim,gate)
		let task = Task { await fx.alerts() }
		await started.wait()
		if status == 200 { fx.model.saw(try #require(fx.arrivals.unseenReady.first)) }
		if status == 403 {
			await fx.model.get(try decode(Fixture.dune))
			await fx.alerts()
		}
		gate.finish()
		await task.value
		if status == 403 {
			fx.reply(claim,["keys":[Fixture.duneKey]])
			await fx.alerts()
			#expect(fx.posted.count == 1)
			return
		}
		await fx.refresh()
		#expect(fx.posted.isEmpty)
		#expect(!fx.hasArrivalWork)
	}

	@Test func tabletLogout() async {
		let fx = PhoneRig(signedIn:household(),phoneDestination:false)
		await fx.start()
		await fx.poll()
		#expect(!fx.sent(inbox))
		let gate = Signal()
		defer { gate.finish() }
		let started = fx.hold("DELETE sign-in-alerts",gate)
		fx.logout()
		await started.wait()
		#expect(!fx.sent(logoutRoute))
	}

	@Test(arguments:[0,1,2,3]) func durableClaim(mode:Int) async throws {
		let denied = mode==1, granted = mode==2
		let defaults = freshDefaults()
		let fx = paired(defaults)
		let meta = ["api":["versions":[1],"current":1],"features":["ready-claim-replay"]] as [String:Any]
		if mode==3 { fx.reply("GET meta",meta) }
		try await fx.restoreArrival()
		let response = ["state":"ok","items":StubChurn.library + [Fixture.duneInLibrary]] as [String:Any]
		fx.reply(catalog, response)
		fx.reply(claim, status:granted ? 200 : 503, ["keys":[Fixture.duneKey]])
		let started = fx.api.suspend(claim,completed:granted || denied)
		let before=fx.reads(auth)
		let task = Task { await fx.background(90) }
		await started.wait()
		task.cancel()
		await task.value
		#expect(fx.reads(auth)==before+1)
		#expect(fx.posted.isEmpty)
		let next = paired(defaults)
		if mode==3 { next.reply("GET meta",meta); next.reply(claim,["keys":[Fixture.duneKey]]) }
		if denied || granted { next.api.answer(claim,["keys":[String]()]) }
		next.api.answer(catalog, response)
		if granted {
			await next.restore()
			next.reply(feed,status:503,[:])
			await next.alerts()
		} else {
			await next.start()
			await next.refresh()
		}
		if mode==2 { #expect(fx.api.body(of:claim)?["claimIds"] == nil) }
		if mode==3 {
			let ids=try #require(fx.api.body(of:claim)?["claimIds"] as? [String])
			#expect(ids.count==1 && ids == next.api.body(of:claim)?["claimIds"] as? [String])
		}
		#expect(next.notices.allPosted.map(\.key) == (denied ? [] : [Fixture.duneKey]))
	}

	@Test func backgroundRevocation() async {
		let gate = Signal()
		let fx = paired(waiting:gate)
		await fx.restore()
		fx.revoke()
		let began = Signal()
		fx.shelf.onReconnectWait = { began.finish() }
		var returned = false
		let refresh = Task {
			await fx.alerts()
			returned = true
			began.finish()
		}
		await began.wait()
		#expect(fx.store.saved == nil)
		refresh.cancel()
		await gate.check(refresh)
		#expect(returned)
	}

	@Test func slowPosters() async {
		for _ in 0..<2 {
			let gate = Signal()
			let started = Signal()
			let bytes = await ReadyNotifications.posterBytes {
				started.finish()
				await gate.wait()
				return Data([1])
			} expire: {
				await started.wait()
			}
			#expect(bytes == nil)
			gate.finish()
		}
	}

	@Test func independentPushCleanup() async {
		let fx = await ready()
		let gate = Signal()
		defer { gate.finish() }
		let push = fx.hold("DELETE live-activity",gate)
		fx.api.lose(logoutRoute)
		fx.reply(logoutRoute,status:204,[:])
		fx.logout()
		for await _ in push { break }
		let attempted = await eventually { fx.api.requests.filter { $0 == logoutRoute }.count == 2 }
		#expect(attempted)
		#expect(fx.sent("DELETE sign-in-alerts"))
	}

	@Test func staleWidget() async throws {
		let fx = paired()
		try await fx.restoreArrival(cold:true)
		fx.reply("GET library/resume",["state":"ok","items":[Fixture.resume("j1")]])
		fx.reply(feed,["items":[Fixture.downloading()]])
		await fx.start()
		await fx.model.refreshDownloads()
		await fx.model.widgetsSaved()
		try #require(fx.widgets.loadOnItsWay() != nil)
		fx.activity.onShow = {
			fx.activity.onShow = nil
			fx.logout()
			fx.model.phase = .signIn(StubChurn.baseURL)
			fx.idle()
			await fx.switchAccount()
			await fx.refresh()
			await fx.model.widgetsSaved()
			#expect(fx.widgets.loadOnItsWay()==nil)
		}
		await fx.model.updateActivity()
		await fx.model.widgetsSaved()
		#expect(fx.widgets.loadOnItsWay()==nil)
	}

	@Test func staleCatalog() async throws {
		let fx = paired()
		try await fx.readyDune()
		fx.reply(feed,["items":[Fixture.downloading()]])
		await fx.alerts()
		try #require(fx.activeCount==1)
		fx.idle()
		fx.api.lose(catalog)
		await fx.alerts()
		#expect(fx.activeCount==1)
		#expect(fx.posted.isEmpty)
	}

	@Test func staleActivity() async throws {
		let fx=paired()
		try await fx.restoreArrival()
		await fx.alerts()
		fx.api.lose(feed)
		fx.duneArrived()
		await fx.alerts()
		#expect(fx.activeCount==1)
	}

	@Test(arguments:[true,false]) func monitorWins(_ wifi:Bool) async {
		let fx = await ready()
		await fx.model.phoneRefresh(until:.now + .seconds(300)) {
			fx.model.downloadWiFi = wifi
			return !wifi
		}
		#expect(fx.downloadWiFi == wifi)
	}

	@Test(arguments:[true,false]) func expiredPathBudget(cold:Bool) async throws {
		let fx = paired()
		try await fx.restoreArrival(cold:cold)
		fx.duneArrived()
		// Only the network path budget has expired. Hold the alert timer
		// open even if other tests occupy the main actor. boundedArrival
		// separately fires that timer while the feed is still pending.
		let expiry = Signal()
		defer { expiry.finish() }
		await fx.model.phoneRefresh(until: .now, path: {
			Issue.record("An expired path budget must not start a network check")
			return false
		}, alertReserve: .seconds(120), alertTimeout: { _ in await expiry.wait() })
		#expect(fx.posted.map(\.key) == [Fixture.duneKey])
		#expect(!fx.sent(inbox))
	}

	@Test func receiptRotation() async throws {
		let fx = await ready()
		let client = try #require(fx.client)
		let ids = (0...50).map(String.init)
		fx.defaults.set(ids, forKey:"phoneMovieReceipts."+PhoneModel.scope(client.baseURL.absoluteString,"sam"))
		fx.reply(inbox,["phoneId":"p","requests":ids.map { ["id":$0,"itemId":"j"+$0] }] as [String:Any])
		for _ in 0..<2 { _ = await fx.model.refreshInbox(client,session:fx.signOuts) }
		#expect(fx.received?.contains("50") == true)
	}

	@Test func recoveryLogout() async throws {
		let fx = paired()
		try fx.seedCookie()
		fx.defaults.set(Data([1]),forKey:episodeKey)
		fx.reply(auth,["authenticated":true])
		await fx.start()
		fx.logout()
		#expect(fx.defaults.data(forKey:episodeKey) == nil)
		#expect(fx.cookies.all.isEmpty)
		#expect(await eventually { fx.sent(logoutRoute) })
	}

	@Test func staleInbox() async throws {
		let fx = await ready()
		let oldSession = fx.signOuts
		let oldClient = try #require(fx.client)
		let gate = Signal()
		defer { gate.finish() }
		let started = fx.hold(inbox,gate)
		let old = Task { await fx.poll() }
		await started.wait()
		fx.logout()
		fx.model.phase = .signIn(StubChurn.baseURL)
		await fx.switchAccount()
		fx.movie(phone:"next",id:"new")
		await fx.poll()
		#expect(fx.incoming.first?.id == "new")
		let before = fx.api.requests.count
		fx.defaults.set(["private-receipt"], forKey:"phoneMovieReceipts."+PhoneModel.scope(StubChurn.baseURL.absoluteString,"other"))
		#expect(!(await fx.model.refreshInbox(oldClient, session:oldSession)))
		#expect(!fx.api.requests.dropFirst(before).contains(inbox))
		#expect(fx.received != ["private-receipt"])
		gate.finish()
		await old.value
		#expect(fx.incoming.first?.id == "new")
	}

	@Test func coldLibrarySnapshot() async {
		let defaults = freshDefaults()
		let first = paired(defaults)
		await first.start()
		let pending = ["phoneId":"p","requests":[["id":"one","itemId":"fresh"]]] as [String:Any]
		first.churn.answer(inbox,pending)
		first.model.downloadWiFi = true
		await first.poll()
		let next = paired(defaults)
		await next.model.restoreBackgroundSession()
		next.api.answer(inbox,pending)
		next.useWiFi()
		next.api.answer(catalog, ["state":"ok","items":[["id":"fresh","type":"Movie","name":"Fresh"]]])
		next.api.answer("GET playback/items/fresh",Fixture.playback("fresh"))
		await next.poll()
		#expect(next.shelf.hasTransferOrCopy("fresh"))
	}

	@Test func recentCellularCheck() async {
		let defaults = freshDefaults()
		let first = paired(defaults)
		await first.model.phoneRefresh(until: .now + .seconds(30)) { false }
		#expect(first.churn.requested(catalog))
		#expect(first.cookies.all.first?.value==first.client?.sessionCookie?.value && !first.cookies.all.isEmpty)
		let next = paired(defaults)
		await next.model.phoneRefresh(until: .now + .seconds(30)) { false }
		#expect(next.api.requested(inbox))
		#expect(next.api.requested(feed))
		#expect(!next.api.requested(catalog))
	}

	@Test func revokedWithInboxDown() async {
		let fx = paired()
		fx.inboxOutage()
		fx.revoke()
		await fx.background(60)
		#expect(fx.phase != .ready)
		#expect(fx.store.saved == nil)
		#expect(fx.client == nil)
	}

	@Test func sharedLookupBackoff() async throws {
		let fx = await ready()
		let pending = PhoneModel.EpisodeSave(id: UUID(), show: 10, seriesId: nil, tvdbId: nil, name: "Other", season: 1, number: 1)
		fx.defaults.set(try JSONEncoder().encode([pending]), forKey: episodeKey)
		fx.reloadSaves()
		fx.useWiFi()
		fx.movie(item:"new")
		let reads = { fx.libraryReads }
		let before = reads()
		for _ in 0..<3 { await fx.poll() }
		#expect(reads() == before + 1)
		fx.movie(id:"two",item:"new2")
		await fx.poll()
		#expect(reads() == before + 2)
	}

	@Test func expiredMovieError() async {
		let fx = await ready(wifi:true)
		fx.movie(phone:"phone")
		fx.playbackOutage()
		await fx.poll()
		#expect(fx.movieIssue != nil)
		fx.emptyInbox("phone")
		await fx.poll()
		#expect(fx.movieIssue == nil)
		#expect(fx.failedRequests["one"] == nil)
	}

	@Test(arguments:[true,false]) func idleRevocation(restart:Bool) async {
		let first = await PhoneRig.ready()
		let fx = restart ? paired(first.defaults) : first
		let before = fx.libraryReads
		fx.idle()
		fx.inboxOutage()
		fx.revoke()
		await fx.background()
		#expect(fx.libraryReads == before)
		#expect(fx.store.saved == nil)
	}

	@Test func lookupRetry() async {
		let fx = await ready(wifi:true)
		fx.movie(item:"new")
		fx.api.lose(catalog)
		await fx.poll()
		fx.reply(catalog, ["state":"ok","items":[["id":"new","type":"Movie","name":"New"]]])
		fx.reply("GET playback/items/new",Fixture.playback("new"))
		await fx.poll()
		#expect(fx.shelf.hasTransferOrCopy("new"))
	}

	@Test func expiredRequests() async {
		let fx = await received()
		#expect(fx.incoming.count == 1)
		fx.emptyInbox()
		fx.useWiFi()
		await fx.poll()
		#expect(fx.incoming.isEmpty)
		#expect(!fx.sent(video))
	}

	@Test func interruptedFirstLook() async {
		let fx = await restored()
		var ready = false
		fx.model.onceReady { ready = true }
		await fx.activate()
		#expect(ready)
		#expect(fx.sent(catalog))
	}

	@Test func idleInbox() async {
		let fx = paired()
		fx.model.lastLibraryCheck = .now
		await fx.restore()
		await fx.background()
		#expect(fx.sent(inbox))
		#expect(!fx.sent(catalog))
		#expect(fx.sent(feed))
	}

	@Test func coldInbox() async {
		let fx = paired()
		fx.movie()
		await fx.restore()
		#expect(!fx.sent(catalog))
		await fx.poll()
		#expect(fx.phase == .ready)
		#expect(fx.incoming.first?.id == "one")
	}

	@Test func cancelledEpisode() async throws {
		let fx = await ready()
		fx.videoReady()
		let client = try #require(fx.client)
		await fx.shelf.download("j1", seriesId: "j3", client: client, automaticWiFi: true, stillRequested: { false })
		#expect(!fx.hasMovie)
	}

	@Test func liveRevocation() async throws {
		let fx = await received()
		try #require(!fx.incoming.isEmpty)
		fx.reply(inbox, status: 401, [:])
		await fx.poll()
		#expect(fx.client == nil)
		#expect(fx.incoming.isEmpty)
		#expect(fx.downloadPhoneCode == nil)
	}

	@Test func replacedRequest() async throws {
		let fx = await ready(wifi:true)
		fx.movie()
		fx.playbackOutage()
		await fx.poll()
		try #require(fx.movieIssue != nil)
		fx.videoReady()
		fx.movie(id:"two")
		await fx.poll()
		#expect(fx.hasMovie)
	}

	@Test func independentMovieLookup() async {
		let fx = await ready(wifi:true)
		fx.reply(inbox, ["phoneId": "p", "requests": [["id": "one", "itemId": "new"], ["id": "two", "itemId": "j1"]]])
		fx.videoReady()
		let started = fx.api.suspend(catalog)
		let task = Task { await fx.poll() }
		await started.wait()
		for await _ in fx.transferStarted.stream { break }
		let saved = fx.hasMovie
		task.cancel()
		await task.value
		#expect(saved)
	}

	@Test func newMovieRefresh() async {
		let fx = await ready(wifi:true)
		fx.movie(item:"fresh")
		fx.reply(catalog, ["state": "ok", "items": StubChurn.library + [["id": "fresh", "type": "Movie", "name": "Fresh"]]])
		fx.reply("GET playback/items/fresh", Fixture.playback("fresh"))
		await fx.poll()
		#expect(fx.shelf.hasTransferOrCopy("fresh"))
		#expect(fx.api.restricted(catalog))
	}

	@Test func noRetryLoop() async throws {
		let fx = await ready()
		let client = try #require(fx.client)
		fx.useWiFi()
		fx.videoReady()
		await fx.shelf.download("j1", seriesId: nil, client: client, automaticWiFi: true)
		fx.shelf.finished("j1", error: ChurnError.invalidAddress)
		fx.movie()
		fx.playbackOutage()
		await fx.poll()
		await fx.poll()
		#expect(fx.movieIssue != nil)
		#expect(fx.reads(video) == 2)
	}

	@Test func missingSession() async {
		let churn = StubChurn()
		let directory = freshFolder()
		defer { try? FileManager.default.removeItem(at: directory) }
		let offline = OfflineLibrary(directory: directory, sessions: nil, artwork: churn)
		let client = ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn)
		churn.answer(video, Fixture.playback())
		var accepted = false
		await offline.download("j1", seriesId: nil, client: client, automaticWiFi: true, didStart: { accepted = true })
		#expect(!accepted)
		#expect(!offline.hasTransferOrCopy("j1"))
		#expect(offline.problems["j1"] != nil)
	}
}
#endif
