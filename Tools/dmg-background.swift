import AppKit

// ============================================================
//  Draws the background of the window that opens when the DMG
//  file is mounted: a light, warm surface with an arrow from the
//  app to Applications.   Run by build.sh:  dmg-background <out.png> <scale>
//
//  The surface must be light: Finder draws the names under the
//  icons in black over a background image, even in dark mode.
// ============================================================

let W: CGFloat = 660
let H: CGFloat = 400
let scale = CGFloat(Double(CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "1") ?? 1)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let c = CGContext(
  data: nil, width: Int(W * scale), height: Int(H * scale), bitsPerComponent: 8, bytesPerRow: 0, space: space,
  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.scaleBy(x: scale, y: scale)

let base = CGGradient(colorsSpace: space, colors: [color(250, 249, 246), color(232, 229, 223)] as CFArray, locations: [0, 1])!
c.drawLinearGradient(base, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])
let light = CGGradient(colorsSpace: space, colors: [color(150, 170, 215, 0.30), color(150, 170, 215, 0)] as CFArray, locations: [0, 1])!
c.drawRadialGradient(light, startCenter: CGPoint(x: 560, y: 30), startRadius: 0, endCenter: CGPoint(x: 560, y: 30), endRadius: 420, options: [])

// The arrow between the two icons (the icons sit at y = 190 from the top, x = 180 and 480).
let y = H - 190
c.setStrokeColor(color(24, 28, 38, 0.34))
c.setLineWidth(2.5)
c.setLineCap(.round)
c.setLineJoin(.round)
c.move(to: CGPoint(x: 288, y: y))
c.addLine(to: CGPoint(x: 372, y: y))
c.strokePath()
c.move(to: CGPoint(x: 361, y: y + 10))
c.addLine(to: CGPoint(x: 372, y: y))
c.addLine(to: CGPoint(x: 361, y: y - 10))
c.strokePath()

// The text at the bottom.
let text = NSAttributedString(
  string: "Drag Fonem to Applications",
  attributes: [
    .font: NSFont.systemFont(ofSize: 14, weight: .medium),
    .foregroundColor: NSColor(srgbRed: 24 / 255, green: 28 / 255, blue: 38 / 255, alpha: 0.6),
  ])
let line = CTLineCreateWithAttributedString(text)
let width = CTLineGetTypographicBounds(line, nil, nil, nil)
c.textPosition = CGPoint(x: (W - CGFloat(width)) / 2, y: 56)
CTLineDraw(line, c)

let image = NSBitmapImageRep(cgImage: c.makeImage()!)
image.size = NSSize(width: W, height: H)
try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
