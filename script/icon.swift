import AppKit

// A stack of two index cards and a waveform, drawn at each target resolution.
let target = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = points * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / 100, y: CGFloat(pixels) / 100)
    let box = NSBezierPath(
      roundedRect: NSRect(x: 6, y: 6, width: 88, height: 88), xRadius: 21, yRadius: 21)
    NSGradient(
      starting: NSColor(srgbRed: 0.14, green: 0.56, blue: 0.96, alpha: 1),
      ending: NSColor(srgbRed: 0.21, green: 0.13, blue: 0.72, alpha: 1))!.draw(in: box, angle: -65)
    NSColor.white.withAlphaComponent(0.6).setFill()
    NSBezierPath(roundedRect: NSRect(x: 29, y: 24, width: 42, height: 53), xRadius: 7, yRadius: 7)
      .fill()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: 21, y: 29, width: 58, height: 41), xRadius: 8, yRadius: 8)
      .fill()
    NSColor(srgbRed: 0.18, green: 0.31, blue: 0.86, alpha: 1).setFill()
    for (index, h) in [9, 19, 29, 15, 22, 12].enumerated() {
      let rect = NSRect(
        x: CGFloat(30 + index * 7), y: 50 - CGFloat(h) / 2, width: 5, height: CGFloat(h))
      NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5).fill()
    }
    let name = "icon_\(points)x\(points)\(scale == 1 ? "" : "@2x").png"
    try rep.representation(using: .png, properties: [:])!.write(
      to: target.appendingPathComponent(name))
  }
}
