import AppKit

// ============================================================
//  FONEM — diktering som skjer på Macen din.
//
//  Hold en tast, snakk, slipp: teksten står der markøren er.
//  Talen gjøres om til tekst av en modell som kjører lokalt
//  (NB-Whisper fra Nasjonalbiblioteket), og ryddes av språk-
//  modellen som følger med macOS. Ingenting sendes noe sted.
//
//  Bygges av bygg.sh (swiftc, ingen Xcode-prosjekt).
// ============================================================

/// Det som binder delene sammen når noe endrer seg.
enum Appen {
  static func innstillingerEndret(fra gammel: Innstillinger, til ny: Innstillinger) {
    Diktering.delt.brukInnstillinger(ny)
    if gammel.startVedInnlogging != ny.startVedInnlogging {
      if !Tillatelser.settStartVedInnlogging(ny.startVedInnlogging) {
        // Systemet sa nei (appen ligger kanskje ikke i Programmer): vis det som det er.
        Lager.innstillinger.endre { $0.startVedInnlogging = Tillatelser.starterVedInnlogging }
      }
    }
    let stotte = Sprakflett.stotte(for: ny)
    if gammel.modell != ny.modell || stotte != Sprakflett.stotte(for: gammel),
      let m = Modellkatalog.finn(ny.modell), Modellkatalog.erInstallert(m)
    {
      // Den flerspråklige modellen skal ikke oppta minne når den ikke er i bruk.
      if stotte == nil { Talemotor.delt.slippStotte() }
      if gammel.modell != ny.modell || Talemotor.delt.erLastet {
        Talemotor.delt.varmOpp(ny.modell, stotte: stotte) { _ in DispatchQueue.main.async { Appen.tilstandEndret() } }
      }
    }
    if ny.rydding == .smart, gammel.rydding != .smart { Sprakmodell.varmOpp() }
    if gammel.mikrofon != ny.mikrofon { Diktering.delt.stoppMikrofontest() }
    tilstandEndret()
  }

  static func tilstandEndret() {
    Overlay.delt.oppdater()
    Menylinje.delt.oppdater()
    Hovedvindu.delt.sendTilstand()
  }
}

final class Appdelegat: NSObject, NSApplicationDelegate {

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSWindow.allowsAutomaticWindowTabbing = false
    byggMeny()

    if let feil = feilPlassering() {
      NSApp.setActivationPolicy(.regular)
      NSApp.activate(ignoringOtherApps: true)
      let varsel = NSAlert()
      varsel.messageText = t("Flytt Fonem til Programmer først")
      varsel.informativeText = feil
      varsel.addButton(withTitle: t("Avslutt"))
      varsel.runModal()
      NSApp.terminate(nil)
      return
    }

    let d = Diktering.delt
    d.vedEndring = {
      Overlay.delt.oppdater()
      Menylinje.delt.oppdater()
      Hovedvindu.delt.nyFase()
    }
    d.vedKort = { Overlay.delt.visKort($0) }
    d.vedFerdig = { rad in Hovedvindu.delt.nyRad(rad) }
    d.vedApne = { side in Hovedvindu.delt.vis(side: side) }
    d.vedFangst = { h in Hovedvindu.delt.fanget(h) }
    d.vedTestnivaa = { Hovedvindu.delt.testnivaa($0) }
    Modellnedlasting.delt.vedEndring = {
      let i = Lager.innstillinger.verdi
      // En ny modell som nettopp kom ned, lastes med en gang hvis det er den som er valgt.
      // Det samme gjelder den flerspråklige modellen som lytter ved siden av.
      if Modellnedlasting.delt.aktiv == nil, let m = Modellkatalog.finn(i.modell), Modellkatalog.erInstallert(m) {
        let stotte = Sprakflett.stotte(for: i)
        if !Talemotor.delt.erLastet {
          Talemotor.delt.varmOpp(i.modell, stotte: stotte) { _ in DispatchQueue.main.async { Appen.tilstandEndret() } }
        } else if stotte != nil {
          Talemotor.delt.varmOpp(i.modell, stotte: stotte)
        }
      }
      Hovedvindu.delt.sendTilstand()
    }

