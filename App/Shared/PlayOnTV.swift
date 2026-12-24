import ChurnAPI
import CryptoKit
import Foundation
import Network

// Play on Apple TV without AirPlay: an iPhone asks the Churn app that is open
// on an Apple TV on the same Wi-Fi to play a title itself. The TV says it's
// there over Bonjour. Each side talks to Churn with its own sign-in; what
// crosses the Wi-Fi is which title to play, signed with a key that never
// leaves the iPhone. The first time, the person at the TV allows that iPhone.
//
// One exchange, a line of JSON each way at a time:
//   TV      {"version":1,"challenge":…}   random, used once
//   iPhone  {"key":…,"device":…,"itemId":…,"signature":…}
//   TV      "asking"                      only while the TV asks whether to allow it
//   TV      "playing", "denied", …        and the TV hangs up

/// What the TV sends first: something new to sign, so a recorded request is
/// no use a second time.
struct TVChallenge: Codable, Equatable {
    static let current = 1
    var version = current
    let challenge: Data

    static func fresh() -> TVChallenge {
        TVChallenge(challenge: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }
}

/// An iPhone asking the TV to play something.
struct TVPlayAsk: Codable, Equatable, Sendable {
    /// Whose key signed it: how the TV knows an iPhone it allowed before.
    let key: Data
    /// What the TV calls it when asking: "Sam's iPhone". Not proof of anything.
    let device: String
    let itemId: String
    let signature: Data

    init(itemId: String, device: String, answering challenge: TVChallenge, with key: Curve25519.Signing.PrivateKey) throws {
        self.key = key.publicKey.rawRepresentation
        self.device = device
        self.itemId = itemId
        signature = try key.signature(for: Self.signed(challenge: challenge.challenge, device: device, itemId: itemId))
    }

    /// The key's owner asked for exactly this, just now.
    func answers(_ challenge: TVChallenge) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { return false }
        return key.isValidSignature(signature, for: Self.signed(challenge: challenge.challenge, device: device, itemId: itemId))
    }

    /// Each part with its length, so no two requests sign the same bytes.
    private static func signed(challenge: Data, device: String, itemId: String) -> Data {
        var bytes = Data("churn-play-1".utf8)
        for part in [challenge, Data(device.utf8), Data(itemId.utf8)] {
            withUnsafeBytes(of: UInt32(part.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(part)
        }
        return bytes
    }

    /// The name as the TV shows it: one short line, whatever was sent.
    var shownDevice: String {
        let line = device.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? "iPhone" : String(line.prefix(40))
    }
}

/// How the TV answers.
enum TVPlayAnswer: String, Codable, Sendable {
    /// The TV is asking whether to allow this iPhone; another answer follows.
    case asking
    case playing
    case denied
    /// This Churn has no such title, or the TV is signed in to another Churn.
    case notFound
    /// Something is playing, or another iPhone is being asked about.
    case busy
    /// Nobody is signed in on the TV, or it understands another version.
    case unavailable
}

enum PlayOnTV {
    /// Also listed in each app's Info.plist (NSBonjourServices).
    static let serviceType = "_churn-play._tcp"
    /// How long the TV waits for someone to pick up the remote.
    static let patience: Duration = .seconds(60)
    /// Two demos in simulators may talk to each other: CHURN_DEMO_WIFI=1, Debug builds only.
    static var demoUsesWiFi: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CHURN_DEMO_WIFI"] == "1"
        #else
        false
        #endif
    }
    /// The demo's only TV has Churn closed, and Churn can open it there:
    /// CHURN_DEMO_HOUSE_TV=1, Debug builds only.
    static var demoHouseTV: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CHURN_DEMO_HOUSE_TV"] == "1"
        #else
        false
        #endif
    }
}

enum TVPlayError: Error { case closed, tooLong, timedOut }

/// A connection that carries one line of JSON at a time.
@MainActor
final class LineConnection {
    /// Far more than any message here needs; a stranger can't fill memory.
    static let longest = 4_096
    private let connection: NWConnection
    private var buffer = Data()
    private(set) var closed = false

    init(_ connection: NWConnection) {
        self.connection = connection
        connection.start(queue: .main)
    }

    func close() {
        closed = true
        connection.cancel()
    }

