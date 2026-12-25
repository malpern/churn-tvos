#if targetEnvironment(simulator)
import Foundation
import Network
import Synchronization

/// Serves synthetic test media on an OS-assigned, loopback-only TCP port.
final class OfflineFixtureServer: Sendable {
    struct Asset: Sendable {
        enum Delivery: Sendable {
            case immediate
            case delayed(seconds: TimeInterval)
            case heldOpen
            /// Half the file, then nothing more: a download that never ends.
            case halfThenHeld
        }

        let bytes: Data
        let type: String
        let delivery: Delivery

        init(bytes: Data, type: String, delivery: Delivery = .immediate) {
            self.bytes = bytes
            self.type = type
            self.delivery = delivery
        }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "ChurnTests.OfflineFixtureServer")
    private let requests = Mutex<[String]>([])
    private let ready = Mutex<(port: UInt16?, error: String?)>((nil, nil))
    private struct Connections {
        var stopped = false
        var open: [ObjectIdentifier: NWConnection] = [:]
        var held: Set<ObjectIdentifier> = []
        var failHeld = false
    }

    private let connections = Mutex(Connections())

    /// Whether a request is still being held, with its connection open.
    var isHolding: Bool { connections.withLock { !$0.held.isEmpty } }
    var getRequests: [String] { requests.withLock { $0 } }
    var failure: String? { ready.withLock { $0.error } }
    var baseURL: URL? {
        ready.withLock { $0.port }.flatMap { URL(string: "http://127.0.0.1:\($0)") }
    }

    init(assets: [String: Asset]) throws {
        let parameters = NWParameters.tcp
        let loopback = NWEndpoint.Host.ipv4(IPv4Address.loopback)
        parameters.requiredLocalEndpoint = .hostPort(host: loopback, port: .any)
        listener = try NWListener(using: parameters, on: .any)
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let port = self.listener.port?.rawValue
                self.ready.withLock { $0 = (port.flatMap { $0 > 0 ? $0 : nil }, nil) }
            case .failed(let error):
                self.ready.withLock { $0 = (nil, error.localizedDescription) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let key = ObjectIdentifier(connection)
            let accepted = self.connections.withLock { state in
                guard !state.stopped else { return false }
                state.open[key] = connection
                return true
            }
            guard accepted else { connection.cancel(); return }
            connection.stateUpdateHandler = { [weak self] state in
                if case .cancelled = state {
                    self?.connections.withLock {
                        $0.open[key] = nil
                        $0.held.remove(key)
                    }
                }
            }
            connection.start(queue: self.queue)
            self.readRequest(connection, assets: assets, received: Data())
        }
        listener.start(queue: queue)
    }

    /// Make held media unavailable, including on AVFoundation's internal
    /// retries. A terminal response keeps the test independent of TCP timeouts.
    func failHeldRequests() {
        let waiting = connections.withLock { state in
            state.failHeld = true
            let waiting = state.held.compactMap { state.open[$0] }
            state.held.removeAll()
            return waiting
        }
        for connection in waiting { Self.sendMissingSegment(to: connection) }
    }

    private static func sendMissingSegment(to connection: NWConnection) {
        let response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() {
        let open = connections.withLock { state -> [NWConnection] in
            state.stopped = true
            let open = Array(state.open.values)
            state.open.removeAll()
            state.held.removeAll()
            return open
        }
        listener.cancel()
        for connection in open { connection.cancel() }
    }

    /// The other end hanging up is how a cancelled download shows here.
    private func watchForClose(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, complete, error in
            if complete || error != nil { connection.cancel() } else { self?.watchForClose(connection) }
        }
    }

    /// The bytes a "Range: bytes=0-1" header asks for.
    private static func range(in request: String, of count: Int) -> Range<Int>? {
        guard let line = request.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("range: bytes=") }) else { return nil }
        let ends = line.dropFirst("range: bytes=".count).split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard ends.count == 2, let start = ends[0], start < count else { return nil }
        return start..<min((ends[1] ?? count - 1) + 1, count)
    }

    private func readRequest(_ connection: NWConnection, assets: [String: Asset], received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
            guard let self, error == nil, let data else { connection.cancel(); return }
            let request = received + data
            let delimiter = Data("\r\n\r\n".utf8)
            guard let end = request.range(of: delimiter) else {
                if complete || request.count >= 8_192 { connection.cancel() }
                else { self.readRequest(connection, assets: assets, received: request) }
                return
            }
            let line = String(decoding: request[..<end.lowerBound], as: UTF8.self)
                .split(separator: "\r\n", maxSplits: 1).first ?? ""
            let parts = line.split(separator: " ")
            let method = parts.first
            let path = parts.count == 3 ? String(parts[1]) : ""
            if method == "GET" { self.requests.withLock { $0.append(path) } }
            let asset = method == "GET" || method == "HEAD" ? assets[path] : nil
            // AVPlayer plays a file over HTTP only from a server that answers ranges.
            let range = asset.flatMap { Self.range(in: String(decoding: request[..<end.lowerBound], as: UTF8.self), of: $0.bytes.count) }
            let status = asset == nil ? "404 Not Found" : range == nil ? "200 OK" : "206 Partial Content"
            let bytes = asset.map { asset in range.map { asset.bytes[$0] } ?? asset.bytes } ?? Data()
            let type = asset?.type ?? "text/plain"
            var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nAccept-Ranges: bytes\r\n"
            if let range, let asset {
                head += "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(asset.bytes.count)\r\n"
            }
            var response = Data((head + "Content-Length: \(bytes.count)\r\nConnection: close\r\n\r\n").utf8)
            if method == "GET", let asset {
                if case .heldOpen = asset.delivery {
                    let waiting = self.connections.withLock { state in
                        guard !state.stopped, !state.failHeld else { return false }
                        state.held.insert(ObjectIdentifier(connection))
                        return true
                    }
                    if !waiting { Self.sendMissingSegment(to: connection) }
                    return
                }
                if case .halfThenHeld = asset.delivery {
                    self.connections.withLock { _ = $0.held.insert(ObjectIdentifier(connection)) }
                    response.append(bytes.prefix(bytes.count / 2))
                    connection.send(content: response, completion: .idempotent)
                    self.watchForClose(connection)
                    return
                }
                response.append(bytes)
                if case let .delayed(seconds) = asset.delivery {
                    let delayedResponse = response
                    self.queue.asyncAfter(deadline: .now() + seconds) {
                        connection.send(content: delayedResponse, completion: .contentProcessed { _ in connection.cancel() })
                    }
                    return
                }
            }
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
#endif
