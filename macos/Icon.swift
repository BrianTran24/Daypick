import AppKit

// Render the mark at each scale so the small Dock sizes keep a crisp silhouette.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}
func blend(_ path: NSBezierPath, _ values: [Int], _ a: NSPoint, _ b: NSPoint) {
  NSGraphicsContext.saveGraphicsState()
  path.addClip()
  NSGradient(colors: values.map { color($0) })!.draw(
    from: a, to: b, options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
  NSGraphicsContext.restoreGraphicsState()
}
func tile() -> NSBezierPath {
  let path = NSBezierPath()
  path.move(to: .init(x: 512, y: 98))
  for i in 0..<4 {
    let angle = CGFloat(i) * CGFloat.pi / 2
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
      .init(
        x: 512 + (x - 512) * cos(angle) - (y - 512) * sin(angle),
        y: 512 + (x - 512) * sin(angle) + (y - 512) * cos(angle))
    }
    path.line(to: p(639, 98))
    path.curve(to: p(878, 146), controlPoint1: p(772, 98), controlPoint2: p(830, 98))
    path.curve(to: p(926, 385), controlPoint1: p(926, 194), controlPoint2: p(926, 252))
    path.line(to: p(926, 512))
  }
  path.close()
  return path
}
func shadow(_ y: CGFloat, _ blur: CGFloat, _ rgb: Int, _ alpha: CGFloat, _ draw: () -> Void) {
  NSGraphicsContext.saveGraphicsState()
  let s = NSShadow()
  s.shadowOffset = NSSize(width: 0, height: y)
  s.shadowColor = color(rgb, alpha)
  s.shadowBlurRadius = blur
  s.set()
  draw()
  NSGraphicsContext.restoreGraphicsState()
}
func render(_ size: Int) {
  let scale = CGFloat(size) / 1024
  NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
  let base = tile()
  shadow(-12 * scale, 19 * scale, 0x481400, 0.28) {
    color(0xfa5a14).setFill()
    base.fill()
  }
  blend(base, [0xffb238, 0xff7716, 0xf24707], .init(x: 376, y: 926), .init(x: 672, y: 98))
  NSGraphicsContext.saveGraphicsState()
  base.addClip()
  let shine = NSGradient(starting: color(0xffeda7, 0.51), ending: color(0xffb240, 0))!
  shine.draw(
    fromCenter: NSPoint(x: 299, y: 925), radius: 0, toCenter: NSPoint(x: 299, y: 925), radius: 562,
    options: [])
  let rim = NSGradient(starting: color(0xffffff, 0.68), ending: color(0xffffff, 0))!
  let inner = tile()
  var offset = AffineTransform()
  offset.translate(x: 0, y: -5)
  inner.transform(using: offset)
  let glint = tile()
  glint.append(inner)
  glint.windingRule = .evenOdd
  NSGraphicsContext.saveGraphicsState()
  glint.addClip()
  rim.draw(from: .init(x: 512, y: 930), to: .init(x: 512, y: 601), options: [])
  NSGraphicsContext.restoreGraphicsState()
  NSGraphicsContext.restoreGraphicsState()
  // A continuous folded check, with a circular counterpoint above its short arm.
  let stub = NSBezierPath()
  stub.move(to: .init(x: 250, y: 480))
  stub.curve(
    to: .init(x: 341, y: 574), controlPoint1: .init(x: 193, y: 543),
    controlPoint2: .init(x: 277, y: 641))
  stub.line(to: .init(x: 519, y: 398))
  stub.line(to: .init(x: 412, y: 310))
  stub.close()
  let tick = NSBezierPath()
  tick.move(to: .init(x: 250, y: 480))
  tick.curve(
    to: .init(x: 368, y: 462), controlPoint1: .init(x: 287, y: 442),
    controlPoint2: .init(x: 337, y: 426))
  tick.line(to: .init(x: 667, y: 761))
  tick.curve(
    to: .init(x: 769, y: 670), controlPoint1: .init(x: 731, y: 825),
    controlPoint2: .init(x: 826, y: 739))
  tick.line(to: .init(x: 493, y: 326))
  tick.curve(
    to: .init(x: 365, y: 330), controlPoint1: .init(x: 457, y: 279),
    controlPoint2: .init(x: 407, y: 278))
  tick.close()
  let dot = NSBezierPath(ovalIn: NSRect(x: 363, y: 623, width: 137, height: 137))
  shadow(-15 * scale, 24 * scale, 0xa42300, 0.36) {
    color(0xffdfaa).setFill()
    stub.fill()
    tick.fill()
    dot.fill()
  }
  blend(stub, [0xfff9e9, 0xffdea8, 0xf19344], .init(x: 252, y: 571), .init(x: 401, y: 410))
  blend(tick, [0xffffff, 0xfffdf6, 0xffefd4], .init(x: 604, y: 729), .init(x: 557, y: 282))
  blend(dot, [0xffffff, 0xfff4df], .init(x: 435, y: 755), .init(x: 435, y: 615))
}
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    render(pixels)
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: output.appendingPathComponent(name))
  }
}
