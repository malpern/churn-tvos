import Foundation

/// Which folders on this Mac hold the movies and the shows.
public struct FilmsFolder: Equatable, Sendable {
    /// What the person chose.
    public let chosen: URL
    public let movies: URL
    public let shows: URL

    /// Works with folders as people already have them: `Movies` and `TV Shows`
    /// inside the chosen folder when they're there, otherwise the chosen
    /// folder is itself the movies. `spare` is an empty folder to stand in for
    /// shows then, so nothing is added to a folder that's already in use.
    public init(chosen: URL, spare: URL) {
        self.chosen = chosen
        let inside = (try? FileManager.default.contentsOfDirectory(
            at: chosen, includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles)) ?? []
        func named(_ names: Set<String>) -> URL? {
            inside.first {
                names.contains($0.lastPathComponent.lowercased())
                    && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
        }
        shows = named(["tv shows", "tv", "shows", "series", "tv series"]) ?? spare
        movies = named(["movies", "films", "film"]) ?? chosen
    }

    /// A new, empty place for films, or an old one left as it is.
    public static func prepare(_ chosen: URL) throws {
        let files = FileManager.default
        let isNew = (try? files.contentsOfDirectory(at: chosen, includingPropertiesForKeys: nil,
                                                    options: .skipsHiddenFiles))?.isEmpty ?? true
        guard isNew else { return }
        for name in ["Movies", "TV Shows"] {
            try files.createDirectory(at: chosen.appending(path: name), withIntermediateDirectories: true)
        }
    }

    /// Puts a dropped film in place, in a folder of its own as Jellyfin likes.
    /// Copying on the same disk is instant and takes no more space.
    @discardableResult
    public func add(_ file: URL) throws -> URL {
        let files = FileManager.default
        let inPlace = [movies, shows].contains {
            file.standardizedFileURL.path.hasPrefix($0.standardizedFileURL.path + "/")
        }
        if inPlace { return file }
        var isFolder: ObjCBool = false
        files.fileExists(atPath: file.path, isDirectory: &isFolder)
        let folder = isFolder.boolValue
            ? movies : movies.appending(path: file.deletingPathExtension().lastPathComponent)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: file.lastPathComponent)
        guard !files.fileExists(atPath: target.path) else { return target }
        try files.copyItem(at: file, to: target)
        return target
    }

    public static let filmTypes: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mpg", "mpeg", "wmv",
    ]
}
