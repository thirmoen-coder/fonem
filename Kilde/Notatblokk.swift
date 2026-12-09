import AppKit
import SwiftUI

// ============================================================
//  Notatblokka: et lite flytende notat du henter fram med ⌥ S,
//  uansett hvilken app du står i. Skriv i det, eller hold
//  hurtigtasten og snakk: teksten havner rett i notatet.
//  Innholdet lagres på Macen og blir stående til du tømmer det.
// ============================================================

final class Notatmodell: ObservableObject {
  @Published var ord = 0
  @Published var tom = true
  @Published var kopiert = false
  @Published var hurtigtast = "fn"
}

/// Panelet kan få tastaturet uten at Fonem blir appen foran, så appen du kom fra
/// beholder plassen sin og får fokus tilbake når notatet lukkes.
final class Notatpanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  /// Samme krok som pillepanelet: glasset skal være levende også når Fonem ikke er appen foran.
  @objc func _hasActiveAppearance() -> Bool { true }

  override func cancelOperation(_ sender: Any?) { Notatblokk.delt.skjul() }

  // Fonem er ikke appen foran når notatet er oppe, så redigeringssnarveiene tas her.
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    let mod = e.modifierFlags.intersection([.command, .shift, .option, .control])
    let tegn = e.charactersIgnoringModifiers?.lowercased() ?? ""
    if mod == .command {
      switch tegn {
      case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
      case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
      case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
      case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
      case "z":
        firstResponder?.undoManager?.undo()
        return true
      case "w":
        Notatblokk.delt.skjul()
        return true
      default: break
      }
    } else if mod == [.command, .shift], tegn == "z" {
      firstResponder?.undoManager?.redo()
      return true
    }
    return super.performKeyEquivalent(with: e)
  }
}

final class Notatblokk: NSObject, NSTextViewDelegate {
  static let delt = Notatblokk()

  static let storrelse = NSSize(width: 420, height: 320)
  static let marg: CGFloat = 20
  /// Luft rundt glasset inne i panelet, så glassets egen skygge får plass. Den er gjennomsiktig, og klikk der går til appen bak.
  static let kant: CGFloat = 16

  let modell = Notatmodell()
  private var panel: Notatpanel?
  private var rulle: NSScrollView?
  private var tekstvisning: NSTextView?
  private let lager = Fillager<String>("notatblokk.json", standard: "")
  private var lagring: DispatchWorkItem?
  private var harFlyttet = false
  private var bygget = false   // settes én gang; leses også utenfor hovedtråden

  var erSynlig: Bool { panel?.isVisible ?? false }
  /// Notatet har tastaturet: da skal dikteringen inn her og ikke til appen bak.
  var harFokus: Bool { (panel?.isVisible ?? false) && (panel?.isKeyWindow ?? false) }
  var tekst: String { tekstvisning?.string ?? lager.verdi }

  // MARK: Vis og skjul

  func veksle() {
    if harFokus { skjul() } else { vis() }
  }

  /// `taFokus: false` viser notatet uten å ta tastaturet (til bilder under utvikling).
  func vis(taFokus: Bool = true) {
    bygg()
    guard let panel, let tekstvisning else { return }
    modell.hurtigtast = Hurtigtast.visning(Lager.innstillinger.verdi)
    if !panel.isVisible, !harFlyttet { panel.setFrame(Self.ramme(skjerm: skjermMedPeker()), display: false) }
    guard taFokus else {
      panel.orderFrontRegardless()
      return
    }
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(tekstvisning)
    // Markøren til slutt, så det er bare å skrive videre.
    let slutt = (tekstvisning.string as NSString).length
    if tekstvisning.selectedRange().length == 0 { tekstvisning.setSelectedRange(NSRange(location: slutt, length: 0)) }
    tekstvisning.scrollRangeToVisible(tekstvisning.selectedRange())
  }

  func skjul() {
    lagreNaa()
    panel?.orderOut(nil)
  }

  /// Øverst til høyre på skjermen, under menylinja.
  static func ramme(skjerm synlig: NSRect) -> NSRect {
    NSRect(
      x: synlig.maxX - storrelse.width - marg - kant, y: synlig.maxY - storrelse.height - marg - kant,
      width: storrelse.width + 2 * kant, height: storrelse.height + 2 * kant)
  }

  private func skjermMedPeker() -> NSRect {
    let p = NSEvent.mouseLocation
    let skjerm = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    return skjerm?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
  }

  // MARK: Innholdet

