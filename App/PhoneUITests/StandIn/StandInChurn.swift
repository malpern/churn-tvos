import ChurnAPI
import Foundation
import Network
import Synchronization

/// The demo's only use of the player's file, which this bundle doesn't have.
enum PlayOnTV { static let demoHouseTV = false }

/// The demo Churn at a real address on this machine, so the app under test signs in, loads and
/// downloads over the network as it does at home, and a test can take the connection away.
final class StandInChurn: Sendable {
    enum Connection: Sendable {
        case good
        /// No way to reach Churn: every request fails at once, as in Airplane Mode.
        case none
        /// Wi-Fi that leads nowhere: requests are taken and never answered.
        case silent
        /// Online, but Churn is down: whatever it sits behind answers with errors.
        case down
    }

    private struct State {
        var mode = Connection.good
        var open: [ObjectIdentifier: NWConnection] = [:]
        var asked: [String] = []
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "StandInChurn", attributes: .concurrent)
    private let demo: DemoServer
    private let movie: Data
    private let state = Mutex(State())

    init(movie: Data, artwork: Bool = false) throws {
        self.movie = movie
        demo = DemoServer(artwork: artwork, movie: "/movie.mp4")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters, on: .any)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.start(queue: queue)
    }

    /// Set once the listener is up.
    var address: URL? {
        listener.port.flatMap { $0.rawValue > 0 ? URL(string: "http://127.0.0.1:\($0.rawValue)") : nil }
    }

    /// Every request that got through, as "GET library".
    var asked: [String] { state.withLock { $0.asked } }

    /// Changes the connection, and drops what was under way. When it goes
    /// silent, that is left waiting instead, until the next change.
    func connection(_ mode: Connection) {
        let open = state.withLock { s -> [NWConnection] in
            s.mode = mode
            guard mode != .silent else { return [] }
            defer { s.open = [:] }
            return Array(s.open.values)
        }
        open.forEach { $0.cancel() }
    }

    func stop() {
        connection(.none)
        listener.cancel()
    }

    private func accept(_ connection: NWConnection) {
        let mode = state.withLock { s in
            if s.mode != .none { s.open[ObjectIdentifier(connection)] = connection }
            return s.mode
        }
        guard mode != .none else { return connection.forceCancel() }
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self, error == nil, let data else { return connection.cancel() }
            let all = received + data
            guard let request = Self.parse(all) else {
                if complete { connection.cancel() } else { self.read(connection, all) }
                return
            }
            guard [.good, .down].contains(self.state.withLock({ $0.mode })) else { return }
            Task { await self.answer(connection, request) }
        }
    }

    private static func parse(_ data: Data) -> URLRequest? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, let url = URL(string: "http://127.0.0.1" + first[1]) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = String(first[0])
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            request.setValue(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces), forHTTPHeaderField: String(line[..<colon]))
        }
        let body = data[end.upperBound...]
        guard body.count >= Int(request.value(forHTTPHeaderField: "Content-Length") ?? "0") ?? 0 else { return nil }
        request.httpBody = Data(body)
        return request
    }

    private func answer(_ connection: NWConnection, _ request: URLRequest) async {
        let path = request.url!.path
        let method = request.httpMethod ?? "GET"
        state.withLock { $0.asked.append("\(method) \(path.replacingOccurrences(of: "/api/v1/", with: ""))") }
        if state.withLock({ $0.mode }) == .down { return send(connection, head("502 Bad Gateway", "text/plain", 0)) }
        if path == "/movie.mp4" { return send(connection, movieAnswer(request), cutShort: method == "HEAD") }
        if path.hasPrefix("/pair/") { return send(connection, head("200 OK", "text/html", 9) + Data("Signed in".utf8)) }
        guard let (data, response) = try? await demo.send(request) else { return connection.cancel() }
        let type = response.value(forHTTPHeaderField: "Content-Type") ?? "application/json"
        send(connection, head("\(response.statusCode) OK", type, data.count) + data)
    }

    private func head(_ status: String, _ type: String, _ count: Int, _ more: String = "") -> Data {
        Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nAccept-Ranges: bytes\r\n\(more)Content-Length: \(count)\r\nConnection: close\r\n\r\n".utf8)
    }

    /// AVPlayer plays a file over HTTP only from a server that answers ranges.
    private func movieAnswer(_ request: URLRequest) -> Data {
        let ends = (request.value(forHTTPHeaderField: "Range") ?? "").replacingOccurrences(of: "bytes=", with: "")
            .split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard ends.count == 2, let start = ends[0], start < movie.count else {
            return head("200 OK", "video/mp4", movie.count) + movie
        }
        let end = min((ends[1] ?? movie.count - 1) + 1, movie.count)
        return head("206 Partial Content", "video/mp4", end - start, "Content-Range: bytes \(start)-\(end - 1)/\(movie.count)\r\n")
            + movie[start..<end]
    }

    private func send(_ connection: NWConnection, _ data: Data, cutShort: Bool = false) {
        // It can have gone silent while the answer was made.
        guard [.good, .down].contains(state.withLock({ $0.mode })) else { return }
        let end = data.range(of: Data("\r\n\r\n".utf8))?.upperBound
        connection.send(content: cutShort ? data.prefix(upTo: end ?? data.endIndex) : data, completion: .contentProcessed { [weak self] _ in
            connection.cancel()
            self?.state.withLock { $0.open[ObjectIdentifier(connection)] = nil }
        })
    }
}
