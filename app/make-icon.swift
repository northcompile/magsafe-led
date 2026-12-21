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

/// Draws on a 1024 x 1024 canvas; the tile follows Apple's 824-point icon grid.
func drawIcon(scale: CGFloat) {
    let tile = rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 186)
    withShadow(gray(0, 0.3), blur: 20, y: -10, scale: scale) { gray(0.12).setFill(); tile.fill() }
    NSGradient(starting: gray(0.10), ending: gray(0.27))!.draw(in: tile, angle: 90)

    NSGraphicsContext.saveGraphicsState()
    tile.addClip()

    // Cable, running off the bottom of the tile.
    let cable = NSRect(x: 467, y: 60, width: 90, height: 360)
    NSGradient(colors: [gray(0.62), gray(0.93), gray(0.62)])!.draw(in: cable, angle: 0)
    let collar = rounded(NSRect(x: 437, y: 330, width: 150, height: 110), 30)
    NSGradient(colors: [gray(0.55), gray(0.85), gray(0.55)])!.draw(in: collar, angle: 0)

    // Connector.
    let body = rounded(NSRect(x: 212, y: 400, width: 600, height: 290), 100)
    withShadow(gray(0, 0.55), blur: 40, y: -16, scale: scale) { gray(0.8).setFill(); body.fill() }
    NSGradient(starting: gray(0.74), ending: gray(0.98))!.draw(in: body, angle: 90)

    // LED with its glow.
    let center = NSPoint(x: 512, y: 545)
    let green = NSColor(srgbRed: 0.16, green: 0.86, blue: 0.33, alpha: 1)
    body.addClip()
    NSGradient(starting: green.withAlphaComponent(0.75), ending: green.withAlphaComponent(0))!
        .draw(fromCenter: center, radius: 40, toCenter: center, radius: 170, options: [])
    let led = NSBezierPath(ovalIn: NSRect(x: center.x - 68, y: center.y - 68, width: 136, height: 136))
    NSGradient(starting: NSColor(srgbRed: 0.05, green: 0.72, blue: 0.24, alpha: 1),
               ending: NSColor(srgbRed: 0.36, green: 0.96, blue: 0.48, alpha: 1))!.draw(in: led, angle: 90)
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
