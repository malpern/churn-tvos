import CryptoKit
import Foundation

/// The unused Linux disk, straight from Debian.
///
/// The app knows the exact file it wants by its fingerprint, so it doesn't
/// matter who hands it over: anything else is thrown away.
public struct LinuxDisk: Codable, Equatable, Sendable {
    /// Tried in order.
    public var from: [URL]
    public var sha512: String

    public enum Failure: Error, Equatable { case notGenuine, noDiskInside, offline }

    /// Downloads, checks and unpacks it to `target`. A lost connection picks
    /// up where it left off.
    public func fetch(to target: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let files = FileManager.default
        guard !files.fileExists(atPath: target.path) else { return }
        let work = target.deletingLastPathComponent().appending(path: "getting-linux")
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        let archive = work.appending(path: "linux.tar.xz")
        if (try? Self.fingerprint(archive)) != sha512 {
            try? files.removeItem(at: archive)
            try await download(to: archive, progress: progress)
            guard try Self.fingerprint(archive) == sha512 else {
                try? files.removeItem(at: archive)
                throw Failure.notGenuine
            }
        }
        progress(1)
        try await Task.detached {
            let unpack = Process()
            unpack.executableURL = URL(filePath: "/usr/bin/tar")
            unpack.arguments = ["-xf", archive.path, "-C", work.path]
            try unpack.run()
            unpack.waitUntilExit()
        }.value
        let inside = try files.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
        guard let disk = inside.first(where: { $0.pathExtension == "raw" }) else {
            throw Failure.noDiskInside
        }
        // Room to grow; a sparse file, so it takes no space yet.
        let file = try FileHandle(forWritingTo: disk)
        try file.truncate(atOffset: 20 << 30)
        try file.close()
        // Moved in one step, so a crash can't leave half a disk in place.
        try files.moveItem(at: disk, to: target)
        try? files.removeItem(at: work)
    }

    static func fingerprint(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA512()
        while let part = try handle.read(upToCount: 4 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func download(to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        var resume: Data?
        for attempt in 0..<12 {
            let source = from[attempt % from.count]
            do {
                return try await Fetch(to: file, progress: progress).run(source, resume: resume)
            } catch let error as URLError {
                resume = error.downloadTaskResumeData
                try await Task.sleep(for: .seconds(min(20, 1 << attempt)))
            }
        }
        throw Failure.offline
    }
}

/// One download with its progress.
private final class Fetch: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let file: URL
    private let progress: @Sendable (Double) -> Void
    private var done: CheckedContinuation<Void, Error>?
    private var moved: Result<Void, Error> = .failure(URLError(.badServerResponse))

    init(to file: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.file = file
        self.progress = progress
    }

    func run(_ source: URL, resume: Data?) async throws {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = resume.map(session.downloadTask(withResumeData:)) ?? session.downloadTask(with: source)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                done = c
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten got: Int64, totalBytesExpectedToWrite all: Int64) {
        if all > 0 { progress(Double(got) / Double(all)) }
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo temporary: URL) {
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard code < 300 else { return }
        // It's deleted when this returns, so it's moved here.
        moved = Result { try FileManager.default.moveItem(at: temporary, to: file) }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { done?.resume(throwing: error) } else { done?.resume(with: moved) }
        done = nil
    }
}