    Overlay.delt.byggMeny = { Menylinje.delt.pillemeny() }
    // Under utvikling, og bare med testdata: «--plass oppe|venstre|hoyre|nede» flytter pillen.
    if let n = CommandLine.arguments.firstIndex(of: "--plass"), n + 1 < CommandLine.arguments.count,
      ProcessInfo.processInfo.environment["FONEM_DATA"] != nil, let p = Pilleplass(rawValue: CommandLine.arguments[n + 1])
    {
      Lager.innstillinger.endre { $0.pilleplass = p }
    }
    Overlay.delt.start()
    Menylinje.delt.start()
    // Testkjøringer og demoer av pillen skal aldri høre på tastaturet.
    if CommandLine.arguments.contains("--test-okt") || CommandLine.arguments.contains("--demo-pille") || CommandLine.arguments.contains("--demo-notat") || CommandLine.arguments.contains("--test-notat") { d.lytterAv = true }
    d.start()
    // Under utvikling, og bare med testdata: «--demo-notat» viser notatblokka uten å ta tastaturet.
    if CommandLine.arguments.contains("--demo-notat"), ProcessInfo.processInfo.environment["FONEM_DATA"] != nil {
      d.lytterAv = true
      if Notatblokk.delt.tekst.isEmpty {
        Notatblokk.delt.settInn("Ring Kari om leveransen før fredag.\n\nHuskeliste til møtet:\nNye bilder til nettbutikken, pris på frakt og hvem som tar kundeservice i jula.")  // språk: ok (demotekst)
      }
      Notatblokk.delt.vis(taFokus: false)
    }
    // Under utvikling, og bare med testdata: «--test-notat» prøver notatblokka på ordentlig (den tar tastaturet
    // i et halvt sekund), men venter til tastatur og mus har vært i ro, så den aldri tar imot noe du skriver.
    if CommandLine.arguments.contains("--test-notat"), ProcessInfo.processInfo.environment["FONEM_DATA"] != nil {
      d.lytterAv = true
      Tester.testNotat()
    }
    Moteopptak.delt.vedEndring = {
      Menylinje.delt.oppdater()
      Hovedvindu.delt.sendTilstand()
    }
    Moter.vedSammendrag = { Hovedvindu.delt.sendTilstand() }
    // Samtalevakta går bare i vanlig drift, aldri i testkjøringer eller med testdata.
    if !d.lytterAv, !CommandLine.arguments.contains("--test-ekte"), ProcessInfo.processInfo.environment["FONEM_DATA"] == nil { Moter.koble() }

    // Innstillingen skal vise det systemet faktisk gjør.
    // Etter navnebyttet fra Tale må macOS få vite at det er Fonem som skal starte ved innlogging.
    if Flytting.flyttetNaa, Lager.innstillinger.verdi.startVedInnlogging, !Tillatelser.starterVedInnlogging {
      _ = Tillatelser.settStartVedInnlogging(true)
    }
    let starter = Tillatelser.starterVedInnlogging
    if Lager.innstillinger.verdi.startVedInnlogging != starter { Lager.innstillinger.endre { $0.startVedInnlogging = starter } }

    if let n = CommandLine.arguments.firstIndex(of: "--demo-pille"), n + 1 < CommandLine.arguments.count {
      demoPille(CommandLine.arguments[n + 1])
    }

