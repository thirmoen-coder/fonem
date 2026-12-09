import AppKit
import SwiftUI

// ============================================================
//  Tegner appikonet og skriver det som .iconset.
//  Kjøres av bygg.sh:  ikon <mappe.iconset>
//
//  En mørk, blågrå flis (samme tone som vinduet) med fem
//  lydsøyler, som pillen på skjermen. Den midterste har appens
//  aksentfarge.
// ============================================================

func farge(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func tegn(_ px: Int) -> Data {
  let rom = CGColorSpace(name: CGColorSpace.sRGB)!
  let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: rom, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let s = CGFloat(px) / 1024
  c.scaleBy(x: s, y: s)

  // Flisa: 824 × 824 midt i 1024, med Apples avrundede hjørner.
  let ramme = CGRect(x: 100, y: 100, width: 824, height: 824)
  let flis = RoundedRectangle(cornerRadius: 186, style: .continuous).path(in: ramme).cgPath

  // Skyggen under flisa.
  c.saveGState()
  c.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: farge(0, 0, 0, 0.42))
  c.addPath(flis)
  c.setFillColor(farge(14, 18, 27))
  c.fillPath()
  c.restoreGState()

  c.saveGState()
  c.addPath(flis)
  c.clip()

  // Grunnen: mørk blågrå, lysest øverst.
  let grunn = CGGradient(colorsSpace: rom, colors: [farge(52, 64, 92), farge(24, 31, 46), farge(11, 14, 21)] as CFArray, locations: [0, 0.5, 1])!
  c.drawLinearGradient(grunn, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

  // To myke lysfelt, som dynene i bakgrunnen i vinduet.
  let lys = CGGradient(colorsSpace: rom, colors: [farge(150, 166, 198, 0.50), farge(150, 166, 198, 0)] as CFArray, locations: [0, 1])!
  c.drawRadialGradient(lys, startCenter: CGPoint(x: 800, y: 190), startRadius: 0, endCenter: CGPoint(x: 800, y: 190), endRadius: 520, options: [])
  let lys2 = CGGradient(colorsSpace: rom, colors: [farge(120, 138, 176, 0.34), farge(120, 138, 176, 0)] as CFArray, locations: [0, 1])!
  c.drawRadialGradient(lys2, startCenter: CGPoint(x: 210, y: 860), startRadius: 0, endCenter: CGPoint(x: 210, y: 860), endRadius: 430, options: [])

  // Lydsøylene.
  let hoyder: [CGFloat] = [150, 318, 452, 262, 124]
  let bredde: CGFloat = 70
  let luft: CGFloat = 44
  let helBredde = CGFloat(hoyder.count) * bredde + CGFloat(hoyder.count - 1) * luft
  var x = 512 - helBredde / 2
  for (i, h) in hoyder.enumerated() {
    let r = CGRect(x: x, y: 512 - h / 2, width: bredde, height: h)
    let sti = CGPath(roundedRect: r, cornerWidth: bredde / 2, cornerHeight: bredde / 2, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: farge(0, 0, 0, 0.38))
    c.addPath(sti)
    c.setFillColor(farge(255, 255, 255))
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(sti)
    c.clip()
    let farger: [CGColor] = i == 2 ? [farge(255, 158, 104), farge(232, 116, 59)] : [farge(255, 255, 255), farge(214, 222, 238)]
    let g = CGGradient(colorsSpace: rom, colors: farger as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: r.maxY), end: CGPoint(x: 0, y: r.minY), options: [])
    c.restoreGState()
    x += bredde + luft
  }
  c.restoreGState()

  // Lyset i kanten av glasset: sterkest øverst.
  c.saveGState()
  c.addPath(flis)
  c.clip()
  c.addPath(RoundedRectangle(cornerRadius: 184, style: .continuous).path(in: ramme.insetBy(dx: 2, dy: 2)).cgPath)
  c.setLineWidth(4)
  c.replacePathWithStrokedPath()
  c.clip()
  let kant = CGGradient(colorsSpace: rom, colors: [farge(255, 255, 255, 0.42), farge(255, 255, 255, 0.06), farge(255, 255, 255, 0.14)] as CFArray, locations: [0, 0.55, 1])!
  c.drawLinearGradient(kant, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
  c.restoreGState()

  let bilde = NSBitmapImageRep(cgImage: c.makeImage()!)
  return bilde.representation(using: .png, properties: [:])!
}

let ut = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Fonem.iconset", isDirectory: true)
try? FileManager.default.createDirectory(at: ut, withIntermediateDirectories: true)
for (navn, px) in [
  ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128),
  ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024),
] {
  try tegn(px).write(to: ut.appendingPathComponent(navn + ".png"))
}
print("Ikon skrevet til \(ut.path)")
