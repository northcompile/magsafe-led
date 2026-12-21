// Draws the app icon: a MagSafe connector with its LED lit green.
// Usage: swift app/make-icon.swift <output.iconset>, then iconutil -c icns
import AppKit

let folder = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

func gray(_ white: CGFloat, _ alpha: CGFloat = 1) -> NSColor { NSColor(srgbRed: white, green: white, blue: white, alpha: alpha) }
func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius) }

func withShadow(_ color: NSColor, blur: CGFloat, y: CGFloat, scale: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color
    // Shadows ignore the drawing scale, so scale them by hand.
    shadow.shadowBlurRadius = blur * scale
    shadow.shadowOffset = NSSize(width: 0, height: y * scale)
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

func hex(_ value: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: alpha)
}

/// Draws on a 1024 x 1024 canvas; the tile follows Apple's 824-point icon grid.
/// Same flat look as the connector in docs/how-it-works.png.
func drawIcon(scale: CGFloat) {
    let tile = rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 186)
    withShadow(gray(0, 0.3), blur: 20, y: -10, scale: scale) { hex(0x181B20).setFill(); tile.fill() }
    NSGradient(starting: hex(0x14171B), ending: hex(0x22262D))!.draw(in: tile, angle: 90)

    NSGraphicsContext.saveGraphicsState()
    tile.addClip()

    // Cable, running off the bottom of the tile.
    hex(0xC9CED4).setFill()
    NSRect(x: 482, y: 60, width: 60, height: 330).fill()

    // Connector: a dark contact strip on top of a silver body.
    let body = rounded(NSRect(x: 207, y: 372, width: 610, height: 354), 76)
    NSGradient(colors: [hex(0x8D949C), hex(0xC3C8CE), hex(0xF1F3F5)])!.draw(in: body, angle: 90)
    hex(0x5B626B).setFill()
    rounded(NSRect(x: 294, y: 720, width: 436, height: 52), 17).fill()

    // LED with its glow, larger in small icons so that it stays visible.
    let center = NSPoint(x: 512, y: 549)
    let radius: CGFloat = scale < 0.1 ? 78 : 46
    body.addClip()
    NSGradient(colors: [hex(0x1FCB5C, 0.95), hex(0x1FCB5C, 0.6), hex(0x1FCB5C, 0.18), hex(0x1FCB5C, 0)], atLocations: [0, 0.3, 0.65, 1],
               colorSpace: .sRGB)!
        .draw(fromCenter: center, radius: 0, toCenter: center, radius: radius * 3.6, options: [])
    hex(0x12C250).setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
    NSGraphicsContext.restoreGraphicsState()
}

for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let pixels = points * factor
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let scale = CGFloat(pixels) / 1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
        drawIcon(scale: scale)
        let name = "icon_\(points)x\(points)\(factor == 2 ? "@2x" : "").png"
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)"))
    }
}
