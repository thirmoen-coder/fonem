import AppKit
import SwiftUI

// ============================================================
//  Draws the app icon and writes it as an .iconset.
//  Run by build.sh:  ikon <folder.iconset>
//
//  A dark blue-gray tile (the same tone as the window) with five
//  sound bars, like the pill on screen. The middle one has the
//  app's accent color.
// ============================================================

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func draw(_ px: Int) -> Data {
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let s = CGFloat(px) / 1024
  c.scaleBy(x: s, y: s)

  // The tile: 824 × 824 centered in 1024, with Apple's rounded corners.
  let frame = CGRect(x: 100, y: 100, width: 824, height: 824)
  let tile = RoundedRectangle(cornerRadius: 186, style: .continuous).path(in: frame).cgPath

  // The shadow under the tile.
  c.saveGState()
  c.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.42))
  c.addPath(tile)
  c.setFillColor(color(14, 18, 27))
  c.fillPath()
  c.restoreGState()

  c.saveGState()
  c.addPath(tile)
  c.clip()

  // The base: dark blue-gray, lightest at the top.
  let base = CGGradient(colorsSpace: space, colors: [color(52, 64, 92), color(24, 31, 46), color(11, 14, 21)] as CFArray, locations: [0, 0.5, 1])!
  c.drawLinearGradient(base, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

  // Two soft patches of light, like the dunes in the window background.
  let light = CGGradient(colorsSpace: space, colors: [color(150, 166, 198, 0.50), color(150, 166, 198, 0)] as CFArray, locations: [0, 1])!
  c.drawRadialGradient(light, startCenter: CGPoint(x: 800, y: 190), startRadius: 0, endCenter: CGPoint(x: 800, y: 190), endRadius: 520, options: [])
  let light2 = CGGradient(colorsSpace: space, colors: [color(120, 138, 176, 0.34), color(120, 138, 176, 0)] as CFArray, locations: [0, 1])!
  c.drawRadialGradient(light2, startCenter: CGPoint(x: 210, y: 860), startRadius: 0, endCenter: CGPoint(x: 210, y: 860), endRadius: 430, options: [])

  // The sound bars.
  let heights: [CGFloat] = [150, 318, 452, 262, 124]
  let width: CGFloat = 70
  let gap: CGFloat = 44
  let totalWidth = CGFloat(heights.count) * width + CGFloat(heights.count - 1) * gap
  var x = 512 - totalWidth / 2
  for (i, h) in heights.enumerated() {
    let r = CGRect(x: x, y: 512 - h / 2, width: width, height: h)
    let path = CGPath(roundedRect: r, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: color(0, 0, 0, 0.38))
    c.addPath(path)
    c.setFillColor(color(255, 255, 255))
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(path)
    c.clip()
    let colors: [CGColor] = i == 2 ? [color(255, 158, 104), color(232, 116, 59)] : [color(255, 255, 255), color(214, 222, 238)]
    let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: r.maxY), end: CGPoint(x: 0, y: r.minY), options: [])
    c.restoreGState()
    x += width + gap
  }
  c.restoreGState()

  // The light along the edge of the glass: strongest at the top.
  c.saveGState()
  c.addPath(tile)
  c.clip()
  c.addPath(RoundedRectangle(cornerRadius: 184, style: .continuous).path(in: frame.insetBy(dx: 2, dy: 2)).cgPath)
  c.setLineWidth(4)
  c.replacePathWithStrokedPath()
  c.clip()
  let edge = CGGradient(colorsSpace: space, colors: [color(255, 255, 255, 0.42), color(255, 255, 255, 0.06), color(255, 255, 255, 0.14)] as CFArray, locations: [0, 0.55, 1])!
  c.drawLinearGradient(edge, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
  c.restoreGState()

  let image = NSBitmapImageRep(cgImage: c.makeImage()!)
  return image.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Fonem.iconset", isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, px) in [
  ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128),
  ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024),
] {
  try draw(px).write(to: out.appendingPathComponent(name + ".png"))
}
print("Icon written to \(out.path)")