    // Til tester: en hel diktering med lyd fra fil (se Test.swift).
    if let n = CommandLine.arguments.firstIndex(of: "--test-okt"), n + 1 < CommandLine.arguments.count {
      let a = CommandLine.arguments
      let scenario = a.firstIndex(of: "--scenario").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } ?? "hold"
      Tester.kjorOkt(fil: a[n + 1], scenario: scenario)
    }

    if let n = CommandLine.arguments.firstIndex(of: "--test-ekte"), n + 1 < CommandLine.arguments.count {
      let a = CommandLine.arguments
      Tester.kjorEkte(del: a[n + 1], fil: n + 2 < a.count ? a[n + 2] : nil, app: n + 3 < a.count ? a[n + 3] : nil)
    }

    let i = Lager.innstillinger.verdi
    // Utviklerflagg ber om vinduet uttrykkelig. Ellers starter Fonem stille i menylinja ved innlogging,
    // og når brukeren sitter i en annen app i fullskjerm (vinduet skal ikke dekke det de holder på med).
    let bedtOm = ["--side", "--fane", "--steg", "--ark", "--apne-mote", "--beskjed"].contains(where: CommandLine.arguments.contains)
    let stille = CommandLine.arguments.contains("--stille")
      || (i.innforingFerdig && !bedtOm && (startetVedInnlogging() || Fullskjerm.foran()))
    if let n = CommandLine.arguments.firstIndex(of: "--skriv-fullskjerm"), n + 1 < CommandLine.arguments.count {
      try? Fullskjerm.forklar().write(toFile: CommandLine.arguments[n + 1], atomically: true, encoding: .utf8)
    }
    if stille {
      NSApp.setActivationPolicy(.accessory)
    } else {
      // Under utvikling: «--side innsikt» og «--fane lyd» åpner vinduet rett på en bestemt side.
      func verdi(_ flagg: String) -> String? {
        guard let n = CommandLine.arguments.firstIndex(of: flagg), n + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[n + 1]
      }
      if let fane = verdi("--fane") { Appmodell.delt.fane = fane }
      if let steg = verdi("--steg").flatMap({ Int($0) }) {
        Appmodell.delt.innforingssteg = steg
        Appmodell.delt.tvingInnforing = true
      }
      // Med testdata (skjermbilder under utvikling) skal vinduet aldri ta fokus.
      Hovedvindu.delt.vis(
        side: verdi("--side") ?? (verdi("--fane") != nil ? "innstillinger" : nil),
        aktiver: ProcessInfo.processInfo.environment["FONEM_DATA"] == nil)
      // Flere utviklerflagg, til skjermbilder: ark, beskjed, spørsmål, bakgrunn og vindusstørrelse.
      let m = Appmodell.delt
      if CommandLine.arguments.contains("--apne-mote") { m.apentMote = Lager.moter.verdi.first?.id }
      if let b = verdi("--bakgrunn") { m.i.bakgrunn = b }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
        if let st = verdi("--storrelse")?.split(separator: "x").compactMap({ Double($0) }), st.count == 2, let v = Hovedvindu.delt.vindu {
          v.setFrame(NSRect(x: v.frame.minX, y: v.frame.maxY - st[1], width: st[0], height: st[1]), display: true)
        }
        switch verdi("--ark") {
        case "ord": m.apneOrd()
        case "snarvei": m.apneSnarvei()
        case "slett-alt": m.sporSlettAlt = true
        case "slett-rad": m.slettRad = m.rader.first
        case "tast": m.fangTast()
        default: break
        }
        if let b = verdi("--beskjed") { m.si(b, feil: CommandLine.arguments.contains("--feil")) }
      }
    }
  }

  /// Viser pillen i én bestemt tilstand, til skjermbilder under utvikling.
  private func demoPille(_ hva: String) {
    let m = Overlay.delt.modell
    Overlay.delt.demo = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      switch hva {
      case "svever": m.svever = true
      case "tar-opp":
        m.nivaa = { Float(0.55 + 0.4 * sin(Date().timeIntervalSinceReferenceDate * 3.1)) }
        m.fase = .tarOpp
      case "kommando":
        m.nivaa = { 0.7 }
        m.kommando = true
        m.fase = .tarOpp
      case "handsfri":
        m.nivaa = { Float(0.55 + 0.4 * sin(Date().timeIntervalSinceReferenceDate * 3.1)) }
        m.fase = .handsfri
      case "behandler": m.fase = .behandler
      case "syklus":
        // Går gjennom alle tilstandene, så overgangene kan fotograferes bilde for bilde.
        let lyd: () -> Float = { Float(0.55 + 0.4 * sin(Date().timeIntervalSinceReferenceDate * 3.1)) }
        let steg: [() -> Void] = [
          { m.svever = true },
          { m.svever = false; m.nivaa = lyd; m.fase = .tarOpp },
          { m.fase = .handsfri },
          { m.fase = .behandler },
          { m.fase = .hvile; Overlay.delt.visKort(Kort(tittel: t("Diktering avbrutt"), knapp: t("Angre"), handling: "angre", sekunder: 30)) },
          { Overlay.delt.visKort(nil) },
        ]
        for (n, s) in steg.enumerated() {
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.1 * Double(n)) { s() }
        }
      case "kort":
        Overlay.delt.visKort(Kort(tittel: t("Diktering avbrutt"), knapp: t("Angre"), handling: "angre", sekunder: 30))
      case "kort-feil":
        Overlay.delt.visKort(Kort(slag: .feil, tittel: t("Fonem har ikke tilgang til mikrofonen"), tekst: t("Slå den på i Systeminnstillinger."), knapp: t("Åpne"), handling: "apne-mikrofon", sekunder: 30))
      case "kort-hint":
        Overlay.delt.visKort(Kort(slag: .hint, tittel: t("Hold inne fn mens du snakker"), tekst: t("Dobbelttrykk for å diktere uten å holde."), sekunder: 30))
      default: break
      }
    }
  }

  /// Rett etter innlogging starter appen i bakgrunnen (bare pillen og menylinja).
  private func startetVedInnlogging() -> Bool {
    guard Tillatelser.starterVedInnlogging else { return false }
    if let h = NSAppleEventManager.shared().currentAppleEvent, h.eventID == kAEOpenApplication,
      h.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    {
      return true
    }
    // Reserve: appen startet i løpet av det første minuttet etter at Macen slo seg på.
    return ProcessInfo.processInfo.systemUptime < 90
  }

  /// Appen må ligge fast et sted (ikke på diskbildet), ellers husker ikke macOS tillatelsene.
  private func feilPlassering() -> String? {
    let sti = Bundle.main.bundlePath
    guard sti.hasSuffix(".app") else { return nil }
    if sti.hasPrefix("/Volumes/") || sti.contains("/AppTranslocation/") {
      return t("Dra Fonem til Programmer-mappen og åpne den derfra. macOS husker bare tillatelsene til mikrofon og tastatur for apper som ligger fast.")
    }
    return nil
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    Hovedvindu.delt.vis()
    return false
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  func applicationWillTerminate(_ notification: Notification) {
    Talemotor.delt.avbryt()
    Diktering.delt.avslutt()
    // Modellen må slippes før prosessen går ned, ellers stopper Metal avslutningen.
    Talemotor.delt.avslutt()
  }

  // MARK: Menyen

  @objc private func visInnstillinger() { Hovedvindu.delt.vis(side: "innstillinger") }
  @objc private func visHjem() { Hovedvindu.delt.vis() }
  @objc private func lukkVindu() { Hovedvindu.delt.lukk() }

  private func byggMeny() {
    let hoved = NSMenu()

    let app = NSMenu()
    app.addItem(withTitle: t("Om Fonem"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    let inn = app.addItem(withTitle: t("Innstillinger …"), action: #selector(visInnstillinger), keyEquivalent: ",")
    inn.target = self
    app.addItem(.separator())
    app.addItem(withTitle: t("Skjul Fonem"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let andre = app.addItem(withTitle: t("Skjul andre"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    andre.keyEquivalentModifierMask = [.command, .option]
    app.addItem(withTitle: t("Vis alle"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: t("Avslutt Fonem"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let appPunkt = NSMenuItem()
    appPunkt.submenu = app
    hoved.addItem(appPunkt)

    let rediger = NSMenu(title: t("Rediger"))
    rediger.addItem(withTitle: t("Angre"), action: Selector(("undo:")), keyEquivalent: "z")
    let gjorOm = rediger.addItem(withTitle: t("Gjør om"), action: Selector(("redo:")), keyEquivalent: "z")
    gjorOm.keyEquivalentModifierMask = [.command, .shift]
    rediger.addItem(.separator())
    rediger.addItem(withTitle: t("Klipp ut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    rediger.addItem(withTitle: t("Kopier"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    rediger.addItem(withTitle: t("Lim inn"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    rediger.addItem(withTitle: t("Merk alt"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let redigerPunkt = NSMenuItem()
    redigerPunkt.submenu = rediger
    hoved.addItem(redigerPunkt)

    let vindu = NSMenu(title: t("Vindu"))
    vindu.addItem(withTitle: t("Minimer"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    vindu.addItem(withTitle: t("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    let lukk = vindu.addItem(withTitle: t("Lukk"), action: #selector(lukkVindu), keyEquivalent: "w")
    lukk.target = self
    vindu.addItem(.separator())
    let vis = vindu.addItem(withTitle: "Fonem", action: #selector(visHjem), keyEquivalent: "0")
    vis.target = self
    let vinduPunkt = NSMenuItem()
    vinduPunkt.submenu = vindu
    hoved.addItem(vinduPunkt)

    NSApp.mainMenu = hoved
    NSApp.windowsMenu = vindu
  }
}

// MARK: - Inngangen

// Testkjøringer fra kommandolinja tas først; ellers starter appen.
let argumenter = Array(CommandLine.arguments.dropFirst())
if !Tester.kjor(argumenter) {
  // Bare én utgave om gangen: er Fonem alt i gang, hentes den fram i stedet.
  let meg = NSRunningApplication.current
  if let id = Bundle.main.bundleIdentifier,
    let annen = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != meg.processIdentifier })
  {
    annen.activate()
    exit(0)
  }
  // Datamappen gjøres klar før noe annet leser fra den (flytter med seg dataene fra Tale første gang).
  _ = Stier.stotte
  let app = NSApplication.shared
  let delegat = Appdelegat()
  app.delegate = delegat
  app.setActivationPolicy(.accessory)
  app.run()
}
