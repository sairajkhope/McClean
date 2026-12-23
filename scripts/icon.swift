import AppKit

let dir = URL(fileURLWithPath: "build/AppIcon.iconset")
for base in [16, 32, 128, 256, 512] {
  for factor in 1...2 {
    let px = base * factor
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let gc = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let bg = NSBezierPath(
      roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 190, yRadius: 190)
    ctx.setShadow(
      offset: .init(width: 0, height: -14), blur: 30,
      color: NSColor.black.withAlphaComponent(0.24).cgColor)
    NSColor.white.setFill()
    bg.fill()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    NSGradient(
      starting: NSColor(srgbRed: 0.12, green: 0.83, blue: 0.7, alpha: 1),
      ending: NSColor(srgbRed: 0, green: 0.42, blue: 0.49, alpha: 1))!.draw(in: bg, angle: -62)
    func shine(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
      ctx.saveGState()
      ctx.translateBy(x: x, y: y)
      ctx.move(to: .init(x: 0, y: r))
      for _ in 0..<4 {
        ctx.addCurve(
          to: .init(x: r, y: 0), control1: .init(x: r * 0.14, y: r * 0.23),
          control2: .init(x: r * 0.2, y: r * 0.16))
        ctx.rotate(by: -CGFloat.pi / 2)
      }
      ctx.closePath()
      ctx.setFillColor(NSColor.white.cgColor)
      ctx.fillPath()
      ctx.restoreGState()
    }
    shine(565, 439, 290)
    shine(334, 686, 135)
    shine(706, 765, 80)
    gc.flushGraphics()
    NSGraphicsContext.current = nil
    let f = "icon_\(base)x\(base)" + (factor == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: dir.appendingPathComponent(f))
  }
}
