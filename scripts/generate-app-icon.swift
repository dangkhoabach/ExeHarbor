// Renders the app icon set from code: on the dark rounded square the
// author's other apps' icons share, a window whose lower edge is the hull
// of a boat, afloat on a wave: a Windows program come into harbour. One
// lime gradient, so the project needs no design tool to produce
// ExeHarborApp/Resources/Assets.xcassets/AppIcon.appiconset.
//
// Run once (or whenever the look changes):
//   swift scripts/generate-app-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.first!).deletingLastPathComponent().deletingLastPathComponent()
let iconset = root.appendingPathComponent("ExeHarborApp/Resources/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// The point `radius` away from `center` at `degrees`, counterclockwise from the right.
func point(_ center: NSPoint, _ radius: CGFloat, _ degrees: CGFloat) -> NSPoint {
    let angle = degrees * .pi / 180
    return NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
}

func line(from: NSPoint, to: NSPoint, width: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    path.lineWidth = width
    path.lineCapStyle = .round
    path.move(to: from)
    path.line(to: to)
    return path
}

/// Drawn on a 1024-point canvas; every size is scaled down from it.
func drawIcon() {
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    color(0x121214).setFill()
    NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185).fill()

    // The window and its hull, one outline: rounded top corners, sides down
    // to the deck, the hull flaring out and back in under it.
    let ship = NSBezierPath()
    ship.lineWidth = 44
    ship.lineJoinStyle = .round
    ship.lineCapStyle = .round
    ship.move(to: NSPoint(x: 300, y: 470))
    ship.line(to: NSPoint(x: 300, y: 712))
    ship.appendArc(withCenter: NSPoint(x: 352, y: 712), radius: 52, startAngle: 180, endAngle: 90, clockwise: true)
    ship.line(to: NSPoint(x: 672, y: 764))
    ship.appendArc(withCenter: NSPoint(x: 672, y: 712), radius: 52, startAngle: 90, endAngle: 0, clockwise: true)
    ship.line(to: NSPoint(x: 724, y: 470))
    ship.line(to: NSPoint(x: 808, y: 470))
    ship.line(to: NSPoint(x: 712, y: 362))
    ship.line(to: NSPoint(x: 312, y: 362))
    ship.line(to: NSPoint(x: 216, y: 470))
    ship.close()

    // The title bar and its three buttons.
    let titleBar = line(from: NSPoint(x: 300, y: 650), to: NSPoint(x: 724, y: 650), width: 36)
    let buttons = NSBezierPath()
    for x in [362, 418, 474] as [CGFloat] {
        buttons.append(NSBezierPath(ovalIn: NSRect(x: x - 19, y: 688, width: 38, height: 38)))
    }

    // The water under the hull.
    let wave = NSBezierPath()
    wave.lineWidth = 36
    wave.lineCapStyle = .round
    wave.move(to: NSPoint(x: 196, y: 262))
    for i in 0..<4 {
        let x = 196 + CGFloat(i) * 158
        wave.curve(to: NSPoint(x: x + 158, y: 262), controlPoint1: NSPoint(x: x + 52, y: 304), controlPoint2: NSPoint(x: x + 106, y: 220))
    }

    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext.current!.cgContext
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    NSColor.white.setStroke()
    NSColor.white.setFill()
    ship.stroke()
    titleBar.stroke()
    buttons.fill()
    wave.stroke()
    NSGraphicsContext.current!.compositingOperation = .sourceIn
    NSGradient(colors: [color(0xD9F99D), color(0x84CC16)])!.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024), angle: -90)
    context.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
}

var entries: [[String: String]] = []
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    context.imageInterpolation = .high
    NSGraphicsContext.current = context
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.concat()
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    entries.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
}
let contents: [String: Any] = ["images": entries, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: iconset.appendingPathComponent("Contents.json"))
print("Wrote \(entries.count) icons to \(iconset.path)")
