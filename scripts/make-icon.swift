// Draws the ClaudeDeck app icon at 1024 px. Run through scripts/make-icon.sh.
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}
func rounded(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
}

// Background tile, on the standard macOS icon grid (824 pt tile in a 1024 canvas).
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = rounded(tile, 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
rgb(0xD9673C).setFill()
tilePath.fill()
ctx.restoreGState()
NSGradient(colors: [rgb(0xF2996B), rgb(0xD0562E)])!.draw(in: tilePath, angle: -90)

// Soft highlight along the top edge.
ctx.saveGState()
tilePath.addClip()
NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: 100, y: 620, width: 824, height: 304), angle: -90)
ctx.restoreGState()

// The deck: two cards peeking out behind the front terminal card.
rgb(0x2A2A33, 0.45).setFill()
rounded(NSRect(x: 292, y: 610, width: 440, height: 160), 44).fill()
rgb(0x2A2A33, 0.75).setFill()
rounded(NSRect(x: 244, y: 560, width: 536, height: 180), 48).fill()

let card = NSRect(x: 196, y: 262, width: 632, height: 420)
let cardPath = rounded(card, 56)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: NSColor.black.withAlphaComponent(0.4).cgColor)
rgb(0x1B1B22).setFill()
cardPath.fill()
ctx.restoreGState()
NSGradient(colors: [rgb(0x2A2A34), rgb(0x17171D)])!.draw(in: cardPath, angle: -90)

// Window dots.
for (i, alpha) in [0.55, 0.4, 0.28].enumerated() {
    NSColor.white.withAlphaComponent(alpha).setFill()
    NSBezierPath(ovalIn: NSRect(x: 240 + CGFloat(i) * 46, y: 612, width: 26, height: 26)).fill()
}

// Prompt chevron and cursor.
let chevron = NSBezierPath()
chevron.move(to: NSPoint(x: 300, y: 530))
chevron.line(to: NSPoint(x: 408, y: 440))
chevron.line(to: NSPoint(x: 300, y: 350))
chevron.lineWidth = 46
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
rgb(0xF6EEE4).setStroke()
chevron.stroke()

rgb(0xF2996B).setFill()
rounded(NSRect(x: 476, y: 332, width: 190, height: 46), 23).fill()

NSGraphicsContext.current = nil
let out = CommandLine.arguments[1]
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
