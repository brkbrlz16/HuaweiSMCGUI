// Renders the HuaweiSMC icons from Apple's SF Symbol "laptopcomputer", in the
// style of System Settings' own sidebar icons. Run on macOS (the GitHub runner):
//
//   swift Tools/make-icon.swift build/HuaweiSMC.iconset build/Assets.xcassets
//
// 1. build/HuaweiSMC.iconset -> iconutil -> HuaweiSMC.icns
//    Slate gray with a white symbol: the helper app's fallback icon (the
//    installer swaps in this Mac's own MacBook Pro icon when it finds one) and
//    the pane's Finder icon.
// 2. build/Assets.xcassets -> actool -> Assets.car with an image set
//    "SidebarIcon" in two appearances, like macOS 26's sidebar icons:
//      light: white-to-light-gray tile, gray symbol, hairline edge
//      dark:  dark gray tile, light symbol, hairline edge
//    Images from an asset catalog follow the system appearance by themselves,
//    so the sidebar icon switches with light and dark mode.

import AppKit

let args = CommandLine.arguments
let iconsetDir = args.count > 1 ? args[1] : "HuaweiSMC.iconset"
let assetsDir = args.count > 2 ? args[2] : "Assets.xcassets"

struct Style {
    let top: NSColor, bottom: NSColor, edge: NSColor, symbol: NSColor
}

let slate = Style(top: NSColor(srgbRed: 0.56, green: 0.58, blue: 0.62, alpha: 1),
                  bottom: NSColor(srgbRed: 0.36, green: 0.38, blue: 0.42, alpha: 1),
                  edge: NSColor(white: 1, alpha: 0.18),
                  symbol: .white)
let light = Style(top: NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1),
                  bottom: NSColor(srgbRed: 0.90, green: 0.90, blue: 0.92, alpha: 1),
                  edge: NSColor(white: 0, alpha: 0.16),
                  symbol: NSColor(srgbRed: 0.43, green: 0.43, blue: 0.45, alpha: 1))
let dark = Style(top: NSColor(srgbRed: 0.30, green: 0.30, blue: 0.32, alpha: 1),
                 bottom: NSColor(srgbRed: 0.20, green: 0.20, blue: 0.22, alpha: 1),
                 edge: NSColor(white: 1, alpha: 0.16),
                 symbol: NSColor(srgbRed: 0.86, green: 0.86, blue: 0.88, alpha: 1))

func render(_ px: Int, _ style: Style) -> Data? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)

    // Same margin as Apple's sidebar icons (measured: same 40 px tile at 2x)
    let inset = s * 0.10
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = rect.width * 0.2237
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    NSGradient(colors: [style.top, style.bottom])!.draw(in: path, angle: -90)

    // Hairline edge
    let edgeRect = rect.insetBy(dx: s * 0.004, dy: s * 0.004)
    let edge = NSBezierPath(roundedRect: edgeRect, xRadius: radius, yRadius: radius)
    style.edge.setStroke()
    edge.lineWidth = max(1, s * 0.008)
    edge.stroke()

    let config = NSImage.SymbolConfiguration(pointSize: s * 0.5, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [style.symbol]))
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

func write(_ data: Data?, _ path: String) throws {
    guard let data else { fatalError("render failed: \(path)") }
    try data.write(to: URL(fileURLWithPath: path))
}

// 1. iconset
try FileManager.default.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes { try write(render(px, slate), "\(iconsetDir)/\(name).png") }

// 2. asset catalog with light and dark sidebar icon (64 pt, @1x and @2x)
let setDir = "\(assetsDir)/SidebarIcon.imageset"
try FileManager.default.createDirectory(atPath: setDir, withIntermediateDirectories: true)
try write(render(64, light), "\(setDir)/light.png")
try write(render(128, light), "\(setDir)/light@2x.png")
try write(render(64, dark), "\(setDir)/dark.png")
try write(render(128, dark), "\(setDir)/dark@2x.png")
let darkAppearance = #"[ { "appearance" : "luminosity", "value" : "dark" } ]"#
let setJSON = """
{
  "images" : [
    { "idiom" : "universal", "scale" : "1x", "filename" : "light.png" },
    { "idiom" : "universal", "scale" : "2x", "filename" : "light@2x.png" },
    { "idiom" : "universal", "scale" : "1x", "filename" : "dark.png", "appearances" : \(darkAppearance) },
    { "idiom" : "universal", "scale" : "2x", "filename" : "dark@2x.png", "appearances" : \(darkAppearance) }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"""
try setJSON.write(toFile: "\(setDir)/Contents.json", atomically: true, encoding: .utf8)
try #"{ "info" : { "author" : "xcode", "version" : 1 } }"#
    .write(toFile: "\(assetsDir)/Contents.json", atomically: true, encoding: .utf8)

print("wrote \(iconsetDir) and \(assetsDir)")