  /// Setter teksten inn der markøren står (erstatter det som er markert). Kan angres med ⌘Z.
  func settInn(_ ny: String) {
    bygg()
    guard let tekstvisning else { return }
    tekstvisning.insertText(ny, replacementRange: tekstvisning.selectedRange())
    tekstvisning.scrollRangeToVisible(tekstvisning.selectedRange())
    endret()
  }

  /// Til tester: bytter hele innholdet, som om du hadde skrevet det selv.
  func settTekst(_ ny: String) {
    bygg()
    tekstvisning?.string = ny
    endret()
  }

  func kopierAlt() {
    let t = tekst
    guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    Innliming.kopier(t)
    modell.kopiert = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in self?.modell.kopiert = false }
  }

  /// Tømmer notatet. ⌘Z henter det tilbake.
  func tom() {
    guard let tekstvisning else { return }
    let alt = NSRange(location: 0, length: (tekstvisning.string as NSString).length)
    guard alt.length > 0 else { return }
    tekstvisning.insertText("", replacementRange: alt)
    endret()
    panel?.makeFirstResponder(tekstvisning)
  }

  /// Det dikteringen trenger å vite om stedet teksten skal inn: teksten rundt markøren og det som er markert.
  func fokus() -> Fokus? {
    guard bygget else { return nil }
    if !Thread.isMainThread { return DispatchQueue.main.sync { fokus() } }
    guard harFokus, let tekstvisning else { return nil }
    return Self.fokus(tekst: tekstvisning.string, markering: tekstvisning.selectedRange())
  }

  static func fokus(tekst: String, markering r: NSRange) -> Fokus {
    var f = Fokus()
    f.buntID = Bundle.main.bundleIdentifier ?? App.buntID
    f.appnavn = "Notatblokk"  // språk: ok (lagres i historikken og statistikken)
    f.notatblokk = true
    f.kjentTekstfelt = true
    let ns = tekst as NSString
    let sted = min(max(0, r.location), ns.length)
    let slutt = min(ns.length, sted + max(0, r.length))
    let start = max(0, sted - 120)
    f.foran = ns.substring(with: NSRange(location: start, length: sted - start))
    f.etter = ns.substring(with: NSRange(location: slutt, length: min(60, ns.length - slutt)))
    if slutt > sted { f.markert = ns.substring(with: NSRange(location: sted, length: min(slutt - sted, 6000))) }
    return f
  }

  static func antallOrd(_ t: String) -> Int {
    t.split(whereSeparator: { $0.isWhitespace }).count
  }

  func textDidChange(_ notification: Notification) { endret() }

  private func endret() {
    let t = tekst
    modell.ord = Self.antallOrd(t)
    modell.tom = t.isEmpty
    lagring?.cancel()
    let jobb = DispatchWorkItem { [weak self] in self?.lagreNaa() }
    lagring = jobb
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: jobb)
  }

  func lagreNaa() {
    lagring?.cancel()
    lagring = nil
    guard let tekstvisning else { return }
    let t = tekstvisning.string
    if t != lager.verdi { lager.endre { $0 = t } }
  }

  // MARK: Bygging

  private func bygg() {
    guard panel == nil else { return }

    let rulle = NSTextView.scrollableTextView()
    rulle.drawsBackground = false
    rulle.borderType = .noBorder
    rulle.hasVerticalScroller = true
    rulle.autohidesScrollers = true
    rulle.scrollerStyle = .overlay
    rulle.appearance = NSAppearance(named: .darkAqua)
    guard let t = rulle.documentView as? NSTextView else { return }
    t.delegate = self
    t.isRichText = false
    t.importsGraphics = false
    t.allowsUndo = true
    t.drawsBackground = false
    t.font = .systemFont(ofSize: 14)
    t.textColor = NSColor.white.withAlphaComponent(0.94)
    t.insertionPointColor = .white
    t.textContainerInset = NSSize(width: 13, height: 6)
    t.isAutomaticQuoteSubstitutionEnabled = false
    t.isAutomaticDashSubstitutionEnabled = false
    t.isAutomaticSpellingCorrectionEnabled = false
    t.isAutomaticTextReplacementEnabled = false
    t.isContinuousSpellCheckingEnabled = false
    t.isGrammarCheckingEnabled = false
    t.selectedTextAttributes = [.backgroundColor: NSColor.white.withAlphaComponent(0.26)]
    let avsnitt = NSMutableParagraphStyle()
    avsnitt.lineSpacing = 3
    t.defaultParagraphStyle = avsnitt
    t.typingAttributes = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.white.withAlphaComponent(0.94), .paragraphStyle: avsnitt]
    t.string = lager.verdi
    self.rulle = rulle
    tekstvisning = t
    modell.ord = Self.antallOrd(t.string)
    modell.tom = t.string.isEmpty

    let p = Notatpanel(
      contentRect: Self.ramme(skjerm: NSRect(x: 0, y: 0, width: 1440, height: 900)),
      styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
    p.isFloatingPanel = true
    p.level = .floating
    p.hidesOnDeactivate = false
    p.becomesKeyOnlyIfNeeded = false
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.isReleasedWhenClosed = false
    p.animationBehavior = .utilityWindow
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    p.minSize = NSSize(width: 300 + 2 * Self.kant, height: 200 + 2 * Self.kant)
    p.maxSize = NSSize(width: 760 + 2 * Self.kant, height: 820 + 2 * Self.kant)
    let vert = NSHostingView(rootView: Notatflate(m: modell, rulle: rulle))
    vert.frame = NSRect(origin: .zero, size: p.frame.size)
    vert.autoresizingMask = [.width, .height]
    p.contentView = vert
    panel = p
    bygget = true
    NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self] _ in
      if self?.panel?.isVisible == true { self?.harFlyttet = true }
    }
  }
}

