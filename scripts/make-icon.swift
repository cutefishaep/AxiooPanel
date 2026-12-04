// Renders the Axioo Panel app icon (1024x1024 PNG) with CoreGraphics.
// Usage: swift make-icon.swift <output.png>
import AppKit

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Rounded square background with gradient
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2)
let path = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.addPath(path)
ctx.clip()
let colors = [NSColor(red: 0.95, green: 0.33, blue: 0.13, alpha: 1).cgColor,
              NSColor(red: 0.78, green: 0.10, blue: 0.20, alpha: 1).cgColor] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY),
                       end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
ctx.resetClip()

// Gauge arc
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
ctx.setLineWidth(56)
ctx.setLineCap(.round)
let center = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2 - 40)
ctx.addArc(center: center, radius: 250, startAngle: .pi * 0.15, endAngle: .pi * 0.85, clockwise: false)
ctx.strokePath()

// Needle
ctx.setLineWidth(40)
ctx.move(to: center)
ctx.addLine(to: CGPoint(x: center.x + 150, y: center.y + 170))
ctx.strokePath()
ctx.setFillColor(NSColor.white.cgColor)
ctx.fillEllipse(in: CGRect(x: center.x - 50, y: center.y - 50, width: 100, height: 100))

// Letter A
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 210, weight: .heavy),
    .foregroundColor: NSColor.white
]
let text = NSAttributedString(string: "AXIOO", attributes: [
    .font: NSFont.systemFont(ofSize: 120, weight: .heavy),
    .foregroundColor: NSColor.white.withAlphaComponent(0.95),
    .kern: 6
])
_ = attrs
let textSize = text.size()
text.draw(at: CGPoint(x: (CGFloat(size) - textSize.width) / 2, y: 190))

NSGraphicsContext.restoreGraphicsState()
let data = rep.representation(using: .png, properties: [:])!
try! data.write(to: URL(fileURLWithPath: output))
print("Wrote \(output)")
