import Foundation

/// A way through to the server: bytes in, bytes out, until either side is done.
public protocol Line: AnyObject, Sendable {
    var descriptor: Int32 { get }
    func close()
}

/// Lets other devices reach Churn at this Mac's address, by passing each
/// connection on one port to the Linux machine.
///
/// Two plain threads per connection. Homes have a handful of screens, and the
/// kernel does the waiting, so a paused film costs nothing.
public final class Relay: @unchecked Sendable {
    public typealias Dial = @Sendable () async throws -> any Line

    private let dial: Dial
    private let queue = DispatchQueue(label: "churn.relay")
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    public private(set) var port: UInt16 = 0

    public init(dial: @escaping Dial) { self.dial = dial }

    /// Listens on `port` (0 picks a free one). `local` answers this Mac only.
    public func start(port wanted: UInt16, local: Bool = false) throws {
        guard wanted == 0 || !Self.isTaken(wanted) else { throw POSIXError(.EADDRINUSE) }
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var yes: Int32 = 1, no: Int32 = 0
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, size)
        // One listener for both kinds of address.
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &no, size)
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = wanted.bigEndian
        address.sin6_addr = in6addr_any
        if local { inet_pton(AF_INET6, "::ffff:127.0.0.1", &address.sin6_addr) }
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let ok = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 64) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard ok else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(fd)
            throw POSIXError(code)
        }
        port = UInt16(bigEndian: address.sin6_port)
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        self.source = source
    }

    /// Whether another program has `port` on an IPv4 address. macOS lets it
    /// keep that while Churn listens on the rest, and phones and TVs, which
    /// mostly use IPv4, would then reach the other program.
    private static func isTaken(_ port: UInt16) -> Bool {
        [INADDR_ANY, INADDR_LOOPBACK].contains { place in
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { Darwin.close(fd) }
            var yes: Int32 = 1
            // Connections that ended a moment ago don't count.
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = in_addr_t(place).bigEndian
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            return bound != 0 && errno == EADDRINUSE
        }
    }

    public func stop() {
        source?.cancel()
        source = nil
        listener = -1
    }

    private func accept() {
        let client = Darwin.accept(listener, nil, nil)
        guard client >= 0 else { return }
        Self.quietly(client)
        let dial = dial
        Task {
            guard let line = try? await dial() else {
                Darwin.close(client)
                return
            }
            Self.quietly(line.descriptor)
            let both = Ends(client: client, line: line)
            Self.pump(from: client, to: line.descriptor, both)
            Self.pump(from: line.descriptor, to: client, both)
        }
    }

    /// Without this, writing to a device that just left would end the app.
    private static func quietly(_ fd: Int32) {
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
    }

    /// Closes both sides once both directions have finished.
    private final class Ends: @unchecked Sendable {
        private let lock = NSLock()
        private var open = 2
        private let client: Int32
        private let line: any Line
        init(client: Int32, line: any Line) { (self.client, self.line) = (client, line) }
        func finishedOne() {
            lock.lock()
            open -= 1
            let last = open == 0
            lock.unlock()
            if last { Darwin.close(client); line.close() }
        }
    }

    private static func pump(from: Int32, to: Int32, _ ends: Ends) {
        let thread = Thread {
            var buffer = [UInt8](repeating: 0, count: 128 * 1024)
            copying: while true {
                // Looks again now and then: macOS 27.3 can forget to wake a
                // waiting read when the other end finishes.
                var ready = pollfd(fd: from, events: Int16(POLLIN), revents: 0)
                guard poll(&ready, 1, 2000) != 0 else { continue }
                let count = read(from, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                var sent = 0
                while sent < count {
                    let n = buffer.withUnsafeBytes { write(to, $0.baseAddress! + sent, count - sent) }
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else {
                        // Nobody is listening any more, so stop reading too.
                        shutdown(from, SHUT_RD)
                        break copying
                    }
                    sent += n
                }
            }
            // Passes on "no more from me" and leaves the other way open.
            shutdown(to, SHUT_WR)
            ends.finishedOne()
        }
        thread.stackSize = 256 * 1024
        thread.start()
    }
}

#if DEBUG
/// A plain connection to another computer, for the stand-in server.
final class SocketLine: Line {
    let descriptor: Int32
    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    func close() { Darwin.close(descriptor) }

    static func dial(_ host: String, _ port: UInt16) async throws -> SocketLine {
        var hints = addrinfo(), found: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, String(port), &hints, &found) == 0, let first = found else { throw POSIXError(.EHOSTUNREACH) }
        defer { freeaddrinfo(found) }
        let fd = socket(first.pointee.ai_family, SOCK_STREAM, 0)
        guard connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.ECONNREFUSED)
        }
        return SocketLine(fd)
    }
}
#endif
