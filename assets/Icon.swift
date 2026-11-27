import AppKit

let size = 1024
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
let plate = NSBezierPath(roundedRect: NSRect(x: 95, y: 95, width: 834, height: 834), xRadius: 190, yRadius: 190)
let gradient = NSGradient(starting: NSColor(srgbRed: 0.23, green: 0.38, blue: 0.95, alpha: 1),
                          ending: NSColor(srgbRed: 0.09, green: 0.13, blue: 0.35, alpha: 1))!
gradient.draw(in: plate, angle: -65)
func tab(_ x: CGFloat, _ y: CGFloat, _ opacity: CGFloat) {
    let rect = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 445, height: 300), xRadius: 56, yRadius: 56)
    NSColor(srgbRed: 0.84, green: 0.93, blue: 1, alpha: opacity).setFill()
    rect.fill()
}
tab(343, 480, 0.50)
tab(235, 290, 1)
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 378, y: 440))
arrow.line(to: NSPoint(x: 526, y: 440))
arrow.move(to: NSPoint(x: 443, y: 501))
arrow.line(to: NSPoint(x: 380, y: 440))
arrow.line(to: NSPoint(x: 443, y: 379))
arrow.lineWidth = 30
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
NSColor(srgbRed: 0.17, green: 0.29, blue: 0.70, alpha: 1).setStroke()
arrow.stroke()
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
