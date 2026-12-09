import AppKit
import SwiftUI

// ============================================================
//  Hovedvinduet.
//
//  Et vanlig macOS-vindu som viser grensesnittet i SwiftUI.
//  Sidefeltet, verktøylinja, knappene og søkefeltet er systemets
//  egne, så de får Liquid Glass slik Apple tegner det: glasset
//  ligger i laget for navigasjon og kontroller, over innholdet.
//
//  Appen bor i menylinja. Den får plass i Dock bare mens vinduet
//  er åpent.
// ============================================================

/// Står brukeren i en annen app i fullskjerm akkurat nå? Da skal Fonem ikke komme med et vindu uoppfordret.
/// Spør appen foran om vinduet den har i fokus (krever Tilgjengelighet; uten den er svaret nei).
enum Fullskjerm {
  /// Til feilsøking: hva de enkelte oppslagene svarte.
  static func forklar() -> String {
    let ws = NSWorkspace.shared
    var linjer = ["har Tilgjengelighet: \(AXIsProcessTrusted())", "menylinjeeier: \(ws.menuBarOwningApplication?.localizedName ?? "-")", "foran: \(ws.frontmostApplication?.localizedName ?? "-")"]  // språk: ok (feilsøking)
    if let app = ws.menuBarOwningApplication ?? ws.frontmostApplication {
      let el = AXUIElementCreateApplication(app.processIdentifier)
      for navn in [kAXFocusedWindowAttribute, kAXMainWindowAttribute, kAXWindowsAttribute] {
        var v: CFTypeRef?
        let kode = AXUIElementCopyAttributeValue(el, navn as CFString, &v)
        var ekstra = ""
        if kode == .success, let v {
          let vinduer: [AXUIElement] = CFGetTypeID(v) == AXUIElementGetTypeID() ? [v as! AXUIElement] : ((v as? [AXUIElement]) ?? [])
          ekstra = vinduer.map { w -> String in
            var f: CFTypeRef?
            let k = AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &f)
            return "fullskjerm=\((f as? Bool).map { "\($0)" } ?? "feil \(k.rawValue)")"
          }.joined(separator: ", ")
        }
        linjer.append("\(navn): kode \(kode.rawValue) \(ekstra)")
      }
    }
    linjer.append("svar: \(foran())")
    return linjer.joined(separator: "\n")
  }

  static func foran() -> Bool {
    // Appen som eier menylinja, ikke «appen foran»: med låst skjerm er den siste innloggingsvinduet.
    let ws = NSWorkspace.shared
    guard let app = ws.menuBarOwningApplication ?? ws.frontmostApplication, app.processIdentifier != getpid() else { return false }
    let el = AXUIElementCreateApplication(app.processIdentifier)
    func erFullskjerm(_ vindu: AXUIElement) -> Bool {
      var f: CFTypeRef?
      guard AXUIElementCopyAttributeValue(vindu, "AXFullScreen" as CFString, &f) == .success else { return false }
      return (f as? Bool) ?? false
    }
    // Vinduet i fokus, ellers hovedvinduet (med låst skjerm har ingen vinduer fokus).
    for navn in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
      var v: CFTypeRef?
      if AXUIElementCopyAttributeValue(el, navn as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() {
        return erFullskjerm(v as! AXUIElement)
      }
    }
    return false
  }
}

final class Hovedvindu: NSObject, NSWindowDelegate {
  static let delt = Hovedvindu()

  private(set) var vindu: NSWindow?
  private var statusklokke: Timer?
  private let modell = Appmodell.delt

  var erSynlig: Bool { vindu?.isVisible ?? false }

  // MARK: Vis og skjul

  /// Henter fram vinduet. `aktiver: false` viser det uten å ta fokus fra appen brukeren står i.
  func vis(side: String? = nil, aktiver: Bool = true) {
    if let side { modell.gaTil(side) }
    modell.oppdater()
    // Så lenge appen bare bor i menylinja, legger macOS vinduene dens oppå det som er framme,
    // også en annen app i fullskjerm, og der blir de liggende foran. Appen må være en vanlig app
    // FØR vinduet lages og vises (målt: et vindu laget mens appen bor i menylinja, havner i
    // fullskjermrommet uansett). Da åpnes det på skrivebordet som alle andre vinduer.
    // Byttet tar et øyeblikk å slå inn.
    if NSApp.activationPolicy() != .regular {
      NSApp.setActivationPolicy(.regular)
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.ventPaaDock) { self.hentFram(aktiver: aktiver) }
    } else {
      hentFram(aktiver: aktiver)
    }
  }

  static let ventPaaDock: TimeInterval = 0.3

  private func hentFram(aktiver: Bool) {
    if vindu == nil { bygg() }
    guard let vindu else { return }
    if vindu.isMiniaturized { vindu.deminiaturize(nil) }
    if aktiver {
      vindu.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      vindu.orderFront(nil)
    }
    startStatusklokke()
  }

  func lukk() { vindu?.performClose(nil) }

  private func bygg() {
    let skjerm = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let storrelse = NSSize(width: min(1080, skjerm.width - 60), height: min(740, skjerm.height - 60))
    let v = NSWindow(
      contentRect: NSRect(origin: .zero, size: storrelse),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    v.title = App.navn
    v.titlebarAppearsTransparent = true
    v.minSize = NSSize(width: 900, height: 600)
    v.isReleasedWhenClosed = false
    v.collectionBehavior = [.fullScreenPrimary, .managed]
    v.tabbingMode = .disallowed
    v.delegate = self

    // Verktøylinja, tittelen og søkefeltet fra SwiftUI kobles til vinduet.
    let vert = NSHostingController(rootView: Rot(m: modell))
    vert.sceneBridgingOptions = [.all]
    v.contentViewController = vert
    v.setContentSize(storrelse)
    v.center()
    v.setFrameAutosaveName("TaleVindu")
    vindu = v
  }

  // MARK: Vinduet

  func windowWillClose(_ notification: Notification) {
    statusklokke?.invalidate()
    statusklokke = nil
    modell.vinduLukket()
    // Tilbake til menylinja: ikke noe ikon i Dock når vinduet er lukket. Vinduet slippes,
    // så neste åpning lager et nytt etter at appen igjen er blitt en vanlig app (se `vis`).
    DispatchQueue.main.async {
      if !(self.vindu?.isVisible ?? false) {
        NSApp.setActivationPolicy(.accessory)
        self.vindu?.delegate = nil
        self.vindu?.contentViewController = nil
        self.vindu = nil
      }
    }
  }

  // MARK: Oppdatering fra appen

  /// Noe i appen har endret seg (innstillinger, modell, tillatelser).
  func sendTilstand() {
    guard erSynlig else { return }
    modell.oppdater()
  }

  func nyFase() {
    guard erSynlig else { return }
    modell.nyFase()
  }

  func nyRad(_ rad: Historikkrad) {
    guard erSynlig else { return }
    modell.nyRad(rad)
  }

  func fanget(_ h: Hurtigtast.Hendelse) { modell.fanget(h) }

  func testnivaa(_ n: Float) { modell.testnivaa(n) }

  /// Tillatelser og andre apper kan endre seg utenfor appen: se etter mens vinduet er åpent.
  private func startStatusklokke() {
    statusklokke?.invalidate()
    statusklokke = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
      guard let self, self.erSynlig else { return }
      self.modell.oppdaterStatus()
    }
  }
}
