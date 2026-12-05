// Renders the HuaweiSMC icon in the style of System Settings' own sidebar
// icons: Apple's SF Symbol ("laptopcomputer") in white on a gradient rounded
// square. Run on macOS (the GitHub runner) at build time:
//
//   swift Tools/make-icon.swift build/HuaweiSMC.iconset && iconutil -c icns build/HuaweiSMC.iconset
//
// The installer replaces the helper app's icon with the Mac's own MacBook Pro
// icon from CoreTypes.bundle when it finds one; this icon is the fallback, and
// the settings pane's sidebar icon.

import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "HuaweiSMC.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func render(_ px: Int) -> Data? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)

    // Rounded square with the same margin as Apple's sidebar icons
    // (1.0: 4% was a little larger than the others in the sidebar)
    let inset = s * 0.10
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = rect.width * 0.2237
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.56, green: 0.58, blue: 0.62, alpha: 1),   // top
        NSColor(srgbRed: 0.36, green: 0.38, blue: 0.42, alpha: 1),   // bottom
    ])!
    gradient.draw(in: path, angle: -90)

    // Subtle inner highlight along the top edge
    NSColor(white: 1, alpha: 0.18).setStroke()
    path.lineWidth = max(1, s * 0.008)
    path.stroke()

    // SF Symbol
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.5, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let sym = NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let sz = sym.size
        let scale: CGFloat = min(rect.width * 0.66 / sz.width, rect.height * 0.66 / sz.height)
        let w: CGFloat = sz.width * scale, h: CGFloat = sz.height * scale
        sym.draw(in: NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    guard let png = render(px) else { fatalError("render \(px) failed") }
    try png.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
}
print("wrote \(sizes.count) images to \(outDir)")
