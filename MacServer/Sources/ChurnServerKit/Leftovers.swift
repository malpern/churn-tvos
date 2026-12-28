import Foundation

/// What Churn keeps in this person's Library, apart from the server's folder:
/// what trashing the app alone would leave behind. Films are never in here.
public struct Leftovers: Sendable {
    let library: URL
    let bundleID: String

    public init(library: URL = .libraryDirectory, bundleID: String) {
        self.library = library
        self.bundleID = bundleID
    }

    /// Each one is named after this app, so nothing of another app's can match.
    var places: [URL] {
        ["Caches/\(bundleID)", "HTTPStorages/\(bundleID)", "HTTPStorages/\(bundleID).binarycookies",
         "Saved Application State/\(bundleID).savedState", "WebKit/\(bundleID)",
         "Application Support/Churn/Offline-mac"].map { library.appending(path: $0) }
    }

    /// Deletes what it can. These are only caches and window positions, so
    /// one that won't go is no reason to stop.
    public func remove() {
        guard !bundleID.isEmpty else { return }
        for place in places { try? FileManager.default.removeItem(at: place) }
        // Churn's own folder, unless something else is still in it.
        let own = library.appending(path: "Application Support/Churn")
        let left = try? FileManager.default.contentsOfDirectory(atPath: own.path).filter { $0 != ".DS_Store" }
        if left?.isEmpty == true { try? FileManager.default.removeItem(at: own) }
    }
}

extension ServerFolder {
    /// Bytes really taken up. The disks are far bigger on paper.
    public func spaceUsed() -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            total += Int64((try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
