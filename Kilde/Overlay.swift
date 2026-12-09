import AppKit
import SwiftUI

// ============================================================
//  Pillen på skjermen — i ekte Liquid Glass. Den står nederst,
//  øverst eller midt på venstre eller høyre kant (Innstillinger).
//
//    hvile        en liten glassdråpe som vokser når pekeren nærmer seg
//    tar opp      bølger som følger stemmen
//    håndfri      ✕ · bølger · ■
//    behandler    en rolig bølge mens teksten lages
//
//  Ved pillen kommer korte meldinger (kort) når noe trenger et ord:
//  over den, eller under når pillen står øverst.
//  Panelet tar aldri fokus fra appen du skriver i.
// ============================================================

final class Pillemodell: ObservableObject {
  @Published var fase: Diktering.Fase = .hvile
  @Published var kommando = false
  @Published var svever = false
  @Published var kort: Kort?
  @Published var visIHvile = true
  @Published var tast = "fn"
  @Published var kortHoyde: CGFloat = 0
  @Published var plass: Pilleplass = .nede
  /// Pillen dras til en annen kant akkurat nå (da skal slippet ikke telle som et klikk).
  @Published var dras = false

  var nivaa: () -> Float = { 0 }
  let bolgeminne = Bolgeminne()
  let flatminne = Bolgeminne()
  var vedPilleklikk: () -> Void = {}
  var vedStopp: () -> Void = {}
  var vedAvbryt: () -> Void = {}
  var vedKortknapp: (String) -> Void = { _ in }
  var vedLukkKort: () -> Void = {}

  static let panel = CGSize(width: 460, height: 250)
  static let bunn: CGFloat = 8
  static let luft: CGFloat = 10
  static let side: CGFloat = 8
  /// På siden hviler pillen som en stående dråpe.
  static let staaende = CGSize(width: 9, height: 44)

  var pille: CGSize {
    switch fase {
    case .hvile: return svever ? CGSize(width: 118, height: 30) : (plass.paaSiden ? Self.staaende : CGSize(width: 44, height: 9))
    case .tarOpp: return CGSize(width: kommando ? 104 : 88, height: 32)
    case .handsfri: return CGSize(width: 146, height: 36)
    case .behandler: return CGSize(width: 88, height: 32)
    }
  }

  var pilleSynlig: Bool { fase != .hvile || visIHvile }
}

// MARK: - Bølgene

/// Om pekeren er over en knapp. (En egen klasse i stedet for @State: appen bygges
/// uten Xcode, og da finnes ikke makroen bak @State.)
final class Sveving: ObservableObject {
  @Published var over = false
}

/// Husker hver stolpes høyde mellom bildene, så bevegelsen blir myk.
final class Bolgeminne {
  var verdier = [Double](repeating: 0, count: 16)
  var sist: Double = 0
}

struct Bolger: View {
  enum Modus { case flat, lytter, behandler }
  let modus: Modus
  let nivaa: () -> Float
  var antall = 11
  var farge: Color = .white
  let minne: Bolgeminne

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: modus == .flat)) { tid in
      Canvas { ctx, storrelse in
        let t = tid.date.timeIntervalSinceReferenceDate
        let dt = min(0.1, max(0.001, t - minne.sist))
        minne.sist = t
        let bredde: CGFloat = 2.6
        let mellom = (storrelse.width - CGFloat(antall) * bredde) / CGFloat(max(1, antall - 1))
        let maks = storrelse.height
        let lyd = Double(nivaa())
        for i in 0..<antall {
          let midt = Double(antall - 1) / 2
          let avstand = abs(Double(i) - midt) / midt
          var maal: Double
          switch modus {
          case .flat:
            maal = 0
          case .lytter:
            // Høyest i midten, og hver stolpe med sin egen rytme.
            let form = 0.38 + 0.62 * cos(avstand * .pi / 2)
            let liv = 0.62 + 0.38 * sin(t * (7.5 + Double(i % 4) * 1.7) + Double(i) * 1.9)
            maal = min(1, pow(lyd, 0.7) * form * liv * 1.5)
          case .behandler:
            maal = 0.16 + 0.3 * (0.5 + 0.5 * sin(t * 5.2 - Double(i) * 0.62))
          }
          // Raskt opp, roligere ned.
          let fart = maal > minne.verdier[i] ? 26.0 : 11.0
          minne.verdier[i] += (maal - minne.verdier[i]) * min(1, dt * fart)
          let h = max(3, CGFloat(minne.verdier[i]) * maks)
          let x = CGFloat(i) * (bredde + mellom)
          let rekt = CGRect(x: x, y: (maks - h) / 2, width: bredde, height: h)
          ctx.fill(Path(roundedRect: rekt, cornerRadius: bredde / 2), with: .color(farge.opacity(modus == .flat ? 0.55 : 0.96)))
        }
      }
    }
  }
}

