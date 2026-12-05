// Draws the app icon at 1024 px: an orange tile (the colour of a tab's busy
// dot) with a small white prompt in the bottom-left corner. Run through
// scripts/make-icon.sh. With "ios" after the output path it draws the iPhone
// version: the same tile filling the whole square, which iOS rounds itself.
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let ios = CommandLine.arguments.dropFirst(2).first == "ios"
if ios {
    // Map the Mac tile (100...924) onto the whole canvas.
    ctx.scaleBy(x: 1024 / 824, y: 1024 / 824)
    ctx.translateBy(x: -100, y: -100)
}

// Orange tile on the standard macOS icon grid (824 pt tile in a 1024 canvas):
// a vertical gradient from a bright orange at the top to a deeper one at the
// bottom, with a soft glow along the top edge and a drop shadow beneath.
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(deviceRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}
let tileRect = NSRect(x: 100, y: 100, width: 824, height: 824)
let tile = ios ? NSBezierPath(rect: tileRect) : NSBezierPath(roundedRect: tileRect, xRadius: 186, yRadius: 186)
ctx.saveGState()
if !ios {
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: NSColor.black.withAlphaComponent(0.35).cgColor)
}
rgb(255, 149, 0).setFill()
tile.fill()
ctx.restoreGState()

ctx.saveGState()
tile.addClip()
// Bottom to top: deep orange, the system orange of the busy dot, light orange.
NSGradient(colors: [rgb(232, 104, 0), rgb(255, 150, 0), rgb(255, 178, 56)],
           atLocations: [0, 0.55, 1], colorSpace: .deviceRGB)!
    .draw(in: tileRect, angle: 90)
// Glow from the top edge, like light falling on the tile.
NSGradient(colors: [rgb(255, 236, 200, 0.30), rgb(255, 236, 200, 0)])!
    .draw(fromCenter: NSPoint(x: 512, y: 1010), radius: 0,
          toCenter: NSPoint(x: 512, y: 1010), radius: 640, options: [])
ctx.restoreGState()

// A thin light rim keeps the edge crisp on dark backgrounds.
if !ios {
    rgb(255, 225, 180, 0.30).setStroke()
    tile.lineWidth = 3
    tile.stroke()
}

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
