import ChurnAPI
import Foundation

/// The estimated space needed to start one download, including room for
/// the current fragment, temporary files and other writes by iOS.
enum OfflineStorage {
    static let reserve: Int64 = 500_000_000

    static func mediaBytes(runtimeTicks: Int?) -> Int64 {
        // Medium video can use 5 Mbps before audio and container overhead.
        // Older servers may omit the runtime, so budget for a two-hour title.
        let duration = runtimeTicks.flatMap { $0 > 0 ? Ticks.seconds($0) : nil } ?? 7_200
        return Int64((duration * 700_000).rounded(.up))
    }

    #if os(iOS)
    static func availableBytes() -> Int64? {
        let url = URL.homeDirectory
        guard let capacity = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey,
                                                               .volumeAvailableCapacityForImportantUsageKey]) else { return nil }
        // Use the lower figure so a download doesn't depend on iOS purging caches.
        return [capacity.volumeAvailableCapacity.map { Int64($0) },
                capacity.volumeAvailableCapacityForImportantUsage].compactMap { $0 }.min()
    }
    #endif

    static func failureMessage(_ error: any Error) -> String {
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let cause = current else { break }
            if (cause.domain == NSCocoaErrorDomain && cause.code == CocoaError.fileWriteOutOfSpace.rawValue)
                || (cause.domain == NSPOSIXErrorDomain && cause.code == Int(ENOSPC)) {
                return String(localized: "There isn't enough free storage to finish this download.")
            }
            current = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return error.localizedDescription
    }
}

struct OfflineStoragePrompt: Identifiable {
    struct Request {
        let itemID: String
        let title: String
        let seriesID: String?
        let runtimeTicks: Int?
    }

    struct Removal: Equatable, Identifiable {
        let id: String
        let name: String
        let addedAt: Date
        let bytes: Int64
    }

    let id = UUID()
    let request: Request
    let availableBytes: Int64?
    let requiredBytes: Int64
    let removals: [Removal]

    var failureMessage: String {
        if availableBytes == nil {
            return String(localized: "Churn couldn't check the available storage.")
        }
        return OfflineStorage.failureMessage(CocoaError(.fileWriteOutOfSpace))
    }
}