    func send(_ message: some Encodable) async throws {
        var data = try JSONEncoder().encode(message)
        data.append(0x0a)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    func read<Message: Decodable>(_ type: Message.Type) async throws -> Message {
        while true {
            if let end = buffer.firstIndex(of: 0x0a) {
                let line = Data(buffer[..<end])
                buffer = Data(buffer[buffer.index(after: end)...])
                return try JSONDecoder().decode(type, from: line)
            }
            guard buffer.count < Self.longest else { throw TVPlayError.tooLong }
            buffer.append(try await more())
        }
    }

    private func more() async throws -> Data {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: Self.longest) { data, _, _, error in
                if let data, !data.isEmpty { done.resume(returning: data) } else { done.resume(throwing: error ?? TVPlayError.closed) }
            }
        }
    }

    /// Hangs up if `work` takes too long, which also ends any wait inside it.
    func within<Value>(_ limit: Duration, _ work: () async throws -> Value) async throws -> Value {
        let late = Task { [weak self] in
            try await Task.sleep(for: limit)
            self?.close()
        }
        defer { late.cancel() }
        return try await withTaskCancellationHandler(operation: work) {
            Task { @MainActor [weak self] in self?.close() }
        }
    }
}

// MARK: The TV's side

/// Hears iPhones on this Wi-Fi asking to play something.
@MainActor
protocol PlayHearing: AnyObject {
    /// Answers a request whose signature holds. `asking` tells the iPhone the
    /// TV is asking the person in front of it.
    var answer: @MainActor (_ ask: TVPlayAsk, _ asking: @MainActor () async -> Void) async -> TVPlayAnswer { get set }
    /// The iPhone hung up before it was answered.
    var left: @MainActor (TVPlayAsk) -> Void { get set }
    func start()
    func stop()
}

@MainActor
final class PlayListener: PlayHearing {
    var answer: @MainActor (TVPlayAsk, @MainActor () async -> Void) async -> TVPlayAnswer = { _, _ in .unavailable }
    var left: @MainActor (TVPlayAsk) -> Void = { _ in }
    /// Tests: where it listens, without Bonjour.
    var ready: @MainActor (NWEndpoint.Port) -> Void = { _ in }
    private let service: NWListener.Service?
    private var listener: NWListener?
    private var open: [ObjectIdentifier: LineConnection] = [:]
    private static let mostAtOnce = 4

    /// Without a name, Bonjour uses the Apple TV's own: "Living Room".
    init(service: NWListener.Service? = NWListener.Service(type: PlayOnTV.serviceType)) {
        self.service = service
    }

    func start() {
        guard listener == nil, let listener = try? NWListener(using: .tcp) else { return }
        listener.service = service
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.take(connection) }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready: if let port = listener.port { self.ready(port) }
                // Tried again the next time the app comes to the front.
                case .failed: self.stop()
                default: break
                }
            }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        open.values.forEach { $0.close() }
        open = [:]
    }

    private func take(_ connection: NWConnection) {
        guard open.count < Self.mostAtOnce else { return connection.cancel() }
        let line = LineConnection(connection)
        open[ObjectIdentifier(line)] = line
        Task {
            try? await converse(line)
            line.close()
            open[ObjectIdentifier(line)] = nil
        }
    }

    private func converse(_ line: LineConnection) async throws {
        let challenge = TVChallenge.fresh()
        let ask = try await line.within(.seconds(10)) {
            try await line.send(challenge)
            return try await line.read(TVPlayAsk.self)
        }
        guard ask.answers(challenge) else { return }
        // Nothing more is due from the iPhone, so this ends when it hangs up.
        var answered = false
        let watching = Task { [weak self] in
            _ = try? await line.read(TVPlayAsk.self)
            if !answered { self?.left(ask) }
        }
        defer { watching.cancel() }
        let answer = await answer(ask) { try? await line.send(TVPlayAnswer.asking) }
        answered = true
        try await line.send(answer)
    }
}

/// For tests and the demo: hears what it is told to.
@MainActor
final class NoPlayHearing: PlayHearing {
    var answer: @MainActor (TVPlayAsk, @MainActor () async -> Void) async -> TVPlayAnswer = { _, _ in .unavailable }
    var left: @MainActor (TVPlayAsk) -> Void = { _ in }
    private(set) var running = false
    func start() { running = true }
    func stop() { running = false }
}

// MARK: The iPhone's side

/// An Apple TV on this Wi-Fi with Churn open.
struct NearbyTV: Identifiable, Hashable, Sendable {
    let name: String
    let endpoint: NWEndpoint
    var id: String { name }
}

/// A TV to play on: one with Churn open, asked directly, or one where Churn
/// opens its app through the household's Home Assistant.
enum TVChoice: Identifiable, Hashable, Sendable {
    case nearby(NearbyTV)
    case house(HouseTV)

    var name: String {
        switch self {
        case let .nearby(tv): tv.name
        case let .house(tv): tv.name
        }
    }