// MARK: - Pillen

struct Rundknapp: View {
  let symbol: String
  var bakgrunn: Color = .white.opacity(0.16)
  var storrelse: CGFloat = 9.5
  let handling: () -> Void
  @StateObject private var sveving = Sveving()

  var body: some View {
    Button(action: handling) {
      Image(systemName: symbol)
        .font(.system(size: storrelse, weight: .bold))
        .foregroundStyle(.white)
        .frame(width: 24, height: 24)
        .background(Circle().fill(bakgrunn).brightness(sveving.over ? 0.12 : 0))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { sveving.over = $0 }
  }
}

struct Pille: View {
  @ObservedObject var m: Pillemodell

  /// Klart glass: det som ligger bak pillen synes gjennom og bøyes i kanten. Den mørke
  /// dempingen gjør at de hvite bølgene kan leses også over et hvitt dokument. Kanten,
  /// glansen og skyggen tegner systemet selv. I hvile kan pillen klikkes, og da svarer
  /// glasset på pekeren.
  private var glass: Glass {
    let g = Glass.clear.tint(.black.opacity(0.58))
    return m.fase == .hvile ? g.interactive() : g
  }

  var body: some View {
    let s = m.pille
    ZStack {
      switch m.fase {
      case .hvile:
        if m.svever {
          Bolger(modus: .flat, nivaa: m.nivaa, antall: 13, minne: m.flatminne)
            .frame(width: 74, height: 14)
            .transition(.opacity)
        }
      case .tarOpp:
        HStack(spacing: 7) {
          if m.kommando {
            Image(systemName: "sparkles")
              .font(.system(size: 10.5, weight: .semibold))
              .foregroundStyle(Color(red: 0.72, green: 0.78, blue: 1))
          }
          Bolger(modus: .lytter, nivaa: m.nivaa, farge: m.kommando ? Color(red: 0.8, green: 0.85, blue: 1) : .white, minne: m.bolgeminne)
            .frame(width: 56, height: 20)
        }
        .transition(.opacity)
      case .handsfri:
        HStack(spacing: 9) {
          Rundknapp(symbol: "xmark", handling: m.vedAvbryt)
          Bolger(modus: .lytter, nivaa: m.nivaa, minne: m.bolgeminne)
            .frame(width: 56, height: 20)
          Rundknapp(symbol: "stop.fill", bakgrunn: Color(red: 1, green: 0.27, blue: 0.23), storrelse: 8.5, handling: m.vedStopp)
        }
        .transition(.opacity)
      case .behandler:
        Bolger(modus: .behandler, nivaa: m.nivaa, minne: m.bolgeminne)
          .frame(width: 56, height: 20)
          .transition(.opacity)
      }
    }
    .frame(width: s.width, height: s.height)
    .glassEffect(glass, in: Capsule())
    .contentShape(Capsule().inset(by: -6))
    .onTapGesture { if m.fase == .hvile, !m.dras { m.vedPilleklikk() } }
    .opacity(m.pilleSynlig ? 1 : 0)
  }
}

// MARK: - Kort

struct Korthoyde: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct Kortvisning: View {
  let kort: Kort
  let vedKnapp: (String) -> Void
  let vedLukk: () -> Void
  @StateObject private var sveving = Sveving()

