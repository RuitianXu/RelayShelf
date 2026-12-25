import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("usage: make_icon <output.iconset>\n", stderr)
    exit(2)
}

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

func color(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
    let red = CGFloat((hex >> 16) & 0xFF) / 255
    let green = CGFloat((hex >> 8) & 0xFF) / 255
    let blue = CGFloat(hex & 0xFF) / 255
    return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

func withShadow(
    blur: CGFloat,
    offset: CGSize,
    alpha: CGFloat,
    draw: () -> Void
) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: offset.width, height: offset.height)
    shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

func roundedPath(_ rect: CGRect, radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func drawCard(
    size: CGFloat,
    center: CGPoint,
    cardSize: CGSize,
    angle: CGFloat,
    colors: [NSColor],
    lineColor: NSColor
) {
    NSGraphicsContext.saveGraphicsState()
    let transform = NSAffineTransform()
    transform.translateX(by: center.x, yBy: center.y)
    transform.rotate(byDegrees: angle)
    transform.translateX(by: -center.x, yBy: -center.y)
    transform.concat()

    let rect = CGRect(
        x: center.x - cardSize.width / 2,
        y: center.y - cardSize.height / 2,
        width: cardSize.width,
        height: cardSize.height
    )
    let path = roundedPath(rect, radius: cardSize.width * 0.17)
    withShadow(blur: size * 0.03, offset: CGSize(width: 0, height: -size * 0.012), alpha: 0.24) {
        NSGradient(colors: colors)?.draw(in: path, angle: 90)
    }
    NSColor.white.withAlphaComponent(0.34).setStroke()
    path.lineWidth = max(1, size * 0.006)
    path.stroke()

    // A couple of quiet marks make the cards read as documents rather than
    // abstract rectangles, even at 32 px.
    let barWidth = cardSize.width * 0.54
    let barHeight = cardSize.height * 0.052
    let barX = rect.minX + cardSize.width * 0.23
    let topBar = NSBezierPath(
        roundedRect: CGRect(
            x: barX,
            y: rect.maxY - cardSize.height * 0.26,
            width: barWidth,
            height: barHeight
        ),
        xRadius: barHeight / 2,
        yRadius: barHeight / 2
    )
    lineColor.withAlphaComponent(0.78).setFill()
    topBar.fill()

    let secondBar = NSBezierPath(
        roundedRect: CGRect(
            x: barX,
            y: rect.maxY - cardSize.height * 0.40,
            width: barWidth * 0.62,
            height: barHeight
        ),
        xRadius: barHeight / 2,
        yRadius: barHeight / 2
    )
    lineColor.withAlphaComponent(0.42).setFill()
    secondBar.fill()
    NSGraphicsContext.restoreGraphicsState()
}

func drawIcon(size: CGFloat) {
    let inset = size * 0.06
    let backgroundRect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let background = roundedPath(backgroundRect, radius: size * 0.225)

    withShadow(blur: size * 0.04, offset: CGSize(width: 0, height: -size * 0.014), alpha: 0.34) {
        NSGradient(colors: [color(0x0A1B34), color(0x0B4E78), color(0x119C9B)])?
            .draw(in: background, angle: -52)
    }

    NSGraphicsContext.saveGraphicsState()
    background.addClip()
    NSGradient(
        starting: NSColor.white.withAlphaComponent(0.18),
        ending: NSColor.white.withAlphaComponent(0)
    )?.draw(
        fromCenter: CGPoint(x: size * 0.27, y: size * 0.84),
        radius: 0,
        toCenter: CGPoint(x: size * 0.27, y: size * 0.84),
        radius: size * 0.58,
        options: []
    )
    NSGradient(
        starting: color(0x33E4D2, alpha: 0.22),
        ending: color(0x33E4D2, alpha: 0)
    )?.draw(
        fromCenter: CGPoint(x: size * 0.88, y: size * 0.12),
        radius: 0,
        toCenter: CGPoint(x: size * 0.88, y: size * 0.12),
        radius: size * 0.55,
        options: []
    )
    NSGraphicsContext.restoreGraphicsState()

    NSColor.white.withAlphaComponent(0.2).setStroke()
    background.lineWidth = max(1, size * 0.007)
    background.stroke()

    let darkInk = color(0x134261)
    drawCard(
        size: size,
        center: CGPoint(x: size * 0.355, y: size * 0.515),
        cardSize: CGSize(width: size * 0.17, height: size * 0.255),
        angle: -11,
        colors: [color(0xB9FFF4), color(0x41C7D5)],
        lineColor: darkInk
    )
    drawCard(
        size: size,
        center: CGPoint(x: size * 0.645, y: size * 0.515),
        cardSize: CGSize(width: size * 0.17, height: size * 0.24),
        angle: 10,
        colors: [color(0xFFEAB5), color(0xF3AE57)],
        lineColor: color(0x5A390D)
    )
    drawCard(
        size: size,
        center: CGPoint(x: size * 0.5, y: size * 0.56),
        cardSize: CGSize(width: size * 0.195, height: size * 0.33),
        angle: 0,
        colors: [color(0xFFFFFF), color(0xBBDCF1)],
        lineColor: darkInk
    )

    // Tray rim and dark interior. The cards rise out of it; drawing the tray
    // after the cards naturally hides their lower edges.
    let trayRect = CGRect(x: size * 0.205, y: size * 0.17, width: size * 0.59, height: size * 0.285)
    let tray = roundedPath(trayRect, radius: size * 0.08)
    withShadow(blur: size * 0.035, offset: CGSize(width: 0, height: -size * 0.014), alpha: 0.3) {
        NSGradient(colors: [color(0xF7FDFF), color(0xA6CADF)])?.draw(in: tray, angle: 90)
    }
    NSColor.white.withAlphaComponent(0.55).setStroke()
    tray.lineWidth = max(1, size * 0.007)
    tray.stroke()

    let interior = roundedPath(
        CGRect(x: size * 0.25, y: size * 0.242, width: size * 0.50, height: size * 0.16),
        radius: size * 0.047
    )
    NSGradient(colors: [color(0x031529), color(0x0A3450)])?.draw(in: interior, angle: 90)
    NSColor.black.withAlphaComponent(0.32).setStroke()
    interior.lineWidth = max(1, size * 0.006)
    interior.stroke()

    let lipHighlight = NSBezierPath()
    lipHighlight.move(to: CGPoint(x: size * 0.265, y: size * 0.228))
    lipHighlight.line(to: CGPoint(x: size * 0.735, y: size * 0.228))
    lipHighlight.lineCapStyle = .round
    lipHighlight.lineWidth = max(1, size * 0.009)
    NSColor.white.withAlphaComponent(0.7).setStroke()
    lipHighlight.stroke()

    let indicator = NSBezierPath(
        ovalIn: CGRect(x: size * 0.475, y: size * 0.188, width: size * 0.05, height: size * 0.023)
    )
    color(0x86F7DB).setFill()
    indicator.fill()
}

func render(pixels: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        return nil
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.setShouldAntialias(true)
    drawIcon(size: CGFloat(pixels))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

let outputs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, pixels) in outputs {
    guard let png = render(pixels: pixels) else {
        fputs("failed to render \(name)\n", stderr)
        exit(1)
    }
    try png.write(to: outputDirectory.appendingPathComponent(name))
}
print("Wrote \(outputs.count) icon images to \(outputDirectory.path)")
