import AppKit

// Usage: make-icons <outdir> [ios]. Draws Churn's tvOS icon layers and Top Shelf
// images, or with "ios" the iPhone app icon (an AppIcon.appiconset).
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let ios = CommandLine.arguments.dropFirst(2).first == "ios"
let peach = NSColor(srgbRed: 1.0, green: 0.878, blue: 0.761, alpha: 1)

func png(_ w: Int, _ h: Int, _ name: String, opaque: Bool, _ draw: (CGRect) -> Void) {
    // Opaque images carry no alpha channel: App Store refuses an iPhone icon with
    // one. AppKit can't draw into a 3-channel bitmap (its context comes back nil
    // and the image stays black), so draw into a CGContext that skips alpha.
    let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
    let rect = CGRect(x: 0, y: 0, width: w, height: h)
    if !opaque { cg.clear(rect) }
    draw(rect)
    NSGraphicsContext.restoreGraphicsState()
    let url = out.appending(path: name)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cg.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest), "couldn't write \(name)")
}

func background(_ r: CGRect) {
    NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.13, blue: 0.10, alpha: 1),
                        NSColor(srgbRed: 0.067, green: 0.067, blue: 0.067, alpha: 1)])!
        .draw(in: r, angle: -90)
    // A warm glow behind where the word sits.
    let glow = NSGradient(colors: [peach.withAlphaComponent(0.18), peach.withAlphaComponent(0)])!
    glow.draw(fromCenter: CGPoint(x: r.midX, y: r.midY), radius: 0,
              toCenter: CGPoint(x: r.midX, y: r.midY), radius: r.width * 0.45, options: [])
}

/// The wordmark, its height a share of the canvas height, centred at x.
func word(_ r: CGRect, height share: CGFloat, centerX: CGFloat? = nil) {
    var size = r.height * share
    let font = { (s: CGFloat) in
        NSFont.systemFont(ofSize: s, weight: .heavy).withDesign(.rounded)
    }
    var attrs: [NSAttributedString.Key: Any] = [.font: font(size), .foregroundColor: peach, .kern: -size * 0.02]
    var text = NSAttributedString(string: "Churn", attributes: attrs)
    // Keep it within 70% of the width.
    if text.size().width > r.width * 0.7 {
        size *= r.width * 0.7 / text.size().width
        attrs[.font] = font(size); attrs[.kern] = -size * 0.02
        text = NSAttributedString(string: "Churn", attributes: attrs)
    }
    let s = text.size()
    text.draw(at: CGPoint(x: (centerX ?? r.midX) - s.width / 2, y: r.midY - s.height / 2))
}

extension NSFont {
    func withDesign(_ d: NSFontDescriptor.SystemDesign) -> NSFont {
        fontDescriptor.withDesign(d).flatMap { NSFont(descriptor: $0, size: pointSize) } ?? self
    }
}

// iPhone: one opaque 1024 square, the wordmark's C on the TV icon's background.
// Words don't read at home-screen size, so it's the letter alone.
if ios {
    png(1024, 1024, "AppIcon.appiconset/icon.png", opaque: true) { r in
        background(r)
        let size = r.height * 0.82
        let font = NSFont.systemFont(ofSize: size, weight: .heavy).withDesign(.rounded)
        let text = NSAttributedString(string: "C", attributes: [.font: font, .foregroundColor: peach])
        let bounds = text.boundingRect(with: r.size, options: [.usesDeviceMetrics])
        // draw(at:) places the bottom of the line, a descender below the baseline.
        text.draw(at: CGPoint(x: r.midX - bounds.midX, y: r.midY - bounds.midY + font.descender))
    }
    let contents = #"{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#
    try! Data(contents.utf8).write(to: out.appending(path: "AppIcon.appiconset/Contents.json"))
    exit(0)
}

// Home screen icon (400x240 @1x and @2x) and the App Store one (1280x768).
for (dir, w, h, scales) in [("App Icon.imagestack", 400, 240, [1, 2]),
                            ("App Icon - App Store.imagestack", 1280, 768, [1])] {
    for scale in scales {
        let suffix = scale == 1 ? "" : "@\(scale)x"
        png(w * scale, h * scale, "\(dir)/Back.imagestacklayer/Content.imageset/back\(suffix).png", opaque: true, background)
        png(w * scale, h * scale, "\(dir)/Front.imagestacklayer/Content.imageset/front\(suffix).png", opaque: false) {
            word($0, height: 0.42)
        }
    }
}
// Top Shelf: the word on the left third, as Apple's apps do.
for (dir, w, h) in [("Top Shelf Image.imageset", 1920, 720), ("Top Shelf Image Wide.imageset", 2320, 720)] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@\(scale)x"
        png(w * scale, h * scale, "\(dir)/topshelf\(suffix).png", opaque: true) { r in
            background(r)
            word(r, height: 0.3)
        }
    }
}