  private var symbol: (String, Color) {
    switch kort.slag {
    case .info: return ("checkmark.circle.fill", Color(red: 0.42, green: 0.86, blue: 0.56))
    case .feil: return ("exclamationmark.triangle.fill", Color(red: 1, green: 0.62, blue: 0.26))
    case .hint: return ("lightbulb.fill", Color(red: 1, green: 0.84, blue: 0.4))
    }
  }

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Image(systemName: symbol.0)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(symbol.1)
      VStack(alignment: .leading, spacing: 2) {
        Text(kort.tittel)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.white)
          .fixedSize(horizontal: false, vertical: true)
        if !kort.tekst.isEmpty {
          Text(kort.tekst)
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.74))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 4)
      if let knapp = kort.knapp, let handling = kort.handling {
        Button {
          vedKnapp(handling)
        } label: {
          Text(knapp)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(.white.opacity(sveving.over ? 0.28 : 0.18)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { sveving.over = $0 }
      }
      Button(action: vedLukk) {
        Image(systemName: "xmark")
          .font(.system(size: 8.5, weight: .bold))
          .foregroundStyle(.white.opacity(0.6))
          .frame(width: 20, height: 20)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
    }
    .padding(.leading, 14)
    .padding(.trailing, 8)
    .padding(.vertical, 11)
    .frame(width: kort.tekst.isEmpty ? nil : 372)
    .fixedSize(horizontal: kort.tekst.isEmpty, vertical: false)
    // Kort har tekst som skal leses: vanlig glass, som froster det som ligger bak.
    // Radien er knappens kapsel (13) pluss avstanden inn (11), så hjørnene er konsentriske;
    // et kort med én linje blir dermed selv en kapsel.
    .glassEffect(.regular.tint(.black.opacity(0.36)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    .background(GeometryReader { g in Color.clear.preference(key: Korthoyde.self, value: g.size.height) })
  }
}

struct Pilleflate: View {
  @ObservedObject var m: Pillemodell

  var body: some View {
    // Én beholder: glassflatene tegnes samlet, og flyter i hverandre idet et kort
    // eller hintet vokser ut av pillen.
    // Pillen står ved kanten den er satt til, og kort og hint vokser ut fra den, innover på skjermen.
    let oppe = m.plass == .oppe
    let vannrett: HorizontalAlignment = m.plass == .venstre ? .leading : m.plass == .hoyre ? .trailing : .center
    let anker: UnitPoint = oppe ? .top : m.plass == .venstre ? .bottomLeading : m.plass == .hoyre ? .bottomTrailing : .bottom
    GlassEffectContainer(spacing: 6) {
      VStack(alignment: vannrett, spacing: Pillemodell.luft) {
        if oppe { Pille(m: m) } else { Spacer(minLength: 0) }
        if let kort = m.kort {
          Kortvisning(kort: kort, vedKnapp: m.vedKortknapp, vedLukk: m.vedLukkKort)
            .id(kort.id)
            .transition(.asymmetric(insertion: .scale(scale: 0.92, anchor: anker).combined(with: .opacity), removal: .opacity))
        } else if m.fase == .hvile, m.svever, m.pilleSynlig, !m.dras {
          Text(t("Klikk eller hold \(m.tast) for å diktere"))
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.94))
            .padding(.horizontal, 12)
            .frame(height: 26)
            .glassEffect(.regular.tint(.black.opacity(0.36)), in: Capsule())
            .transition(.scale(scale: 0.94, anchor: anker).combined(with: .opacity))
        }
        if oppe { Spacer(minLength: 0) } else { Pille(m: m) }
      }
      .padding(oppe ? .top : .bottom, Pillemodell.bunn)
      .padding(.horizontal, m.plass.paaSiden ? Pillemodell.side : 0)
      .frame(
        width: Pillemodell.panel.width, height: Pillemodell.panel.height,
        alignment: Alignment(horizontal: vannrett, vertical: oppe ? .top : .bottom))
    }
    .onPreferenceChange(Korthoyde.self) { h in
      if m.kortHoyde != h { m.kortHoyde = h }
    }
    .animation(.spring(response: 0.3, dampingFraction: 0.74), value: m.fase)
    .animation(.spring(response: 0.26, dampingFraction: 0.78), value: m.svever)
    .animation(.spring(response: 0.32, dampingFraction: 0.8), value: m.kort?.id)
    .animation(.easeOut(duration: 0.18), value: m.kommando)
    .environment(\.colorScheme, .dark)
  }
}

final class Pillevert: NSHostingView<Pilleflate> {
  // Første klikk skal treffe knappen, ikke bare «vekke» panelet.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
}

final class Pillepanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  /// macOS tegner Liquid Glass matt og uten lysbrytning i vinduer det regner som
  /// inaktive, og dette panelet er aldri aktivt: det skal aldri ta fokus fra appen
  /// du skriver i. AppKit spør vinduet om det «har aktivt utseende». Her svarer
  /// panelet alltid ja, så pillen får samme levende glass som et aktivt vindu.
  /// Kroken er AppKits egen og ikke dokumentert. Skulle den forsvinne, faller glasset
  /// bare tilbake til den matte varianten, og alt annet virker som før.
  @objc func _hasActiveAppearance() -> Bool { true }
}

