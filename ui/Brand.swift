import CoreGraphics
import Foundation

// Identity geometry is shared by the SwiftUI mark and the macOS icon renderer.
enum Brand {
  static let name = "Lightning McClean"
  static let graphite: UInt32 = 0x262820
  static let citron: UInt32 = 0xddeb63
  static let porcelain: UInt32 = 0xf7f8f2
  static let boltPoints: [CGPoint] = [
    .init(x: 0.57, y: 0.04), .init(x: 0.17, y: 0.55),
    .init(x: 0.45, y: 0.55), .init(x: 0.35, y: 0.96),
    .init(x: 0.85, y: 0.37), .init(x: 0.56, y: 0.37),
    .init(x: 0.68, y: 0.04),
  ]

  static func bolt(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: boltPoints.map {
      CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height)
    })
    path.closeSubpath()
    return path
  }
}
