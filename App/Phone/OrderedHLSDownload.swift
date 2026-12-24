import ChurnAPI
import Foundation

/// Recovers a muxed, fragmented MP4 when a seek-driven Jellyfin HLS
/// download loses a segment. AVAssetDownloadTask can request segments out
/// of order. Reading the VOD in order keeps one transcode moving forward.
enum OrderedHLSDownload {
    private enum Failure: LocalizedError {
        case unsupportedPlaylist, invalidResource, incompleteFile, http(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedPlaylist:
                String(localized: "This stream can't be saved using the download retry.")
            case .invalidResource:
                String(localized: "Churn returned an invalid download address.")
            case .incompleteFile:
                String(localized: "Churn returned an incomplete video file.")
            case .http(let status):
                String(localized: "Churn answered \(status) while saving this video.")
            }
        }
    }

    // Current Jellyfin VODs use three-second segments. The limit allows
    // unusually long titles while bounding the playlist and sequence.
    private static let maximumPlaylistBytes = 8 * 1024 * 1024
    private static let maximumSegments = 20_000
    private static let copyChunkSize = 256 * 1024

    /// Core Media wraps an unavailable HLS segment as -12938. Check the
    /// structured error, including a wrapper's underlying error.
    static func isMissingSegment(_ error: any Error) -> Bool {
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let value = current else { return false }
            if value.domain == "CoreMediaErrorDomain" && value.code == -12938 { return true }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// A Churn Jellyfin playlist, as opposed to an unrelated HLS source.
    static func isJellyfinPlaylist(_ url: URL, itemID: String, server: URL) -> Bool {
        isSameOrigin(url, as: server)
            && url.user == nil && url.password == nil && url.fragment == nil
            && playbackPrefixes(itemID).contains { url.path == $0 + "hls.m3u8" }
    }

    /// Downloads one initialization file and each advertised segment, then
    /// installs the assembled file in one move. A cancelled or failed attempt
    /// leaves only the previous complete file, if there was one.
    static func save(_ manifest: URL, itemID: String, client: ChurnClient, to destination: URL, wifiOnly: Bool = false,
                     progressed: @escaping @Sendable (Double) async -> Void) async throws {
        guard isJellyfinPlaylist(manifest, itemID: itemID, server: client.baseURL) else {
            throw Failure.invalidResource
        }
        let base = URLSessionConfiguration.ephemeral
        let configuration = wifiOnly ? OfflineLibrary.wifiOnly(base) : base
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 45
        configuration.allowsConstrainedNetworkAccess = false
        let session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let files = FileManager.default
        let folder = destination.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = partialURL(for: destination)
        defer { try? files.removeItem(at: partial) }
        guard files.createFile(atPath: partial.path, contents: nil) else { throw Failure.incompleteFile }

        let resources = try await resources(manifest, itemID: itemID, session: session, token: client.token)
        let output = try FileHandle(forWritingTo: partial)
        defer { try? output.close() }
        for (index, url) in resources.enumerated() {
            try Task.checkCancellation()
            let local = try await fetch(url, session: session, token: client.token)
            defer { try? files.removeItem(at: local) }
            let input = try FileHandle(forReadingFrom: local)
            defer { try? input.close() }
            try validateFragment(input, initialization: index == 0)
            while let data = try input.read(upToCount: copyChunkSize), !data.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: data)
            }
            if index > 0 { await progressed(Double(index) / Double(resources.count - 1)) }
        }
        try output.close()
        try Task.checkCancellation()
        // The caller gives each attempt a new destination. Never replace a
        // saved copy in place, including after a retry or a cancellation.
        try files.moveItem(at: partial, to: destination)
    }

    static func partialURL(for destination: URL) -> URL {
        let name = destination.deletingPathExtension().lastPathComponent
        return destination.deletingLastPathComponent().appending(path: ".\(name).partial")
    }

    // Read top-level MP4 box headers without loading the media into memory.
    // Reject a response with a misleading 200 or a truncated box.
    private static func validateFragment(_ input: FileHandle, initialization: Bool) throws {
        let length = try input.seekToEnd()
        var offset: UInt64 = 0
        var required: Set<String> = initialization ? ["ftyp", "moov"] : ["moof", "mdat"]
        while offset < length {
            try input.seek(toOffset: offset)
            guard let header = try input.read(upToCount: 8), header.count == 8 else {
                throw Failure.incompleteFile
            }
            var size = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            var headerSize: UInt64 = 8
            if size == 1 {
                guard let extended = try input.read(upToCount: 8), extended.count == 8 else {
                    throw Failure.incompleteFile
                }
                size = extended.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                headerSize = 16
            } else if size == 0 {
                size = length - offset
            }
            guard size >= headerSize, size <= length - offset else { throw Failure.incompleteFile }
            required.remove(String(decoding: header.suffix(4), as: UTF8.self))
            offset += size
        }
        guard required.isEmpty else { throw Failure.incompleteFile }
        try input.seek(toOffset: 0)
    }

    private static func resources(_ url: URL, itemID: String, session: URLSession, token: String?) async throws -> [URL] {
        let first = try await playlist(url, session: session, token: token)
        let mediaURL: URL
        let media: [String]
        if let variant = first.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }) {
            let attributes = first[variant]
            // The Jellyfin profile muxes its primary audio. A separate
            // audio rendition would produce a silent file if omitted.
            guard !attributes.contains(",AUDIO="), !attributes.contains(":AUDIO="),
                  first.indices.contains(variant + 1), !first[variant + 1].hasPrefix("#") else {
                throw Failure.unsupportedPlaylist
            }
            mediaURL = try asset(first[variant + 1], relativeTo: url, itemID: itemID)
            media = try await playlist(mediaURL, session: session, token: token)
        } else {
            mediaURL = url
            media = first
        }
        return try mediaResources(media, url: mediaURL, itemID: itemID)
    }

    private static func mediaResources(_ lines: [String], url: URL, itemID: String) throws -> [URL] {
        guard lines.last == "#EXT-X-ENDLIST" else { throw Failure.unsupportedPlaylist }
        var result: [URL] = []
        var expectsSegment = false
        for line in lines.dropFirst().dropLast() {
            if line.hasPrefix("#EXT-X-MAP:") {
                let prefix = "#EXT-X-MAP:URI=\""
                guard result.isEmpty, !expectsSegment, line.hasPrefix(prefix), line.hasSuffix("\""),
                      !line.dropFirst(prefix.count).dropLast().contains("\"") else {
                    throw Failure.unsupportedPlaylist
                }
                result.append(try asset(String(line.dropFirst(prefix.count).dropLast()), relativeTo: url, itemID: itemID))
            } else if line.hasPrefix("#EXTINF:") {
                guard !result.isEmpty, !expectsSegment else { throw Failure.unsupportedPlaylist }
                expectsSegment = true
            } else if line.hasPrefix("#") {
                if ["#EXT-X-KEY:", "#EXT-X-BYTERANGE:", "#EXT-X-DISCONTINUITY", "#EXT-X-GAP",
                    "#EXT-X-STREAM-INF:"].contains(where: { line.hasPrefix($0) }) {
                    throw Failure.unsupportedPlaylist
                }
            } else {
                guard expectsSegment, result.count <= maximumSegments else { throw Failure.unsupportedPlaylist }
                result.append(try asset(line, relativeTo: url, itemID: itemID))
                expectsSegment = false
            }
        }
        guard !expectsSegment, result.count >= 2 else { throw Failure.unsupportedPlaylist }
        return result
    }

    private static func playlist(_ url: URL, session: URLSession, token: String?) async throws -> [String] {
        let local = try await fetch(url, session: session, token: token)
        defer { try? FileManager.default.removeItem(at: local) }
        guard let size = try local.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= maximumPlaylistBytes else { throw Failure.unsupportedPlaylist }
        let lines = try String(contentsOf: local, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.first == "#EXTM3U" else { throw Failure.unsupportedPlaylist }
        return lines
    }

    private static func fetch(_ url: URL, session: URLSession, token: String?) async throws -> URL {
        var request = URLRequest(url: url)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (file, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw Failure.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return file
    }

    private static func playbackPrefixes(_ itemID: String) -> [String] {
        ["/api/playback/items/\(itemID)/", "/api/v1/playback/items/\(itemID)/"]
    }

    private static func asset(_ path: String, relativeTo url: URL, itemID: String) throws -> URL {
        guard let resolved = URL(string: path, relativeTo: url)?.absoluteURL, isSameOrigin(resolved, as: url),
              playbackPrefixes(itemID).contains(where: { resolved.path.hasPrefix($0 + "jellyfin/") }),
              !resolved.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              resolved.user == nil, resolved.password == nil, resolved.fragment == nil else {
            throw Failure.invalidResource
        }
        return resolved
    }

    private static func isSameOrigin(_ a: URL, as b: URL) -> Bool {
        let scheme = a.scheme?.lowercased()
        guard scheme == "http" || scheme == "https", scheme == b.scheme?.lowercased(),
              let host = a.host?.lowercased(), host == b.host?.lowercased() else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        return (a.port ?? defaultPort) == (b.port ?? defaultPort)
    }

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