// MARK: - Styringen

final class Overlay: NSObject {
  static let delt = Overlay()

  let modell = Pillemodell()
  private var panel: Pillepanel!
  private var vakter: [Any] = []
  private var kortklokke: DispatchWorkItem?
  private var plassklokke: Timer?
  private var skjultTil: Date?
  private var skjerm: NSScreen?
  private var sistSkjermsjekk = Date.distantPast

  /// Under utvikling: pillen står stille i den tilstanden den er satt i.
  var demo = false

  /// Bygger menyen ved høyreklikk (settes av appen, som kjenner mikrofonene).
  var byggMeny: (() -> NSMenu)?

  func start() {
    let ramme = NSRect(origin: .zero, size: Pillemodell.panel)
    panel = Pillepanel(contentRect: ramme, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isMovable = false
    panel.isReleasedWhenClosed = false
    panel.ignoresMouseEvents = true
    panel.acceptsMouseMovedEvents = true
    panel.animationBehavior = .none
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.isExcludedFromWindowsMenu = true

    let vert = Pillevert(rootView: Pilleflate(m: modell))
    vert.frame = ramme
    vert.autoresizingMask = [.width, .height]
    panel.contentView = vert

    modell.nivaa = { Diktering.delt.opptaker.lydnivaa }
    modell.vedPilleklikk = { Diktering.delt.veksleHandsfri() }
    modell.vedStopp = { Diktering.delt.veksleHandsfri() }
    modell.vedAvbryt = { Diktering.delt.avbrytFraPille() }
    modell.vedKortknapp = { [weak self] handling in
      self?.visKort(nil)
      Diktering.delt.utfor(handling)
    }
    modell.vedLukkKort = { [weak self] in self?.visKort(nil) }

    let flytt: (NSEvent) -> Void = { [weak self] _ in self?.pekerFlyttet() }
    if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: flytt) { vakter.append(g) }
    if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { e in flytt(e); return e }) {
      vakter.append(l)
    }
    if let h = NSEvent.addLocalMonitorForEvents(
      matching: .rightMouseDown,
      handler: { [weak self] e in
        guard let self, e.window === self.panel, self.modell.fase == .hvile, let meny = self.byggMeny?() else { return e }
        NSMenu.popUpContextMenu(meny, with: e, for: self.panel.contentView!)
        return nil
      })
    {
      vakter.append(h)
    }

