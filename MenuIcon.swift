import AppKit

/// A monochrome cut of the app mark, drawn in points for standard and Retina displays.
enum MenuIcon: CaseIterable {
  case ready, listening, inactive

  static let size = NSSize(width: 20, height: 18)

  func makeImage() -> NSImage {
    let image = NSImage(size: Self.size, flipped: true) { _ in
      NSColor.black.set()
      func pill(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        let r = min(width, height) / 2
        NSBezierPath(
          roundedRect: NSRect(x: x, y: y, width: width, height: height),
          xRadius: r, yRadius: r
        ).fill()
      }
      switch self {
      case .ready:
        pill(5, 0.5, 6, 10)
      case .listening:
        pill(4, 3, 2, 5)
        pill(7, 0.5, 2, 10)
        pill(10, 2, 2, 7)
      case .inactive:
        pill(5, 1.5, 2, 8)
        pill(9, 1.5, 2, 8)
      }

      // The right side of the cradle turns into the send arrow.
      let path = NSBezierPath()
      path.lineWidth = 1.9
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      path.move(to: NSPoint(x: 2, y: 7))
      path.curve(
        to: NSPoint(x: 8, y: 13),
        controlPoint1: NSPoint(x: 2, y: 10.6), controlPoint2: NSPoint(x: 4.6, y: 13))
      path.curve(
        to: NSPoint(x: 17.5, y: 5),
        controlPoint1: NSPoint(x: 13.4, y: 13), controlPoint2: NSPoint(x: 13.4, y: 9))
      path.move(to: NSPoint(x: 14, y: 5.7))
      path.line(to: NSPoint(x: 17.8, y: 4.7))
      path.line(to: NSPoint(x: 17.4, y: 8.6))
      path.stroke()
      pill(7, 12.5, 2, 5)
      pill(4.5, 15.8, 7, 1.9)
      return true
    }
    image.isTemplate = true
    return image
  }
}
