// Draws the app icon at 1024 px: a navy tile with a small white prompt in
// the bottom-left corner. Run through scripts/make-icon.sh.
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Navy tile on the standard macOS icon grid (824 pt tile in a 1024 canvas):
// a vertical gradient from a brighter navy at the top to a deep one at the
// bottom, with a soft glow along the top edge and a drop shadow beneath.
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(deviceRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}
let tileRect = NSRect(x: 100, y: 100, width: 824, height: 824)
let tile = NSBezierPath(roundedRect: tileRect, xRadius: 186, yRadius: 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: NSColor.black.withAlphaComponent(0.35).cgColor)
rgb(14, 30, 66).setFill()
tile.fill()
ctx.restoreGState()

ctx.saveGState()
tile.addClip()
NSGradient(colors: [rgb(8, 20, 48), rgb(18, 40, 86), rgb(36, 66, 128)],
           atLocations: [0, 0.55, 1], colorSpace: .deviceRGB)!
    .draw(in: tileRect, angle: 90)
// Glow from the top edge, like light falling on the tile.
NSGradient(colors: [rgb(120, 160, 230, 0.28), rgb(120, 160, 230, 0)])!
    .draw(fromCenter: NSPoint(x: 512, y: 1010), radius: 0,
          toCenter: NSPoint(x: 512, y: 1010), radius: 640, options: [])
ctx.restoreGState()

// A thin light rim keeps the edge crisp on dark backgrounds.
rgb(170, 195, 240, 0.22).setStroke()
tile.lineWidth = 3
tile.stroke()

// Prompt: chevron and cursor, bottom-left.
NSColor.white.setStroke()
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