    // Pillen kan dras til en annen kant: den følger pekeren og fester seg til den nærmeste kanten.
    if let d = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
      handler: { [weak self] e in
        guard let self else { return e }
        let p = NSEvent.mouseLocation
        switch e.type {
        case .leftMouseDown: if e.window === self.panel { self.draNed(p) }
        case .leftMouseDragged: self.draFlytt(p)
        default: self.draOpp(p)
        }
        return e
      })
    {
      vakter.append(d)
    }

    NotificationCenter.default.addObserver(self, selector: #selector(plasser), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(plasser), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    // Dock som skjules eller flyttes, endrer hvor «rett over Dock» er.
    plassklokke = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in self?.plasser() }

    oppdater()
    plasser()
  }

  /// Følger dikteringen og innstillingene.
  func oppdater() {
    let d = Diktering.delt
    let i = Lager.innstillinger.verdi
    if modell.fase != d.fase { modell.fase = d.fase }
    if modell.kommando != d.kommandomodus { modell.kommando = d.kommandomodus }
    if modell.visIHvile != i.visPilleAlltid { modell.visIHvile = i.visPilleAlltid }
    if modell.plass != i.pilleplass {
      modell.plass = i.pilleplass
      plasser()
    }
    let tast = Hurtigtast.visning(i)
    if modell.tast != tast { modell.tast = tast }
    if d.fase != .hvile, modell.svever { modell.svever = false }
    visEllerSkjul()
    pekerFlyttet()
  }

  func visKort(_ k: Kort?) {
    kortklokke?.cancel()
    kortklokke = nil
    modell.kort = k
    if k == nil { modell.kortHoyde = 0 }
    visEllerSkjul()
    if let k {
      let lukk = DispatchWorkItem { [weak self] in
        guard let self, self.modell.kort?.id == k.id else { return }
        self.visKort(nil)
      }
      kortklokke = lukk
      DispatchQueue.main.asyncAfter(deadline: .now() + k.sekunder, execute: lukk)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.pekerFlyttet() }
  }

  func skjulEnTime() {
    skjultTil = Date().addingTimeInterval(3600)
    visEllerSkjul()
    DispatchQueue.main.asyncAfter(deadline: .now() + 3601) { [weak self] in self?.visEllerSkjul() }
  }

  func visIgjen() {
    skjultTil = nil
    visEllerSkjul()
  }

  var erSkjult: Bool { (skjultTil ?? .distantPast) > Date() }

  private func visEllerSkjul() {
    guard panel != nil else { return }
    let skjult = erSkjult && modell.fase == .hvile && modell.kort == nil
    let tom = modell.fase == .hvile && !modell.visIHvile && modell.kort == nil
    if skjult || tom {
      if panel.isVisible { panel.orderOut(nil) }
    } else if !panel.isVisible {
      plasser()
      panel.orderFrontRegardless()
    }
  }

  // MARK: Plassering

  private func skjermMedPeker() -> NSScreen? {
    let p = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
  }

  // MARK: Dra pillen til en annen kant

  private var draStart: NSPoint?
  private var draOrigo = NSPoint.zero
  private(set) var drar = false
  var panelramme: NSRect { panel?.frame ?? .zero }

  /// Kanten som er nærmest et punkt på skjermen.
  static func naermesteKant(_ p: NSPoint, skjerm s: NSRect) -> Pilleplass {
    let avstander: [(Pilleplass, CGFloat)] = [(.nede, p.y - s.minY), (.oppe, s.maxY - p.y), (.venstre, p.x - s.minX), (.hoyre, s.maxX - p.x)]
    return avstander.min { $0.1 < $1.1 }!.0
  }

  /// Museknappen gikk ned i panelet. Bare et trykk på selve pillen, i hvile, kan bli til en flytting.
  func draNed(_ p: NSPoint) {
    draStart = nil
    guard panel != nil, modell.fase == .hvile, modell.pilleSynlig, modell.kort == nil,
      let pille = varmeFlater().first, NSMouseInRect(p, pille, false)
    else { return }
    draStart = p
    draOrigo = panel.frame.origin
  }

  func draFlytt(_ p: NSPoint) {
    guard let s = draStart else { return }
    if !drar {
      // Små bevegelser er et klikk, ikke en flytting.
      guard hypot(p.x - s.x, p.y - s.y) > 8 else { return }
      drar = true
      modell.dras = true
    }
    panel.setFrameOrigin(NSPoint(x: (draOrigo.x + p.x - s.x).rounded(), y: (draOrigo.y + p.y - s.y).rounded()))
  }

  func draOpp(_ p: NSPoint) {
    guard draStart != nil else { return }
    draStart = nil
    guard drar else { return }
    drar = false
    if let s = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? skjerm ?? NSScreen.main {
      let ny = Self.naermesteKant(p, skjerm: s.frame)
      let gammel = Lager.innstillinger.verdi
      if gammel.pilleplass != ny {
        let i = Lager.innstillinger.endre { $0.pilleplass = ny }
        modell.plass = ny
        Appen.innstillingerEndret(fra: gammel, til: i)
      }
      skjerm = s
      let ramme = Self.ramme(ny, skjerm: s.frame, synlig: s.visibleFrame)
      NSAnimationContext.runAnimationGroup { c in
        c.duration = 0.26
        c.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().setFrame(ramme, display: true)
      }
    }
    // Slippet etter en flytting skal ikke starte en diktering.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.modell.dras = false }
  }

  @objc private func plasser() {
    guard panel != nil, !drar, let s = skjermMedPeker() else { return }
    skjerm = s
    let ramme = Self.ramme(modell.plass, skjerm: s.frame, synlig: s.visibleFrame)
    if panel.frame != ramme { panel.setFrame(ramme, display: true) }
  }

  // MARK: Pekeren

  /// Hvor panelet står for en gitt plassering. `skjerm` er hele skjermen, `synlig` er
  /// det som er igjen når menylinja og Dock er trukket fra.
  static func ramme(_ plass: Pilleplass, skjerm: NSRect, synlig: NSRect) -> NSRect {
    let b = Pillemodell.panel
    let x: CGFloat
    let y: CGFloat
    switch plass {
    case .nede:
      // Rett over Dock (eller over skjermkanten når Dock er skjult eller står på siden).
      x = skjerm.midX - b.width / 2
      y = max(synlig.minY, skjerm.minY)
    case .oppe:
      // Rett under menylinja.
      x = skjerm.midX - b.width / 2
      y = min(synlig.maxY, skjerm.maxY) - b.height
    case .venstre, .hoyre:
      // Midt på kanten, innenfor Dock når den står på samme side. Den stående dråpen står midt på.
      x = plass == .venstre ? max(synlig.minX, skjerm.minX) : min(synlig.maxX, skjerm.maxX) - b.width
      y = synlig.midY - Pillemodell.bunn - Pillemodell.staaende.height / 2
    }
    return NSRect(x: x.rounded(), y: y.rounded(), width: b.width, height: b.height)
  }

  /// Flatene som skal ta imot klikk når panelet står i `f`: først pillen, så kortet.
  static func flater(
    _ plass: Pilleplass, panel f: NSRect, pille s: CGSize, pilleSynlig: Bool, hvile: Bool, svever: Bool, kortHoyde: CGFloat
  ) -> [NSRect] {
    var flater: [NSRect] = []
    if pilleSynlig {
      // Litt romsligere enn selve pillen, så den er lett å treffe og ikke blafrer i kanten.
      var b = max(s.width, hvile ? 118 : s.width) + 20
      var h = Pillemodell.bunn + max(s.height, hvile ? (svever ? 30 : 16) : s.height) + 8
      if plass.paaSiden {
        // Den stående dråpen er smal: sonen er smal til pekeren er over den, og like høy hele tiden.
        b = Pillemodell.side + (hvile && !svever ? s.width + 14 : max(s.width, hvile ? 118 : s.width) + 12)
        if hvile { h = Pillemodell.bunn + Pillemodell.staaende.height + 8 }
      }
      switch plass {
      case .nede: flater.append(NSRect(x: f.midX - b / 2, y: f.minY, width: b, height: h))
      case .oppe: flater.append(NSRect(x: f.midX - b / 2, y: f.maxY - h, width: b, height: h))
      case .venstre: flater.append(NSRect(x: f.minX, y: f.minY, width: b, height: h))
      case .hoyre: flater.append(NSRect(x: f.maxX - b, y: f.minY, width: b, height: h))
      }
    }
    if kortHoyde > 0 {
      let forbi = Pillemodell.bunn + (pilleSynlig ? s.height : 0) + Pillemodell.luft
      let y = plass == .oppe ? f.maxY - forbi - kortHoyde - 4 : f.minY + forbi - 4
      let x: CGFloat
      switch plass {
      case .nede, .oppe: x = f.midX - 190
      case .venstre: x = f.minX + Pillemodell.side - 4
      case .hoyre: x = f.maxX - Pillemodell.side - 376
      }
      flater.append(NSRect(x: x, y: y, width: 380, height: kortHoyde + 8))
    }
    return flater
  }

  /// Flatene som skal ta imot klikk, i skjermkoordinater.
  private func varmeFlater() -> [NSRect] {
    guard panel != nil, panel.isVisible else { return [] }
    return Self.flater(
      modell.plass, panel: panel.frame, pille: modell.pille, pilleSynlig: modell.pilleSynlig, hvile: modell.fase == .hvile,
      svever: modell.svever, kortHoyde: modell.kort != nil ? modell.kortHoyde : 0)
  }

  private func pekerFlyttet() {
    guard panel != nil else { return }
    let p = NSEvent.mouseLocation
    // Pillen følger skjermen pekeren er på.
    if Date().timeIntervalSince(sistSkjermsjekk) > 0.3 {
      sistSkjermsjekk = Date()
      if let s = skjermMedPeker(), s != skjerm { plasser() }
    }
    guard !drar else { return }
    let flater = varmeFlater()
    let inne = flater.contains { NSMouseInRect(p, $0, false) }
    if panel.ignoresMouseEvents == inne { panel.ignoresMouseEvents = !inne }
    let overPille = modell.fase == .hvile && modell.pilleSynlig && (flater.first.map { NSMouseInRect(p, $0, false) } ?? false)
    // (Flaten for pillen ligger alltid først når pillen er synlig.)
    if !demo, modell.svever != overPille { modell.svever = overPille }
  }
}
