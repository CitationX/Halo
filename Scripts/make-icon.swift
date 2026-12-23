// Draws the Halo app icon: a glowing ring around a small top-down truck on a dark background.
// Usage: swift Scripts/make-icon.swift <output.png> [--full-bleed]
//   --full-bleed fills the whole square (iOS masks the corners itself);
//   otherwise the artwork sits on the macOS rounded-square grid with padding and a shadow.
import AppKit

let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "AppIcon.png"
let fullBleed = args.contains("--full-bleed")
let size: CGFloat = 1024

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

let inset: CGFloat = fullBleed ? 0 : 100
let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let shape = fullBleed ? NSBezierPath(rect: rect) : NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

// Background
NSGraphicsContext.saveGraphicsState()
if !fullBleed {
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
}
NSGradient(colors: [NSColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1),
                    NSColor(red: 0.02, green: 0.03, blue: 0.05, alpha: 1)])!
    .draw(in: shape, angle: -90)
NSGraphicsContext.restoreGraphicsState()

shape.addClip()
let c = CGPoint(x: size / 2, y: size / 2)
let amber = NSColor(red: 1.0, green: 0.74, blue: 0.22, alpha: 1)

// Soft glow behind the ring
let glow = NSGradient(colors: [amber.withAlphaComponent(0.35), amber.withAlphaComponent(0.0)])!
glow.draw(fromCenter: c, radius: 170, toCenter: c, radius: rect.width * 0.48, options: [])

// The halo ring
let ringRadius = rect.width * 0.33
ctx.setShadow(offset: .zero, blur: 40, color: amber.withAlphaComponent(0.9).cgColor)
let ring = NSBezierPath(ovalIn: NSRect(x: c.x - ringRadius, y: c.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2))
ring.lineWidth = rect.width * 0.065
amber.setStroke()
ring.stroke()
ctx.setShadow(offset: .zero, blur: 0, color: nil)

// Top-down truck in the middle, front pointing up
let tw = rect.width * 0.17, th = rect.width * 0.34
let truckRect = NSRect(x: c.x - tw / 2, y: c.y - th / 2, width: tw, height: th)
let body = NSBezierPath(roundedRect: truckRect, xRadius: tw * 0.3, yRadius: tw * 0.3)
NSColor(white: 0.93, alpha: 1).setFill()
body.fill()
NSColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1).setFill()
// windshield (near the top = front) and rear window
NSBezierPath(roundedRect: NSRect(x: truckRect.minX + tw * 0.16, y: truckRect.maxY - th * 0.36, width: tw * 0.68, height: th * 0.14),
             xRadius: 10, yRadius: 10).fill()
NSBezierPath(roundedRect: NSRect(x: truckRect.minX + tw * 0.2, y: truckRect.minY + th * 0.30, width: tw * 0.6, height: th * 0.07),
             xRadius: 8, yRadius: 8).fill()

NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
