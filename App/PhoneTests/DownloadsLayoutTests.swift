#if os(iOS)
import ChurnAPI
import ChurnPlayback
import SwiftUI
import Testing
import UIKit
@testable import Churn

@MainActor
@Suite struct DownloadsLayoutTests {
    @Test(arguments: [false, true])
    func artworkWithAMismatchedAspectRatioStaysInsideTheThumbnail(isEpisode: Bool) async throws {
        let rig = PhoneRig()
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        var playback = try #require(Fixture.playback()["item"] as? [String: Any])
        if isEpisode {
            playback["type"] = "Episode"
            playback["seriesName"] = "Holiday Stories"
            playback["seasonNumber"] = 1
            playback["episodeNumber"] = 2
        }
        let item: PlaybackItem = try decode(playback)
        var title = OfflineTitle(item: item, seriesId: nil, addedAt: .distantPast)
        title.state = .ready
        title.bytes = 16_600_000
        // Artwork belongs to a visible shelf entry, never an orphaned file.
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "fixture", transport: rig.churn)
        rig.churn.answer("GET playback/items/" + title.id, ["state": "ok", "item": playback] as [String: Any])
        await rig.model.offline.download(title.id, seriesId: nil, client: client)
        try #require(rig.model.offline.title(title.id) != nil)

        // A wide movie still reproduces the overlap. A tall episode image
        // exercises the other direction of overflow.
        let size = isEpisode ? CGSize(width: 90, height: 160) : CGSize(width: 160, height: 90)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let poster = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 1) { context in
            context.cgContext.setFillColor(UIColor.magenta.cgColor)
            context.cgContext.fill(CGRect(origin: .zero, size: size))
        }
        let art = rig.folder.appending(path: "art", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: art, withIntermediateDirectories: true)
        try poster.write(to: art.appending(path: "\(title.id).jpg"))

        let row = SavedRow(title: title)
            .environment(rig.model)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, .large)
            .frame(width: 320, height: 112, alignment: .leading)
            .padding(.horizontal, 12)
            .background(.black)
        let rendered = try #require(ImageRenderer(content: row).cgImage)
        let bounds = try artworkBounds(in: rendered)
        try #require(!bounds.isNull)
        let thumbnailWidth: CGFloat = isEpisode ? 112 : 56
        let thumbnailHeight: CGFloat = isEpisode ? 63 : 84
        #expect(abs(bounds.width - thumbnailWidth) <= 1)
        #expect(abs(bounds.height - thumbnailHeight) <= 1)
        #expect(bounds.maxX <= 12 + thumbnailWidth + 1)
    }

    private func artworkBounds(in image: CGImage) throws -> CGRect {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        return try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            var bounds = CGRect.null
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let index = (y * image.width + x) * 4
                    if buffer[index] >= 200, buffer[index + 1] <= 55, buffer[index + 2] >= 200 {
                        bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }
            return bounds
        }
    }
}
#endif
