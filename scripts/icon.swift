import AppKit

@main
struct IconRenderer {
  static func main() throws {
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
        let tile = NSBezierPath(
          roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 190, yRadius: 190)
        ctx.setShadow(
          offset: .init(width: 0, height: -12), blur: 24,
          color: NSColor(srgbRed: 0.15, green: 0.16, blue: 0.12, alpha: 0.2).cgColor)
        NSColor(
          srgbRed: Double(Brand.citron >> 16) / 255,
          green: Double(Brand.citron >> 8 & 255) / 255,
          blue: Double(Brand.citron & 255) / 255, alpha: 1).setFill()
        tile.fill()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        NSColor.white.withAlphaComponent(0.24).setStroke()
        tile.lineWidth = 2
        tile.stroke()
        // Core Graphics is bottom-up here; the shared brand geometry is top-down.
        ctx.translateBy(x: 0, y: 1024)
        ctx.scaleBy(x: 1, y: -1)
        ctx.addPath(Brand.bolt(in: CGRect(x: 198, y: 183, width: 628, height: 658)))
        ctx.setFillColor(
          NSColor(
            srgbRed: Double(Brand.graphite >> 16) / 255,
            green: Double(Brand.graphite >> 8 & 255) / 255,
            blue: Double(Brand.graphite & 255) / 255, alpha: 1).cgColor)
        ctx.fillPath()
        gc.flushGraphics()
        NSGraphicsContext.current = nil
        let file = "icon_\(base)x\(base)" + (factor == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(
          to: dir.appendingPathComponent(file))
      }
    }
  }
}
