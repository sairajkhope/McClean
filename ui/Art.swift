import SwiftUI

extension Color {
  init(_ hex: UInt32) {
    self.init(
      red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
  static let ink = Color(0x172e39)
  static let muted = Color(0x637580)
  static let sea = Color(0x007e75)
  static let divider = Color(0xe1e8ec)
}

struct Mark: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 10).fill(
        LinearGradient(
          colors: [Color(0x24c9ad), Color(0x007b80)], startPoint: .topLeading,
          endPoint: .bottomTrailing))
      Image(systemName: "sparkles").font(.system(size: 22, weight: .semibold)).foregroundStyle(
        .white)
    }.frame(width: 36, height: 36).shadow(color: Color.sea.opacity(0.16), radius: 4, y: 2)
  }
}

// Original vector landscape. Coordinates are in the banner’s design space.
struct Landscape: View {
  var body: some View {
    Canvas { ctx, size in
      let width = size.width
      ctx.scaleBy(x: width / 800, y: size.height / 226)
      func poly(_ points: [CGPoint], _ color: UInt32, opacity: Double = 1) {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        ctx.fill(path, with: .color(Color(color).opacity(opacity)))
      }
      func land(_ coords: [CGFloat], _ color: UInt32) {
        let pts = stride(from: 0, to: coords.count, by: 2).map {
          CGPoint(x: coords[$0], y: coords[$0 + 1])
        }
        poly(pts + [CGPoint(x: 800, y: 226), CGPoint(x: pts[0].x, y: 226)], color)
      }
      func line(_ x: CGFloat, _ y: CGFloat, _ len: CGFloat, _ color: UInt32, _ alpha: Double) {
        ctx.fill(
          Path(roundedRect: CGRect(x: x, y: y, width: len, height: 1.4), cornerRadius: 1),
          with: .color(Color(color).opacity(alpha)))
      }
      ctx.fill(
        Path(CGRect(x: 0, y: 0, width: 800, height: 226)),
        with: .linearGradient(
          Gradient(colors: [Color(0xb9eae8), Color(0xf6f9dd)]), startPoint: .zero,
          endPoint: CGPoint(x: 0, y: 165)))
      for (r, a) in [(45.0, 0.16), (34, 0.24), (25, 1)] {
        ctx.fill(
          Path(ellipseIn: CGRect(x: 599 - r, y: 72 - r, width: r * 2, height: r * 2)),
          with: .color(Color(0xfffcec).opacity(a)))
      }
      for (x, y, w) in [(391.0, 57.0, 85.0), (698, 34, 56), (512, 85, 62), (329, 89, 43)] {
        var p = Path()
        p.move(to: CGPoint(x: x, y: y))
        p.addCurve(
          to: CGPoint(x: x + w, y: y), control1: CGPoint(x: x + w * 0.38, y: y - 13),
          control2: CGPoint(x: x + w * 0.45, y: y - 4))
        ctx.fill(p, with: .color(.white.opacity(0.57)))
      }
      land(
        [
          246, 128, 316, 109, 374, 127, 436, 92, 461, 99, 519, 70, 567, 100, 597, 91, 649, 106, 702,
          69, 800, 90,
        ], 0xafdeda)
      land(
        [
          253, 149, 398, 122, 460, 86, 491, 99, 522, 117, 548, 110, 596, 131, 666, 102, 737, 108,
          800, 88,
        ], 0x80c8c6)
      poly(
        [
          .init(x: 404, y: 119), .init(x: 460, y: 86), .init(x: 492, y: 100), .init(x: 463, y: 94),
          .init(x: 450, y: 104), .init(x: 448, y: 99),
        ], 0xe2f6ee)
      land(
        [
          410, 164, 532, 136, 568, 118, 589, 111, 617, 90, 634, 91, 693, 44, 719, 68, 739, 76, 765,
          95, 800, 82,
        ], 0x5eafaf)
      land([556, 156, 624, 120, 675, 88, 693, 44, 719, 68, 738, 76, 765, 95, 800, 82], 0x408f99)
      poly(
        [
          .init(x: 634, y: 91), .init(x: 693, y: 44), .init(x: 719, y: 68), .init(x: 738, y: 76),
          .init(x: 713, y: 72), .init(x: 700, y: 61), .init(x: 709, y: 81), .init(x: 691, y: 62),
          .init(x: 673, y: 90), .init(x: 679, y: 67), .init(x: 664, y: 81), .init(x: 659, y: 78),
        ], 0xf1fbf3)
      land(
        [
          220, 152, 304, 118, 340, 123, 371, 109, 384, 110, 409, 124, 465, 134, 504, 149, 564, 160,
          804, 188,
        ], 0x459f9b)
      land(
        [412, 176, 539, 158, 582, 143, 619, 135, 647, 124, 687, 117, 750, 83, 800, 71], 0x207e80)
      land([230, 160, 800, 160], 0x82cfc5)
      for i in 0..<49 {
        line(
          CGFloat((i * 53) % 361 + 393), CGFloat(162 + (i * 17) % 64), CGFloat(7 + (i * 41) % 52),
          i % 3 == 0 ? 0x409b9b : 0xeaffec, 0.52)
      }
      func fir(_ x: CGFloat, _ y: CGFloat, _ h: CGFloat, _ c: UInt32) {
        let w = h * 0.197
        ctx.fill(
          Path(CGRect(x: x - w * 0.065, y: y - h * 0.5, width: w * 0.13, height: h * 0.5)),
          with: .color(Color(c)))
        for j in 0..<5 {
          let k = CGFloat(j)
          let dy = y - h + h * k * 0.135
          let dx = w * (0.39 + k * 0.15)
          poly(
            [
              .init(x: x, y: dy), .init(x: x + dx, y: dy + h * 0.34), .init(x: x, y: dy + h * 0.30),
              .init(x: x - dx, y: dy + h * 0.34),
            ], c)
        }
      }
      for i in 0..<79 {
        let x = CGFloat(i * 3 + 565)
        fir(
          x, 163 - (x - 565) * 0.11, CGFloat(6 + i % 7) + CGFloat((i * 13) % 18) * (x - 565) / 129,
          0x12696c)
      }
      poly(
        [
          .init(x: 535, y: 164), .init(x: 602, y: 152), .init(x: 727, y: 135),
          .init(x: 800, y: 120), .init(x: 800, y: 166),
        ], 0x12696c)
      poly([.init(x: 526, y: 164), .init(x: 800, y: 138), .init(x: 800, y: 168)], 0x12696c)
      for i in 0..<58 {
        let x = CGFloat(280 + i * 4)
        fir(x, 143 + (x - 280) * 0.16, CGFloat(5 + (i * 23) % 25), 0x208787)
      }
      poly([.init(x: 274, y: 136), .init(x: 524, y: 180), .init(x: 274, y: 189)], 0x208787)
      land([532, 227, 613, 208, 658, 202, 700, 185, 753, 179, 800, 155], 0x08545a)
      for i in 0..<32 {
        let x = CGFloat(617 + i * 6)
        fir(x, 215 - (x - 617) * 0.25, CGFloat(16 + (i * 19) % 47) * (x - 574) / 148, 0x08545a)
      }
      for (x, y, h) in [
        (740.0, 194.0, 122.0), (779, 187, 144), (705, 202, 82), (666, 218, 59), (798, 183, 95),
      ] { fir(x, y, h, 0x063f49) }
      land([600, 226, 693, 205, 800, 168], 0x063f49)
      land([256, 147, 340, 166, 378, 190, 413, 207, 470, 226, 800, 227], 0x117473)
      for i in 0..<22 {
        let x = CGFloat(304 + i * 6)
        fir(x, 168 + (x - 304) * 0.51, CGFloat(20 + (i * 37) % 46), 0x117473)
      }
      for (x, y, s) in [(528.0, 46.0, 1.0), (554, 37, 0.72), (562, 55, 0.54)] {
        var p = Path()
        p.move(to: CGPoint(x: x - 9 * s, y: y - 3 * s))
        p.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - 4 * s, y: y - 3 * s))
        p.addQuadCurve(
          to: CGPoint(x: x + 8 * s, y: y - 5 * s), control: CGPoint(x: x + 2 * s, y: y - 5 * s))
        ctx.stroke(p, with: .color(Color(0x347d80)), lineWidth: 1.6 * s)
      }
      ctx.fill(
        Path(CGRect(x: 0, y: 0, width: 800, height: 226)),
        with: .linearGradient(
          Gradient(stops: [
            .init(color: Color(0xe4f8f3), location: 0),
            .init(color: Color(0xe4f8f3), location: 0.3),
            .init(color: Color(0xe4f8f3).opacity(0.86), location: 0.4),
            .init(color: .clear, location: 0.63),
          ]), startPoint: .zero, endPoint: CGPoint(x: 800, y: 0)))
    }
  }
}
