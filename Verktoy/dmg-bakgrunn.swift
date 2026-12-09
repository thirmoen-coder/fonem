import AppKit

// ============================================================
//  Tegner bakgrunnen i vinduet som åpner seg når DMG-fila
//  monteres: en lys, varm flate med en pil fra appen til
//  Applications.   Kjøres av bygg.sh:  dmg-bakgrunn <ut.png> <skala>
//
//  Flaten må være lys: Finder skriver navnene under ikonene i
//  svart over et bakgrunnsbilde, også i mørk modus.
// ============================================================

let B: CGFloat = 660
let H: CGFloat = 400
let skala = CGFloat(Double(CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "1") ?? 1)

func farge(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

let rom = CGColorSpace(name: CGColorSpace.sRGB)!
let c = CGContext(
  data: nil, width: Int(B * skala), height: Int(H * skala), bitsPerComponent: 8, bytesPerRow: 0, space: rom,
  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.scaleBy(x: skala, y: skala)

let grunn = CGGradient(colorsSpace: rom, colors: [farge(250, 249, 246), farge(232, 229, 223)] as CFArray, locations: [0, 1])!
c.drawLinearGradient(grunn, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])
let lys = CGGradient(colorsSpace: rom, colors: [farge(150, 170, 215, 0.30), farge(150, 170, 215, 0)] as CFArray, locations: [0, 1])!
c.drawRadialGradient(lys, startCenter: CGPoint(x: 560, y: 30), startRadius: 0, endCenter: CGPoint(x: 560, y: 30), endRadius: 420, options: [])

// Pila mellom de to ikonene (ikonene står på y = 190 fra toppen, x = 180 og 480).
let y = H - 190
c.setStrokeColor(farge(24, 28, 38, 0.34))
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

// Teksten nederst.
let tekst = NSAttributedString(
  string: "Drag Fonem to Applications",
  attributes: [
    .font: NSFont.systemFont(ofSize: 14, weight: .medium),
    .foregroundColor: NSColor(srgbRed: 24 / 255, green: 28 / 255, blue: 38 / 255, alpha: 0.6),
  ])
let linje = CTLineCreateWithAttributedString(tekst)
let bredde = CTLineGetTypographicBounds(linje, nil, nil, nil)
c.textPosition = CGPoint(x: (B - CGFloat(bredde)) / 2, y: 56)
CTLineDraw(linje, c)

let bilde = NSBitmapImageRep(cgImage: c.makeImage()!)
bilde.size = NSSize(width: B, height: H)
try bilde.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
