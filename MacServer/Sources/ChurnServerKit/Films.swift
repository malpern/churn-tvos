import CoreServices
import Foundation

/// Notices films added to, changed in or taken out of the films folder.
public final class FilmsWatcher: @unchecked Sendable {
    private let folders: [URL]
    private let changed: @Sendable ([URL]) -> Void
    private var stream: FSEventStreamRef?

    public init(folders: [URL], changed: @escaping @Sendable ([URL]) -> Void) {
        self.folders = folders
        self.changed = changed
    }

    deinit { stop() }

    public func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let created = FSEventStreamCreate(
            nil,
            { _, info, _, paths, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<FilmsWatcher>.fromOpaque(info).takeUnretainedValue()
                let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                watcher.changed(list.map { URL(filePath: $0) })
            },
            &context, folders.map(\.path) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            // Gathers a copy's many small changes into one message.
            2,
            UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        guard let created else { return }
        FSEventStreamSetDispatchQueue(created, DispatchQueue(label: "churn.films"))
        FSEventStreamStart(created)
        stream = created
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}

/// "These changed", in the words Jellyfin understands.
public struct FilmsMessage: Sendable, Equatable {
    /// Paths as Linux sees them.
    public let paths: [String]

    /// Finder's own files and anything outside the two folders don't count.
    public init(films: FilmsFolder, changed: [URL]) {
        // /var and /private/var are the same place; the watcher uses the latter.
        func base(_ url: URL) -> String {
            let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
            return path.hasSuffix("/") ? path : path + "/"
        }
        // Shows first: their folder can be inside the movies one.
        let roots = [(base(films.shows), "/data/media/tv/"), (base(films.movies), "/data/media/movies/")]
        var seen = Set<String>()
        paths = changed.compactMap { url in
            let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
            guard !url.lastPathComponent.hasPrefix("."),
                  let (root, linux) = roots.first(where: { path.hasPrefix($0.0) }),
                  path.count > root.count else { return nil }
            let told = linux + path.dropFirst(root.count)
            return seen.insert(told).inserted ? told : nil
        }
    }

    var body: Data {
        struct Update: Encodable { let Path: String; let UpdateType = "Modified" }
        struct Body: Encodable { let Updates: [Update] }
        return (try? JSONEncoder().encode(Body(Updates: paths.map(Update.init)))) ?? Data()
    }

    /// One small HTTP request over the private line. Nothing waits for the
    /// answer: a missed message is made up for by Jellyfin's own daily look.
    func send(key: String?, over dial: @Sendable () async throws -> any Line) async {
        guard let key, !paths.isEmpty, let line = try? await dial() else { return }
        let body = body
        var request = Data("""
        POST /Library/Media/Updated HTTP/1.1\r
        Host: localhost\r
        Authorization: MediaBrowser Token="\(key)"\r
        Content-Type: application/json\r
        Content-Length: \(body.count)\r
        Connection: close\r
        \r

        """.utf8)
        request.append(body)
        let bytes = [UInt8](request)
        await Task.detached {
            var sent = 0
            while sent < bytes.count {
                let n = bytes.withUnsafeBytes { write(line.descriptor, $0.baseAddress! + sent, bytes.count - sent) }
                guard n > 0 else { break }
                sent += n
            }
            var answer = [UInt8](repeating: 0, count: 512)
            _ = read(line.descriptor, &answer, answer.count)
            line.close()
        }.value
    }
}
