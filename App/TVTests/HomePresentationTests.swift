import SwiftUI
import Testing
import UIKit
@testable import Churn

@MainActor
@Suite struct HomePresentationTests {
    @Test(arguments: ["The Muppet Christmas Carol", "The Muppet Christmas Carol · 1992"])
    func longTitlesWrapAtPosterWidth(_ title: String) throws {
        func height(_ view: some View) throws -> Int {
            let label = view.frame(width: CardSize.posterWidth)
                .environment(\.dynamicTypeSize, .large)
            return try #require(ImageRenderer(content: label).cgImage).height
        }

        let single = try height(Text("Dune").font(.caption))
        let wrapped = try height(Text(verbatim: title).font(.caption))
        let shortCard = try height(ShelfTitleLabel(title: "Dune"))
        let longCard = try height(ShelfTitleLabel(title: title))
        #expect(wrapped > single)
        #expect(longCard - shortCard >= wrapped - single - 1)
    }

    @Test(arguments: [CGSize(width: 160, height: 90), CGSize(width: 90, height: 160)])
    func artworkFillsItsFrameWithoutBleedingOverTheTile(_ sourceSize: CGSize) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: sourceSize, format: format).image { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(CGRect(origin: .zero, size: sourceSize))
        }
        // A wide image overflows a portrait tile horizontally. A tall image
        // overflows a still vertically. Give both spills room to show up.
        let isWide = sourceSize.width > sourceSize.height
        let width = isWide ? CardSize.posterWidth : CardSize.stillWidth
        let height = isWide ? CardSize.posterHeight : CardSize.stillHeight
        let padding: CGFloat = 24
        let tile = ArtworkImage(image: Image(uiImage: source), width: width, height: height)
            .padding(padding)
            .background(.black)
        let renderer = ImageRenderer(content: tile)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int(width + 2 * padding))
        #expect(image.height == Int(height + 2 * padding))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func pixel(x: Int, y: Int) -> UInt8 { pixels[y * image.width + x] }

        let left = Int(padding)
        let top = Int(padding)
        let right = left + Int(width) - 1
        let bottom = top + Int(height) - 1
        let midX = image.width / 2
        let midY = image.height / 2
        #expect(pixel(x: left + 2, y: midY) > 200)
        #expect(pixel(x: right - 2, y: midY) > 200)
        #expect(pixel(x: midX, y: top + 2) > 200)
        #expect(pixel(x: midX, y: bottom - 2) > 200)
        #expect(pixel(x: left - 2, y: midY) < 55)
        #expect(pixel(x: right + 2, y: midY) < 55)
        #expect(pixel(x: midX, y: top - 2) < 55)
        #expect(pixel(x: midX, y: bottom + 2) < 55)
    }

    @Test(arguments: [false, true])
    func posterFocusOutlineContrastsWithArtworkAndStaysInsideTile(isFocused: Bool) throws {
        let width = Int(CardSize.posterWidth)
        let height = Int(CardSize.posterHeight)
        let padding = 12
        let tile = Color(white: 0.5)
            .frame(width: CardSize.posterWidth, height: CardSize.posterHeight)
            .modifier(PosterArtworkStyle(isFocused: isFocused))
            .padding(CGFloat(padding))
            .background(.black)
        let renderer = ImageRenderer(content: tile)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == width + 2 * padding)
        #expect(image.height == height + 2 * padding)
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func pixel(_ x: Int, _ y: Int) -> UInt8 { pixels[y * image.width + x] }

        let midX = image.width / 2
        let midY = image.height / 2
        let right = padding + width - 1
        let bottom = padding + height - 1
        let outline = [pixel(padding + 4, midY), pixel(right - 4, midY),
                       pixel(midX, padding + 4), pixel(midX, bottom - 4)]
        if isFocused {
            #expect(outline.allSatisfy { $0 > 220 })
            #expect(pixel(padding + 8, midY) < 30)
        } else {
            #expect(outline.allSatisfy { (70...180).contains($0) })
        }
        #expect((70...180).contains(pixel(midX, midY)))
        let corners = [pixel(padding + 1, padding + 1), pixel(right - 1, padding + 1),
                       pixel(padding + 1, bottom - 1), pixel(right - 1, bottom - 1)]
        #expect(corners.allSatisfy { $0 < 30 })
        #expect(pixel(padding - 1, midY) < 30)
        #expect(pixel(right + 1, midY) < 30)
        #expect(pixel(midX, padding - 1) < 30)
        #expect(pixel(midX, bottom + 1) < 30)
    }

    @Test func searchReservesSpaceForFocusOnBothSides() throws {
        let results = SearchResults {
            Color.white.frame(width: CardSize.posterWidth, height: 10)
        }
        let renderer = ImageRenderer(content: results)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let row = UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                      count: image.width)
        let left = try #require(row.firstIndex { $0 > 128 })
        let right = try #require(row.lastIndex { $0 > 128 })
        // A 40 pt inset still clipped the shadow beyond the focused poster on Apple TV 4K.
        #expect(left >= 72)
        #expect(image.width - right - 1 >= 72)
    }

    @Test func findSomethingNewLeavesRoomForTheLiftedTile() throws {
        func height(_ view: some View) throws -> CGFloat {
            let renderer = ImageRenderer(content: view.frame(width: CardSize.posterWidth)
                .environment(\.dynamicTypeSize, .large))
            renderer.scale = 1
            return CGFloat(try #require(renderer.cgImage).height)
        }
        let labels = VStack(alignment: .leading, spacing: 12) {
            Text("Find something new").font(.caption).lineLimit(1)
            Text("Search, or ask Siri").font(.caption).lineLimit(1)
        }
        let clearance = try height(FindSomethingNewLabel()) - height(labels) - CardSize.posterHeight
        #expect(clearance >= 23)
    }

    @Test func removingTheFocusedCardRevealsTheCurrentHero() throws {
        let original = try #require(URL(string: "https://example.invalid/old"))
        let movie = try #require(URL(string: "https://example.invalid/movie"))
        let next = try #require(URL(string: "https://example.invalid/new"))
        let focused = FocusedArt(hero: original, shelf: movie)
        #expect(focused.url == movie)
        #expect(focused.dimmed)
        #expect(FocusedArt(hero: next, shelf: movie).url == movie)

        let returned = FocusedArt(hero: next, shelf: nil)
        #expect(returned.url == next)
        #expect(!returned.dimmed)
        #expect(FocusedArt(hero: nil, shelf: nil).url == nil)
    }
}
