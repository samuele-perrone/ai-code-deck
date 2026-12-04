// Draws the app icon at 1024 px: white on black. Run through scripts/make-icon.sh.
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rounded(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
}

// Black tile on the standard macOS icon grid (824 pt tile in a 1024 canvas).
let tile = rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
NSColor.black.setFill()
tile.fill()
ctx.restoreGState()

NSColor.white.setStroke()
NSColor.white.setFill()
let stroke: CGFloat = 34

// The deck: the top edges of two cards behind the front one.
for (inset, y) in [(CGFloat(150), CGFloat(742)), (CGFloat(90), CGFloat(682))] {
    let edge = NSBezierPath()
    edge.move(to: NSPoint(x: 232 + inset, y: y))
    edge.line(to: NSPoint(x: 792 - inset, y: y))
    edge.lineWidth = stroke
    edge.lineCapStyle = .round
    edge.stroke()
}

// Front card, outline only.
let card = rounded(NSRect(x: 232, y: 262, width: 560, height: 360), 64)
card.lineWidth = stroke
card.stroke()

// Prompt chevron and cursor.
let chevron = NSBezierPath()
chevron.move(to: NSPoint(x: 352, y: 512))
chevron.line(to: NSPoint(x: 436, y: 442))
chevron.line(to: NSPoint(x: 352, y: 372))
chevron.lineWidth = stroke
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.stroke()

let cursor = NSBezierPath()
cursor.move(to: NSPoint(x: 520, y: 372))
cursor.line(to: NSPoint(x: 660, y: 372))
cursor.lineWidth = stroke
cursor.lineCapStyle = .round
cursor.stroke()

NSGraphicsContext.current = nil
let out = CommandLine.arguments[1]
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
