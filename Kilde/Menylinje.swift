import AppKit

// ============================================================
//  Symbolet i menylinja og menyen under det. Appen bor her når
//  vinduet er lukket.
// ============================================================

final class Menylinje: NSObject, NSMenuDelegate {
  static let delt = Menylinje()
  private var element: NSStatusItem?

  func start() {
    let e = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    e.behavior = []
    let meny = NSMenu()
    meny.delegate = self
    meny.autoenablesItems = false
    e.menu = meny
    element = e
    oppdater()
  }

  /// Symbolet viser om det tas opp.
  func oppdater() {
    guard let knapp = element?.button else { return }
    let navn: String
    switch Diktering.delt.fase {
    case .hvile: navn = Moteopptak.delt.gaar ? "record.circle" : "waveform"
    case .tarOpp, .handsfri: navn = "waveform.circle.fill"
    case .behandler: navn = "ellipsis.circle"
    }
    let bilde = NSImage(systemSymbolName: navn, accessibilityDescription: "Fonem")?
      .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium))
    bilde?.isTemplate = true
    knapp.image = bilde
    knapp.toolTip = t("Fonem — hold \(Hurtigtast.visning(Lager.innstillinger.verdi)) for å diktere")
  }

  func menuNeedsUpdate(_ meny: NSMenu) {
    meny.removeAllItems()
    fyll(meny, forPille: false)
  }

  /// Menyen ved høyreklikk på pillen.
  func pillemeny() -> NSMenu {
    let meny = NSMenu()
    meny.autoenablesItems = false
    fyll(meny, forPille: true)
    return meny
  }

  private func fyll(_ meny: NSMenu, forPille: Bool) {
    let i = Lager.innstillinger.verdi
    func punkt(_ tittel: String, _ handling: Selector?, tast: String = "", paa: Bool = true) -> NSMenuItem {
      let p = NSMenuItem(title: tittel, action: handling, keyEquivalent: tast)
      p.target = self
      p.isEnabled = paa && handling != nil
      meny.addItem(p)
      return p
    }

    if !forPille {
      let status: String
      if !Tillatelser.harTilgjengelighet || !Tillatelser.harMikrofon {
        status = t("Mangler tillatelser — åpne Fonem")
      } else {
        status = t("Hold \(Hurtigtast.visning(i)) for å diktere")
      }
      _ = punkt(status, nil)
      meny.addItem(.separator())
      _ = punkt(t("Åpne Fonem"), #selector(apne))
      if Moteopptak.delt.gaar {
        _ = punkt(t("Stopp møtenotat (\(Moter.tid(Moteopptak.delt.sekunder)))"), #selector(stoppMote), paa: !Moteopptak.delt.avslutter)
      } else {
        _ = punkt(t("Start møtenotat"), #selector(startMote))
      }
    }

    let lim = punkt(t("Lim inn siste diktering"), #selector(limSiste), paa: Diktering.delt.harSiste)
    lim.keyEquivalent = "v"
    lim.keyEquivalentModifierMask = [.control, .command]
    if i.notatblokk {
      let notat = punkt(Notatblokk.delt.harFokus ? t("Lukk notatblokka") : t("Notatblokk"), #selector(notatblokk))
      notat.keyEquivalent = "s"
      notat.keyEquivalentModifierMask = [.option]
    }
    if forPille { _ = punkt(t("Historikk"), #selector(apneHistorikk)) }

    meny.addItem(.separator())

    // Mikrofon
    let mikrofon = NSMenuItem(title: t("Mikrofon"), action: nil, keyEquivalent: "")
    let undermeny = NSMenu()
    undermeny.autoenablesItems = false
    let standard = Lydenheter.standardInngang()?.navn
    let auto = NSMenuItem(title: t("Systemets valg") + (standard.map { " (\($0))" } ?? ""), action: #selector(velgMikrofon(_:)), keyEquivalent: "")
    auto.target = self
    auto.representedObject = ""
    auto.state = i.mikrofon.isEmpty ? .on : .off
    undermeny.addItem(auto)
    undermeny.addItem(.separator())
    for enhet in Lydenheter.innganger() {
      let p = NSMenuItem(title: enhet.navn + (enhet.innebygd ? t(" (anbefalt)") : ""), action: #selector(velgMikrofon(_:)), keyEquivalent: "")
      p.target = self
      p.representedObject = enhet.uid
      p.state = i.mikrofon == enhet.uid ? .on : .off
      undermeny.addItem(p)
    }
    mikrofon.submenu = undermeny
    meny.addItem(mikrofon)

    // Språk
    let sprak = NSMenuItem(title: t("Språk"), action: nil, keyEquivalent: "")
    let sprakmeny = NSMenu()
    sprakmeny.autoenablesItems = false
    // De vanligste her; resten av språkene velges i innstillingene. Et valg derfra vises også.
    var sprakvalg = Talesprak.forst + [Talesprak.auto]
    if !sprakvalg.contains(i.sprak), Talesprak.erGyldig(i.sprak) { sprakvalg.insert(i.sprak, at: 0) }
    for kode in sprakvalg {
      let p = NSMenuItem(title: Talesprak.navn(kode), action: #selector(velgSprak(_:)), keyEquivalent: "")
      p.target = self
      p.representedObject = kode
      p.state = i.sprak == kode ? .on : .off
      sprakmeny.addItem(p)
    }
    sprak.submenu = sprakmeny
    meny.addItem(sprak)

    // Hvor pillen står
    let plass = NSMenuItem(title: t("Plassering av pillen"), action: nil, keyEquivalent: "")
    let plassmeny = NSMenu()
    plassmeny.autoenablesItems = false
    for valg in Pilleplass.allCases {
      let p = NSMenuItem(title: valg.navn, action: #selector(velgPlass(_:)), keyEquivalent: "")
      p.target = self
      p.representedObject = valg.rawValue
      p.state = i.pilleplass == valg ? .on : .off
      plassmeny.addItem(p)
    }
    plass.submenu = plassmeny
    meny.addItem(plass)

    meny.addItem(.separator())
    if Overlay.delt.erSkjult {
      _ = punkt(t("Vis pillen igjen"), #selector(visPille))
    } else {
      _ = punkt(t("Skjul pillen i én time"), #selector(skjulPille))
    }
    _ = punkt(t("Innstillinger …"), #selector(apneInnstillinger), tast: forPille ? "" : ",")
    if !forPille {
      meny.addItem(.separator())
      _ = punkt(t("Avslutt Fonem"), #selector(avslutt), tast: "q")
    }
  }

  @objc private func apne() { Hovedvindu.delt.vis() }
  @objc private func startMote() {
    let samtale = Samtalevakt.delt.aktiv
    if Moteopptak.delt.start(app: samtale?.app ?? "", fraSamtale: samtale != nil) {
      Diktering.delt.visKort(Kort(tittel: t("Møtenotatet er i gang"), tekst: t("Stopp det fra menylinja eller under Møter i Fonem."), sekunder: 4))
    }
  }
  @objc private func stoppMote() { Moteopptak.delt.stopp() }
  @objc private func apneHistorikk() { Hovedvindu.delt.vis(side: "hjem") }
  @objc private func apneInnstillinger() { Hovedvindu.delt.vis(side: "innstillinger") }
  @objc private func notatblokk() {
    // Menyen må lukke seg først, ellers tar den tastaturet tilbake.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Notatblokk.delt.veksle() }
  }
  @objc private func limSiste() {
    // Menyen må lukke seg og appen foran få fokus tilbake før det limes inn.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Diktering.delt.limInnSiste() }
  }
  @objc private func skjulPille() { Overlay.delt.skjulEnTime() }
  @objc private func visPille() { Overlay.delt.visIgjen() }
  @objc private func avslutt() { NSApp.terminate(nil) }

  @objc private func velgMikrofon(_ p: NSMenuItem) {
    guard let uid = p.representedObject as? String else { return }
    let gammel = Lager.innstillinger.verdi
    let ny = Lager.innstillinger.endre { $0.mikrofon = uid }
    Appen.innstillingerEndret(fra: gammel, til: ny)
  }

  @objc private func velgPlass(_ p: NSMenuItem) {
    guard let navn = p.representedObject as? String, let valg = Pilleplass(rawValue: navn) else { return }
    let gammel = Lager.innstillinger.verdi
    let ny = Lager.innstillinger.endre { $0.pilleplass = valg }
    Appen.innstillingerEndret(fra: gammel, til: ny)
  }

  @objc private func velgSprak(_ p: NSMenuItem) {
    guard let kode = p.representedObject as? String else { return }
    let gammel = Lager.innstillinger.verdi
    let ny = Lager.innstillinger.endre { $0.sprak = kode }
    Appen.innstillingerEndret(fra: gammel, til: ny)
  }
}
