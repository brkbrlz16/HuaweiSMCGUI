// Renders the HuaweiSMC icon: an original drawing (an open laptop with a gauge
// on its screen) on a neutral tile, in the style of System Settings' own
// sidebar icons. No SF Symbols: Apple's terms don't allow them in app icons.
// Run on macOS (the GitHub runner):
//
//   swift Tools/make-icon.swift build/HuaweiSMC.iconset build/Assets.xcassets
//
// 1. build/HuaweiSMC.iconset -> iconutil -> HuaweiSMC.icns
//    The helper app's icon (also shown on its notifications) and the pane's
//    Finder icon.
// 2. build/Assets.xcassets -> actool -> Assets.car with the image set
//    "SidebarIcon" used in the System Settings sidebar.
//    1.0.5 had separate light and dark versions, but System Settings caches
//    a third-party pane's icon in whichever mode it first drew it (and no
//    cache reset tried brings it back), so since 1.0.6 both are the same
//    neutral mid-gray tile, which sits between Apple's light and dark icons.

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
// Neutral: a little lighter than the slate icon, white symbol, soft edge
let neutral = Style(top: NSColor(srgbRed: 0.64, green: 0.65, blue: 0.68, alpha: 1),
                    bottom: NSColor(srgbRed: 0.47, green: 0.48, blue: 0.51, alpha: 1),
                    edge: NSColor(white: 1, alpha: 0.20),
                    symbol: .white)
let light = neutral
let dark = neutral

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

    drawGlyph(in: rect, style: style)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

/// The glyph, drawn from plain shapes: a laptop seen from the front (screen
/// with a thick bezel, a base that widens towards you) with a gauge on the
/// screen, for a tool that watches and controls the hardware.
func drawGlyph(in rect: NSRect, style: Style) {
    let w = rect.width
    let ink = style.symbol
    let screenW = w * 0.60, screenH = w * 0.40
    let baseH = w * 0.075, gap = w * 0.012
    let totalH = screenH + gap + baseH
    let baseY = rect.midY - totalH / 2
    let screenY = baseY + baseH + gap

    // screen: white bezel, the tile's own gradient inside
    let screen = NSRect(x: rect.midX - screenW / 2, y: screenY, width: screenW, height: screenH)
    ink.setFill()
    NSBezierPath(roundedRect: screen, xRadius: w * 0.045, yRadius: w * 0.045).fill()
    let bezel = w * 0.035
    let inner = screen.insetBy(dx: bezel, dy: bezel)
    let innerPath = NSBezierPath(roundedRect: inner, xRadius: w * 0.018, yRadius: w * 0.018)
    NSGradient(colors: [style.top, style.bottom])!.draw(in: innerPath, angle: -90)

    // gauge on the screen: an arc, a needle and its hub
    let c = NSPoint(x: inner.midX, y: inner.minY + inner.height * 0.24)
    let radius = inner.height * 0.56
    let stroke = w * 0.028
    let arc = NSBezierPath()
    arc.appendArc(withCenter: c, radius: radius, startAngle: 15, endAngle: 165)
    arc.lineWidth = stroke
    arc.lineCapStyle = .round
    ink.setStroke()
    arc.stroke()
    let angle = 52.0 * Double.pi / 180
    let needle = NSBezierPath()
    needle.move(to: c)
    needle.line(to: NSPoint(x: c.x + radius * 0.78 * CGFloat(cos(angle)), y: c.y + radius * 0.78 * CGFloat(sin(angle))))
    needle.lineWidth = stroke
    needle.lineCapStyle = .round
    needle.stroke()
    let hub = w * 0.026
    ink.setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - hub, y: c.y - hub, width: 2 * hub, height: 2 * hub)).fill()

    // base: a trapezoid, wider at the front, with a small opening notch
    let topW = screenW * 1.10, bottomW = screenW * 1.30
    let base = NSBezierPath()
    base.move(to: NSPoint(x: rect.midX - bottomW / 2, y: baseY))
    base.line(to: NSPoint(x: rect.midX + bottomW / 2, y: baseY))
    base.line(to: NSPoint(x: rect.midX + topW / 2, y: baseY + baseH))
    base.line(to: NSPoint(x: rect.midX - topW / 2, y: baseY + baseH))
    base.close()
    base.lineJoinStyle = .round
    base.lineWidth = w * 0.02
    ink.setFill()
    ink.setStroke()
    base.fill()
    base.stroke()
    let notchW = w * 0.13, notchH = baseH * 0.38
    style.bottom.setFill()
    NSBezierPath(roundedRect: NSRect(x: rect.midX - notchW / 2, y: baseY + baseH - notchH,
                                     width: notchW, height: notchH),
                 xRadius: notchH / 2, yRadius: notchH / 2).fill()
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
for (name, px) in sizes { try write(render(px, neutral), "\(iconsetDir)/\(name).png") }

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
