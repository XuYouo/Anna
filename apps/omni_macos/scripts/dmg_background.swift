import AppKit

// Render both Finder scales on the build host with its system CJK fonts.
let width = 620
let height = 344
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let primary = NSColor(srgbRed: 0.095, green: 0.13, blue: 0.19, alpha: 1)
let secondary = NSColor(srgbRed: 0.32, green: 0.36, blue: 0.42, alpha: 1)
let accent = NSColor(srgbRed: 0.17, green: 0.47, blue: 0.89, alpha: 1)

func centered(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
  let label = NSAttributedString(string: text, attributes: [
    .font: NSFont.systemFont(ofSize: size, weight: weight),
    .foregroundColor: color,
  ])
  let bounds = label.size()
  label.draw(at: CGPoint(x: (CGFloat(width) - bounds.width) / 2,
                         y: CGFloat(height) - y - bounds.height / 2))
}

for scale in [1, 2] {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  let context = NSGraphicsContext(bitmapImageRep: bitmap)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = context
  context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  let bounds = NSRect(x: 0, y: 0, width: width, height: height)
  NSGradient(starting: .white,
             ending: NSColor(srgbRed: 0.94, green: 0.96, blue: 0.99, alpha: 1))!
    .draw(in: bounds, angle: -90)
  centered("安装 Anna", y: 49, size: 24, weight: .semibold, color: primary)
  centered("将左侧的应用拖到右侧的「应用程序」文件夹", y: 82,
           size: 14, weight: .regular, color: secondary)

  let arrow = NSBezierPath()
  let centerY = CGFloat(height - 183)
  arrow.move(to: CGPoint(x: 279, y: centerY))
  arrow.line(to: CGPoint(x: 341, y: centerY))
  arrow.move(to: CGPoint(x: 328, y: centerY + 13))
  arrow.line(to: CGPoint(x: 341, y: centerY))
  arrow.line(to: CGPoint(x: 328, y: centerY - 13))
  arrow.lineWidth = 4
  arrow.lineJoinStyle = .round
  arrow.lineCapStyle = .round
  accent.setStroke()
  arrow.stroke()
  NSGraphicsContext.restoreGraphicsState()
  bitmap.size = NSSize(width: width, height: height)
  let name = scale == 1 ? "background.png" : "background@2x.png"
  try bitmap.representation(using: .png, properties: [:])!
    .write(to: destination.appendingPathComponent(name))
}