    var id: String {
        switch self {
        case let .nearby(tv): "nearby \(tv.id)"
        case let .house(tv): "house \(tv.id)"
        }
    }
}

@MainActor
protocol TVPlaying: AnyObject {
    /// Called with every change to the TVs around, on the main actor.
    var changed: @MainActor ([NearbyTV]) -> Void { get set }
    func start()
    func stop()
    /// Asks a TV to play a title, and says how it answered.
    func play(_ itemId: String, on tv: NearbyTV, as device: String,
              asking: @MainActor () -> Void) async throws -> TVPlayAnswer
    /// Signed out: the next person here is a new iPhone to every TV.
    func forgetKey()
}

/// Where asking an Apple TV to play something has got to.
struct TVPlayStatus: Equatable {
    enum Stage: Equatable {
        case sending, asking, playing
        /// Churn asked Home Assistant to open its app there. It can't tell whether it did.
        case opening
        case failed(String)
    }
    let tv: String
    var stage: Stage

    var busy: Bool { stage == .sending || stage == .asking }
    var worked: Bool { stage == .playing || stage == .opening }

    var text: String {
        switch stage {
        case .sending: String(localized: "Asking \(tv)…")
        case .asking: String(localized: "Choose Allow on \(tv)")
        case .playing: String(localized: "Playing on \(tv)")
        case .opening: String(localized: "Opening Churn on \(tv)")
        case let .failed(why): why
        }
    }
}

/// Where the iPhone's key is kept.
protocol SigningKeyStore {
    func loadKey() -> Data?
    func saveKey(_ key: Data) throws
    func deleteKey()
}

@MainActor
final class TVPlayer: TVPlaying {
    var changed: @MainActor ([NearbyTV]) -> Void = { _ in }
    private let keys: any SigningKeyStore
    private var browser: NWBrowser?

    init(keys: any SigningKeyStore) { self.keys = keys }

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: PlayOnTV.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let tvs = results.compactMap { result -> NearbyTV? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return NearbyTV(name: name, endpoint: result.endpoint)
            }
            MainActor.assumeIsolated { self?.changed(tvs.sorted { $0.name < $1.name }) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        changed([])
    }

    func play(_ itemId: String, on tv: NearbyTV, as device: String,
              asking: @MainActor () -> Void) async throws -> TVPlayAnswer {
        let key = try key()
        let line = LineConnection(NWConnection(to: tv.endpoint, using: .tcp))
        defer { line.close() }
        var answer = try await line.within(.seconds(15)) {
            let challenge = try await line.read(TVChallenge.self)
            guard challenge.version == TVChallenge.current else { return TVPlayAnswer.unavailable }
            try await line.send(try TVPlayAsk(itemId: itemId, device: device, answering: challenge, with: key))
            return try await line.read(TVPlayAnswer.self)
        }
        if answer == .asking {
            asking()
            answer = try await line.within(PlayOnTV.patience + .seconds(15)) { try await line.read(TVPlayAnswer.self) }
        }
        return answer
    }

    func forgetKey() { keys.deleteKey() }

    private func key() throws -> Curve25519.Signing.PrivateKey {
        if let saved = keys.loadKey(), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: saved) { return key }
        let key = Curve25519.Signing.PrivateKey()
        try keys.saveKey(key.rawRepresentation)
        return key
    }
}

/// For tests, the demo and the Mac: the TVs it is told about, answering as told.
@MainActor
final class NoTVs: TVPlaying {
    var changed: @MainActor ([NearbyTV]) -> Void = { _ in }
    var answers: [TVPlayAnswer] = [.playing]
    var pause: Duration = .zero
    private var around: [NearbyTV]
    private(set) var running = false
    private(set) var asked: [(itemId: String, tv: String, device: String)] = []
    private(set) var forgotten = 0

    init(_ names: [String] = []) { around = names.map(Self.tv) }

    static func tv(_ name: String) -> NearbyTV {
        NearbyTV(name: name, endpoint: .service(name: name, type: PlayOnTV.serviceType, domain: "local.", interface: nil))
    }

    func start() { running = true; changed(around) }
    func stop() { running = false; changed([]) }
    func hear(_ names: [String]) { around = names.map(Self.tv); changed(around) }

    func play(_ itemId: String, on tv: NearbyTV, as device: String,
              asking: @MainActor () -> Void) async throws -> TVPlayAnswer {
        asked.append((itemId, tv.name, device))
        guard let last = answers.last else { throw TVPlayError.closed }
        for answer in answers {
            if answer == .asking { asking() }
            try await Task.sleep(for: pause)
        }
        return last
    }

    func forgetKey() { forgotten += 1 }
}
