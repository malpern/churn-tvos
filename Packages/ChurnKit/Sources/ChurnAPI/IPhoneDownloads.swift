import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct DownloadPhone: Decodable, Identifiable, Sendable {
	public let id: String
	public let name: String
}

public struct MovieTransfer: Codable, Identifiable, Sendable {
	public let id: String
	public let itemId: String
}

/// A complete snapshot after expiry and acknowledgements. No pagination.
/// Only an unsuccessful request leaves the previous snapshot in force.
public struct PhoneInbox: Decodable, Sendable {
	public let phoneId: String
	public let requests: [MovieTransfer]
}

public extension ChurnClient {
	enum LegacyClaim: Error { case unavailable }
	/// Durable notification delivery requires an explicit grant. A transient
	/// failure leaves the request pending. Only older servers lack this endpoint.
	func authorizedClaim(_ arrivals: [Arrival]) async throws -> Set<String>? {
		struct Claim: Codable { let keys: [String]; var claimIds: [String]? }
		let keys = arrivals.map(\.key)
		let ids = arrivals.map { String($0.requestedAt.timeIntervalSinceReferenceDate.bitPattern) }
		guard !keys.isEmpty else { return [] }
		do {
			let replay: Bool
			do { replay = try await meta().features.contains("ready-claim-replay") }
			catch let ChurnError.http(status,_,_) where status == 404 || status == 501 { replay = false }
			let req = try request(url("ready-alerts/claim"), method: "POST", body: Claim(keys: keys, claimIds: replay ? ids : nil))
			let result: Claim
			do { result = try await send(req) }
			catch let ChurnError.http(status,_,_) where !replay && (status == 404 || status == 501) {
				throw LegacyClaim.unavailable
			}
			return Set(result.keys).intersection(keys)
		} catch let ChurnError.http(status, _, _) where status == 401 || status == 403 {
			return nil
		}
	}


	func signOutPhone() async throws {
		guard token != nil else { return }
		let (data, response) = try await transport.send(request(url("auth/logout"), method: "POST"))
		try Self.check(response, data)
	}

	func downloadPhones() async throws -> [DownloadPhone] {
		struct Response: Decodable { let phones: [DownloadPhone] }
		return try await send(request(url("iphone-downloads")), as: Response.self).phones
	}

	func queueMovies(_ itemIds: [String], on phoneId: String) async throws {
		struct Selection: Encodable { let phoneId: String; let itemIds: [String] }
		let req = try request(url("iphone-downloads"), method: "POST",
							  body: Selection(phoneId: phoneId, itemIds: itemIds))
		let (data, response) = try await transport.send(req)
		try Self.check(response, data)
	}

	func phoneInbox(received: [String]) async throws -> PhoneInbox {
		struct Receipt: Encodable { let received: [String] }
		return try await send(request(url("iphone-downloads/inbox"), method: "POST",
									  body: Receipt(received: received)), as: PhoneInbox.self)
	}
}

#if canImport(Darwin)
/// Also constrain side files and automatic playback lookups on redirects
/// and when the interface changes after the path monitor's last update.
public struct WiFiTransport: HTTPTransport {
	public init(base: any HTTPTransport) { self.base = base }
	let base: any HTTPTransport
	public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
		var request = request
		request.allowsCellularAccess = false
		request.allowsExpensiveNetworkAccess = false
		request.allowsConstrainedNetworkAccess = false
		return try await base.send(request)
	}
}

extension ChurnClient {
	public var wifiOnly: ChurnClient {
		if transport is WiFiTransport { return self }
		return ChurnClient(baseURL: baseURL, token: token, transport: WiFiTransport(base: transport))
	}
}
#endif

extension EpisodeDownload {
	public init(from decoder:Decoder) throws {
		struct Transfer:Decodable {
			let status:String, failed:Bool?, progress:Double, timeLeft:String?
		}
		let t=try Transfer(from:decoder)
		self.init(status:t.failed==true ? "failed":t.status,progress:t.progress,timeLeft:t.timeLeft)
	}
}