// MARK: - Utseendet

/// Tekstfeltet (AppKit), så dikteringen kan sette inn tekst nøyaktig der markøren står.
private struct Notatfelt: NSViewRepresentable {
  let rulle: NSScrollView
  func makeNSView(context: Context) -> NSScrollView { rulle }
  func updateNSView(_ v: NSScrollView, context: Context) {}
}

/// Toppen av notatet er håndtaket: dra i den for å flytte notatet.
private struct Drahandtak: NSViewRepresentable {
  final class Flate: NSView {
    override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
  }
  func makeNSView(context: Context) -> Flate { Flate() }
  func updateNSView(_ v: Flate, context: Context) {}
}

private struct Notatknapp: View {
  let symbol: String
  let hjelp: String
  let handling: () -> Void
  @StateObject private var sveving = Sveving()

  var body: some View {
    Button(action: handling) {
      Image(systemName: symbol)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white.opacity(sveving.over ? 0.95 : 0.66))
        .frame(width: 26, height: 26)
        .background(Circle().fill(.white.opacity(sveving.over ? 0.18 : 0.08)))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { sveving.over = $0 }
    .help(hjelp)
  }
}

struct Notatflate: View {
  @ObservedObject var m: Notatmodell
  let rulle: NSScrollView

  private var form: RoundedRectangle { RoundedRectangle(cornerRadius: 26, style: .continuous) }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 7) {
        Image(systemName: "note.text")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white.opacity(0.7))
        Text(t("Notatblokk"))
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.white)
        if m.ord > 0 {
          Text(m.ord == 1 ? t("1 ord") : t("\(Tekst.tall(m.ord)) ord"))
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.white.opacity(0.46))
        }
        Spacer(minLength: 8)
        Notatknapp(symbol: m.kopiert ? "checkmark" : "doc.on.doc", hjelp: t("Kopier alt")) { Notatblokk.delt.kopierAlt() }
        Notatknapp(symbol: "trash", hjelp: t("Tøm notatet (⌘Z angrer)")) { Notatblokk.delt.tom() }
        Notatknapp(symbol: "xmark", hjelp: t("Lukk (esc eller ⌥ S)")) { Notatblokk.delt.skjul() }
      }
      .padding(.leading, 16)
      .padding(.trailing, 11)
      .frame(height: 46)
      .background(Drahandtak())

      Rectangle().fill(.white.opacity(0.09)).frame(height: 1).padding(.horizontal, 14)

      ZStack(alignment: .topLeading) {
        Notatfelt(rulle: rulle)
        if m.tom {
          Text(t("Skriv her, eller hold \(m.hurtigtast) og snakk."))
            .font(.system(size: 14))
            .foregroundStyle(.white.opacity(0.36))
            .padding(.leading, 18)
            .padding(.top, 6)
            .allowsHitTesting(false)
        }
      }
      .padding(.top, 8)
      .padding(.bottom, 12)
      .padding(.horizontal, 2)
    }
    .glassEffect(.regular.tint(.black.opacity(0.4)), in: form)
    .padding(Notatblokk.kant)
    .preferredColorScheme(.dark)
  }
}
