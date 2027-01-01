import SwiftUI

extension Color {
  init(_ hex: UInt32) {
    self.init(
      red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
  static let ink = Color(Brand.graphite)
  static let muted = Color(0x686d60)
  static let sea = Color(0x596326) // Readable accent for links and small text.
  static let citron = Color(Brand.citron)
  static let paper = Color(Brand.porcelain)
  static let surface = Color(0xffffff)
  static let wash = Color(0xeff1e8)
  static let selected = Color(0xf0f4d9)
  static let divider = Color(0xe3e6da)
}

struct LightningBolt: Shape {
  func path(in rect: CGRect) -> Path { Path(Brand.bolt(in: rect)) }
}

extension Brand {
  static let menuBarImage: NSImage = {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.addPath(bolt(in: rect))
      context.setFillColor(NSColor.black.cgColor)
      context.fillPath()
      return true
    }
    image.isTemplate = true
    return image
  }()
}

struct Mark: View {
  var side: CGFloat = 38
  var body: some View {
    LightningBolt().fill(Color.ink).padding(side * 0.15)
      .frame(width: side, height: side)
      .background(Color.citron, in: RoundedRectangle(cornerRadius: side * 0.29))
      .accessibilityLabel(Brand.name)
  }
}

struct Wordmark: View {
  var body: some View {
    HStack(spacing: 10) {
      Mark()
      VStack(alignment: .leading, spacing: 0) {
        Text("LIGHTNING").font(.system(size: 9, weight: .bold)).tracking(2.3)
        Text("McClean").font(.system(size: 23, weight: .semibold)).tracking(-1)
      }.foregroundStyle(Color.ink)
    }.accessibilityElement(children: .ignore).accessibilityLabel(Brand.name)
  }
}

// Static native paths stay crisp at every window size, without assets or timers.
struct LightningField: View {
  var body: some View {
    GeometryReader { proxy in
      let side = min(proxy.size.width * 0.77, proxy.size.height * 0.91)
      ZStack {
        Circle().fill(Color(0xf6f8d9)).frame(width: side * 1.12)
        Circle().stroke(Color.sea.opacity(0.1), lineWidth: 1).frame(width: side * 1.44)
        Circle().stroke(Color.sea.opacity(0.08), lineWidth: 1).frame(width: side * 1.82)
        LightningBolt().fill(Color(0xbcc947)).frame(width: side, height: side)
          .offset(x: 7, y: 9)
        LightningBolt().fill(Color.citron).frame(width: side, height: side)
          .overlay {
            LightningBolt().stroke(Color.ink.opacity(0.1), lineWidth: 1)
          }
        HStack(spacing: 5) {
          Circle().fill(Color.sea).frame(width: 4, height: 4)
          Text("A lighter Mac.").font(.system(size: 10, weight: .medium))
        }.foregroundStyle(Color.sea).offset(x: 0, y: side * 0.64)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .rotationEffect(.degrees(8))
    }.accessibilityHidden(true)
  }
}
