// Draws the app icon at 1024 px: a white tile with a small black prompt in
// the bottom-left corner. Run through scripts/make-icon.sh.
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// White tile on the standard macOS icon grid (824 pt tile in a 1024 canvas).
// The shadow and hairline keep its edge visible on a light background.
let tileRect = NSRect(x: 100, y: 100, width: 824, height: 824)
let tile = NSBezierPath(roundedRect: tileRect, xRadius: 186, yRadius: 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: NSColor.black.withAlphaComponent(0.28).cgColor)
NSColor.white.setFill()
tile.fill()
ctx.restoreGState()
NSColor.black.withAlphaComponent(0.08).setStroke()
tile.lineWidth = 2
tile.stroke()

// Prompt: chevron and cursor, bottom-left.
NSColor.black.setStroke()
let stroke: CGFloat = 40
let chevron = NSBezierPath()
chevron.move(to: NSPoint(x: 236, y: 400))
chevron.line(to: NSPoint(x: 326, y: 325))
chevron.line(to: NSPoint(x: 236, y: 250))
chevron.lineWidth = stroke
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.stroke()

let cursor = NSBezierPath()
cursor.move(to: NSPoint(x: 400, y: 250))
cursor.line(to: NSPoint(x: 530, y: 250))
cursor.lineWidth = stroke
cursor.lineCapStyle = .round
cursor.stroke()

NSGraphicsContext.current = nil
let out = CommandLine.arguments[1]
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
