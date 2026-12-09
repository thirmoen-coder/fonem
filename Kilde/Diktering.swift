import AVFoundation
import AppKit

// ============================================================
//  Dikteringen fra tastetrykk til innlimt tekst.
//
//    hold hurtigtasten            → snakk → slipp → teksten limes inn
//    dobbelttrykk / + mellomrom   → håndfri: trykk igjen for å lime inn
//    esc                          → avbryt (kan angres)
//
//  Mens du snakker, sendes ferdige biter til talemodellen ved
//  pausene dine. Når du slipper, gjenstår bare den siste biten —
//  derfor kommer også lange dikteringer raskt.
// ============================================================

/// Meldingen som vises over pillen.
struct Kort: Equatable {
  enum Slag { case info, feil, hint }
  var id = UUID().uuidString
  var slag: Slag = .info
  var tittel: String
  var tekst: String = ""
  var knapp: String? = nil
  var handling: String? = nil     // hva knappen gjør (tolkes i Diktering.utfor)
  var sekunder: Double = 5
}

final class Diktering {
  static let delt = Diktering()

  enum Fase: String { case hvile, tarOpp = "tar-opp", handsfri, behandler }

  private(set) var fase: Fase = .hvile
  private(set) var kommandomodus = false
  let opptaker = Opptaker()
  let hurtigtast = Hurtigtast()

  /// Fasen endret seg (overlay, menylinje og vinduet følger med).
  var vedEndring: (() -> Void)?
  /// En diktering er ferdig og lagret.
  var vedFerdig: ((Historikkrad) -> Void)?
  /// Vis en melding over pillen.
  var vedKort: ((Kort?) -> Void)?
  /// Hendelser fra «velg egen hurtigtast».
  var vedFangst: ((Hurtigtast.Hendelse) -> Void)?
  /// Åpne hovedvinduet (på en bestemt side).
  var vedApne: ((String) -> Void)?
  /// Til tester: teksten leveres hit i stedet for å limes inn (utklippstavla røres ikke).
  var testUtgang: ((String) -> Void)?
  /// Til tester: hvor mange ganger en annen tast kom mens hurtigtasten ble holdt.
  private(set) var antallForstyrret = 0

  /// Til tester: det limes bare inn når dette svarer ja (ellers hoppes innlimingen over).
  var limBareNaar: (() -> Bool)?

  /// Til tester: en tastehendelse lagt rett inn, som om den kom fra hurtigtasten.
  func testHendelse(_ h: Hurtigtast.Hendelse) { taImot(h) }

  /// Til tester: lytteren på tastaturet er av, så testen aldri reagerer på det brukeren selv trykker.
  var lytterAv = false {
    didSet { if lytterAv { hurtigtast.stopp() } }
  }

  private var okt: Okt?
  private let lydko = DispatchQueue(label: "app.fonem.lyd", qos: .userInitiated)
  private var takt: Timer?
  private var tappVenter: DispatchWorkItem?
  private var tregMelding: DispatchWorkItem?
  private var avbrutt: (lyd: [Float], handsfri: Bool)?
  private var sisteTekst = ""
  private var varsletBlatann: Date?
  private var tilgangsvakt: Timer?

  static let rate = Talemotor.rate
  private static let lengsteSekunder = 20.0 * 60
  private static let varselSekunder = 19.0 * 60

  private init() {
    hurtigtast.vedHendelse = { [weak self] h in self?.taImot(h) }
  }

  // MARK: Oppstart

  func start() {
    let i = Lager.innstillinger.verdi
    brukInnstillinger(i)
    if let forste = Lager.historikk.verdi.first { sisteTekst = forste.tekst }
    if !lytterAv { hurtigtast.start() }
    // Tilgjengelighet kan gis (eller tas bort) mens appen kjører.
    tilgangsvakt = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      guard let self, !self.lytterAv else { return }
      if AXIsProcessTrusted() {
        if !self.hurtigtast.kjorer { self.hurtigtast.start() }
      } else if self.hurtigtast.kjorer {
        self.hurtigtast.stopp()
        // Uten lytteren kommer det aldri noe «sluppet»: avslutt et opptak som holdes.
        if self.fase == .tarOpp, self.okt?.handsfri == false { self.stopp() }
      }
    }
    if Tillatelser.harMikrofon, let m = Modellkatalog.finn(i.modell), Modellkatalog.erInstallert(m) {
      let stotte = Sprakflett.stotte(for: i)
      Talemotor.delt.varmOpp(i.modell, stotte: stotte)
      if stotte != nil { Sprakflett.varmOpp() }
    }
    if i.rydding == .smart { Sprakmodell.varmOpp() }
    DispatchQueue.global(qos: .utility).async { Self.ryddOpptak() }
  }

  func brukInnstillinger(_ i: Innstillinger) {
    hurtigtast.sett(i)
    Fnsperre.bruk(i)
    Lydeffekter.delt.paa = i.lyder
    Lydeffekter.delt.styrke = Float(i.lydstyrke)
    Talemotor.delt.settFrigjoring(etterMinutter: i.frigjorModellEtterMin)
  }

  var hurtigtastKjorer: Bool { hurtigtast.kjorer }

  // MARK: Hendelser fra tastaturet

  private func taImot(_ h: Hurtigtast.Hendelse) {
    let i = Lager.innstillinger.verdi
    switch h {
    case .ned(let kommando):
      switch fase {
      case .hvile:
        start(handsfri: false, kommando: kommando && i.kommandomodus)
      case .tarOpp:
        // Andre trykk rett etter et kort trykk: håndfri.
        if tappVenter != nil, let okt {
          tappVenter?.cancel()
          tappVenter = nil
          laasHandsfri(okt)
        }
      case .handsfri:
        guard let okt else { return }
        if Date().timeIntervalSince(okt.handsfriFra ?? okt.startet) < 0.5 { avbryt(stille: true) } else { stopp() }
      case .behandler:
        break
      }

    case .opp:
      guard fase == .tarOpp, let okt, !okt.handsfri, tappVenter == nil else { return }
      if Date().timeIntervalSince(okt.startet) < 0.5 {
        // Et kort trykk. Vent et halvt sekund på et trykk til før det avvises.
        let venter = DispatchWorkItem { [weak self] in
          guard let self, self.okt === okt, self.tappVenter != nil else { return }
          self.tappVenter = nil
          self.avbryt(stille: true)
          let tast = Hurtigtast.visning(Lager.innstillinger.verdi)
          self.visKort(Kort(slag: .hint, tittel: t("Hold inne \(tast) mens du snakker"), tekst: t("Dobbelttrykk for å diktere uten å holde."), sekunder: 3.5))
        }
        tappVenter = venter
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: venter)
      } else {
        stopp()
      }

    case .kommando:
      guard fase == .tarOpp, let okt, !okt.handsfri else { return }
      if i.kommandomodus, Date().timeIntervalSince(okt.startet) < 1.2 {
        okt.kommando = true
        kommandomodus = true
        vedEndring?()
      } else if Date().timeIntervalSince(okt.startet) < 1.0 {
        avbryt(stille: true)
      }

    case .forstyrret:
      antallForstyrret += 1
      // En annen tast like etter hurtigtasten: det var en vanlig snarvei, ikke diktering.
      guard fase == .tarOpp, let okt, !okt.handsfri, Date().timeIntervalSince(okt.startet) < 1.0 else { return }
      avbryt(stille: true)

    case .handsfri:
      guard fase == .tarOpp, let okt, !okt.handsfri else { return }
      tappVenter?.cancel()
      tappVenter = nil
      laasHandsfri(okt)

    case .esc:
      if fase != .hvile { avbryt(stille: false) }

    case .limSiste:
      limInnSiste()

    case .kopierSiste:
      guard !sisteTekst.isEmpty else { return }
      Innliming.kopier(sisteTekst)
      visKort(Kort(tittel: t("Kopiert"), tekst: t("Siste diktering ligger på utklippstavla."), sekunder: 2.2))

    case .notatblokk:
      Notatblokk.delt.veksle()

    case .finpuss:
      finpuss()

    case .fanget, .fangstAvbrutt:
      vedFangst?(h)
    }
  }

  /// Klikk på pillen: start håndfri, eller lim inn når den alt går.
  func veksleHandsfri() {
    switch fase {
    case .hvile: start(handsfri: true, kommando: false)
    case .handsfri, .tarOpp: stopp()
    case .behandler: break
    }
  }

  func avbrytFraPille() {
    if fase != .hvile { avbryt(stille: false) }
  }

  // MARK: Start

  private func start(handsfri: Bool, kommando: Bool) {
    // På låst skjerm tas ingenting opp, og ingenting limes inn.
    if opptaker.testlyd == nil, Tillatelser.skjermLaast { return }
    let i = Lager.innstillinger.verdi
    guard Tillatelser.harMikrofon || opptaker.testlyd != nil else {
      if Tillatelser.mikrofon == "ikke-spurt" {
        Tillatelser.beOmMikrofon { _ in }
      } else {
        Lydeffekter.delt.spill(.feil)
        visKort(Kort(slag: .feil, tittel: t("Fonem har ikke tilgang til mikrofonen"), tekst: t("Slå den på i Systeminnstillinger."), knapp: t("Åpne"), handling: "apne-mikrofon", sekunder: 7))
      }
      return
    }
    guard let m = Modellkatalog.finn(i.modell), Modellkatalog.erInstallert(m) else {
      Lydeffekter.delt.spill(.feil)
      visKort(Kort(slag: .feil, tittel: t("Talemodellen er ikke lastet ned"), tekst: t("Hent den i Fonem før du dikterer."), knapp: t("Åpne Fonem"), handling: "apne-modell", sekunder: 7))
      return
    }

    vedKort?(nil)
    avbrutt = nil
    stoppMikrofontest()
    let ny = Okt(innstillinger: i)
    ny.handsfri = handsfri
    ny.kommando = kommando
    if handsfri { ny.handsfriFra = Date() }
    okt = ny
    kommandomodus = kommando
    fase = handsfri ? .handsfri : .tarOpp
    hurtigtast.settOktAktiv(true)
    vedEndring?()

    Talemotor.delt.varmOpp(i.modell, stotte: Sprakflett.stotte(for: i))
    DispatchQueue.global(qos: .userInitiated).async {
      let f = Innliming.fokus()
      ny.settFokus(f)
    }

    let mikrofon = i.mikrofon
    lydko.async { [weak self] in
      guard let self else { return }
      do {
        try self.opptaker.start(enhetUID: mikrofon)
        DispatchQueue.main.async { self.mikrofonStartet(ny) }
      } catch {
        DispatchQueue.main.async {
          guard self.okt === ny else { return }
          self.tilHvile()
          Lydeffekter.delt.spill(.feil)
          self.visKort(Kort(slag: .feil, tittel: t("Fikk ikke startet mikrofonen"), tekst: error.localizedDescription, knapp: t("Innstillinger"), handling: "apne-innstillinger", sekunder: 7))
        }
      }
    }

    takt?.invalidate()
    takt = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.tikk() }
    if let takt { RunLoop.main.add(takt, forMode: .common) }
  }

  private func mikrofonStartet(_ o: Okt) {
    // (Ble dikteringen avbrutt i mellomtiden, er stopp alt lagt i køen av den som avbrøt.)
    guard okt === o, fase == .tarOpp || fase == .handsfri else { return }
    o.mikrofonKlar = Date()
    // Startlyden kommer først når det faktisk tas opp, og ikke for raske snarveier som fn + pil.
    let vent = max(0, 0.16 - Date().timeIntervalSince(o.startet))
    DispatchQueue.main.asyncAfter(deadline: .now() + vent) { [weak self] in
      guard let self, self.okt === o, self.fase == .tarOpp || self.fase == .handsfri, self.tappVenter == nil else { return }
      Lydeffekter.delt.spill(o.handsfri ? .laast : .start)
      o.startlydSpilt = true
      if o.innstillinger.dempMedier {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
          guard self.okt === o, self.fase == .tarOpp || self.fase == .handsfri else { return }
          Systemlyd.demp()
        }
      }
    }
    // Trådløse hodetelefoner bytter til telefonkvalitet når mikrofonen brukes.
    let valgt = o.innstillinger.mikrofon
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let enhet = valgt.isEmpty ? Lydenheter.standardInngang() : Lydenheter.innganger().first { $0.uid == valgt }
      guard let enhet, enhet.blatann else { return }
      DispatchQueue.main.async {
        guard let self, self.okt === o else { return }
        if let sist = self.varsletBlatann, Date().timeIntervalSince(sist) < 6 * 3600 { return }
        self.varsletBlatann = Date()
        self.visKort(Kort(slag: .hint, tittel: t("Trådløs mikrofon gir dårligere lyd"), tekst: t("Den innebygde mikrofonen treffer bedre. Bytt i Innstillinger."), sekunder: 5))
      }
    }
  }

  private func laasHandsfri(_ o: Okt) {
    o.handsfri = true
    o.handsfriFra = Date()
    fase = .handsfri
    if o.startlydSpilt || o.mikrofonKlar != nil { Lydeffekter.delt.spill(.laast) }
    o.startlydSpilt = true
    vedEndring?()
  }

  // MARK: Mens det tas opp

  private func tikk() {
    guard let o = okt, fase == .tarOpp || fase == .handsfri else { return }
    o.hoyesteNivaa = max(o.hoyesteNivaa, opptaker.lydnivaa)
    let n = opptaker.antall
    let sek = Double(n) / Double(Self.rate)

    if sek >= Self.lengsteSekunder {
      visKort(Kort(tittel: t("20 minutter er grensen"), tekst: t("Teksten limes inn nå. Start en ny diktering for å fortsette."), sekunder: 6))
      stopp()
      return
    }
    if sek >= Self.varselSekunder, !o.varslet {
      o.varslet = true
      Lydeffekter.delt.spill(.varsel)
      visKort(Kort(slag: .hint, tittel: t("Ett minutt igjen"), tekst: t("En diktering kan vare i 20 minutter."), sekunder: 6))
    }

    // Send en ferdig bit videre når du tar en pause.
    if let kutt = Self.kuttpunkt(antall: n, kuttet: o.kuttet, utsnitt: { self.opptaker.utsnitt(fra: $0, til: n) }) {
      koBit(o, lyd: opptaker.utsnitt(fra: o.kuttet, til: kutt), til: kutt)
    }
  }

  /// Hvor en ferdig bit kan kuttes mens opptaket går, eller nil når det er for tidlig.
  /// Etter 15 sekunder kuttes det i første pause, og senest etter 28 sekunder
  /// der det er stillest. `utsnitt` gir lyden fra en posisjon og fram til `antall`.
  static func kuttpunkt(antall n: Int, kuttet: Int, utsnitt: (Int) -> [Float]) -> Int? {
    let ny = n - kuttet
    guard ny >= 15 * rate else { return nil }
    let hale = utsnitt(n - rate * 6 / 10)
    if Lydnivaa.rms(hale[...]) < 0.006 { return n - rate * 3 / 10 }
    guard ny >= 28 * rate else { return nil }
    let vindu = utsnitt(n - 4 * rate)
    return n - 4 * rate + roligstePunkt(vindu)
  }

  /// Punktet i lyden der det er stillest (i 0,2 sekunders vinduer).
  static func roligstePunkt(_ lyd: [Float]) -> Int {
    let vindu = rate / 5
    guard lyd.count > vindu * 2 else { return lyd.count }
    var best = lyd.count - vindu
    var lavest = Float.greatestFiniteMagnitude
    var i = 0
    while i + vindu <= lyd.count {
      let r = Lydnivaa.rms(lyd[i..<(i + vindu)])
      if r < lavest {
        lavest = r
        best = i + vindu / 2
      }
      i += vindu / 2
    }
    return best
  }

  private func koBit(_ o: Okt, lyd: [Float], til: Int) {
    o.kuttet = til
    guard !lyd.isEmpty else { return }
    let forrige = o.kjede
    o.kjede = Task.detached(priority: .userInitiated) {
      await forrige?.value
      await Self.behandleBit(o, lyd)
    }
  }

  private static func behandleBit(_ o: Okt, _ lyd: [Float]) async {
    if o.erAvbrutt { return }
    let i = o.innstillinger
    do {
      let ledetekst = Ledetekst.bygg(ordbok: o.ordbok, forrige: o.raaSaLangt)
      let t = try await Talemotor.delt.transkriberAsynk(
        lyd, modell: i.modell, sprak: i.sprak, ledetekst: ledetekst, stotte: Sprakflett.stotte(for: i))
      if o.erAvbrutt || !t.harTale { return }
      let ryddet: String
      if o.kommando {
        ryddet = Rydding.normaliser(t.tekst)
      } else {
        ryddet = await Rydding.ryddBit(t.tekst, o.oppsettForBit)
      }
      o.leggTil(raa: t.tekst, ryddet: ryddet)
    } catch {
      logg("Transkribering feilet: \(error.localizedDescription)")
      o.settFeil(error)
    }
  }

  // MARK: Stopp og lim inn

  private func stopp() {
    guard let o = okt, fase == .tarOpp || fase == .handsfri else { return }
    tappVenter?.cancel()
    tappVenter = nil
    takt?.invalidate()
    takt = nil
    o.hoyesteNivaa = max(o.hoyesteNivaa, opptaker.lydnivaa)
    fase = .behandler
    o.behandlingFra = Date()
    vedEndring?()
    Systemlyd.gjenopprett()

    lydko.async { [weak self] in
      guard let self else { return }
      // Mikrofonen leverer lyden i biter på rundt 0,1 s. Vent til biten med den siste
      // stavelsen er kommet, ellers klippes slutten av det siste ordet.
      Thread.sleep(forTimeInterval: Self.hale)
      let lyd = self.opptaker.stopp()
      DispatchQueue.main.async {
        // Stopplyden kommer etter at mikrofonen er av, så den ikke havner i opptaket.
        if o.startlydSpilt, self.okt === o, !o.erAvbrutt { Lydeffekter.delt.spill(.stopp) }
        self.opptakFerdig(o, lyd)
      }
    }
  }

  /// Hvor lenge mikrofonen står på etter at tasten er sluppet.
  static let hale = 0.15

  private func opptakFerdig(_ o: Okt, _ lyd: [Float]) {
    guard okt === o, !o.erAvbrutt else { return }
    o.lyd = lyd
    let sek = Double(lyd.count) / Double(Self.rate)
    // Under et halvt sekund er ikke en diktering.
    if sek < 0.5 {
      tilHvile()
      return
    }
    if lyd.count > o.kuttet {
      koBit(o, lyd: Array(lyd[o.kuttet...]), til: lyd.count)
    }
    let treg = DispatchWorkItem { [weak self] in
      guard let self, self.okt === o, self.fase == .behandler else { return }
      self.visKort(Kort(slag: .hint, tittel: t("Tar litt lenger tid enn vanlig"), tekst: t("Teksten kommer straks."), sekunder: 6))
    }
    tregMelding = treg
    DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: treg)

    let kjede = o.kjede
    Task.detached(priority: .userInitiated) {
      await kjede?.value
      // Lange dikteringer: spør språkmodellen hvor et nytt tema starter (den svarer bare med numre).
      var tips: [String: Set<Int>] = [:]
      if !o.kommando, !o.erAvbrutt {
        let forst = Innliming.fokus()
        var oppsett = Ryddeoppsett(o.innstillinger, kategori: forst.kategori)
        if Appkategorier.erEnLinje(forst.buntID) { oppsett.avsnitt = false }
        tips = await Rydding.avsnittstips(Self.settSammen(o.resultat.0), oppsett)
      }
      // Hvor teksten skal, leses helt til slutt: du kan ha byttet felt mens du snakket.
      let fokus = Innliming.fokus()
      let ferdigeTips = tips
      await MainActor.run { Diktering.delt.fullfor(o, fokus, ferdigeTips) }
    }
  }

  private func fullfor(_ o: Okt, _ fokus: Fokus, _ tips: [String: Set<Int>] = [:]) {
    guard okt === o, !o.erAvbrutt else { return }
    tregMelding?.cancel()
    tregMelding = nil
    let i = o.innstillinger
    let (biter, raa, feil) = o.resultat

    if biter.isEmpty, let feil {
      tilHvile()
      Lydeffekter.delt.spill(.feil)
      visKort(Kort(slag: .feil, tittel: t("Fikk ikke gjort om talen til tekst"), tekst: feil.localizedDescription, sekunder: 6))
      return
    }
    var tekst = Self.settSammen(biter)
    if tekst.isEmpty {
      tilHvile()
      if o.hoyesteNivaa < 0.06 {
        visKort(Kort(slag: .hint, tittel: t("Hørte ingenting"), tekst: t("Er mikrofonen dempet, eller er feil mikrofon valgt?"), knapp: t("Innstillinger"), handling: "apne-innstillinger", sekunder: 5))
      }
      return
    }

    if o.kommando {
      utforKommando(o, instruks: tekst, fokus: fokus)
      return
    }

    var enter = false
    if i.trykkEnter {
      let uten = Rydding.erstatt(tekst, #"[\s,.]*(?:trykk enter|trykk på enter|press enter|hit enter)[.!]?\s*$"#, "", ufolsom: true)
      if uten != tekst, !uten.isEmpty {
        tekst = uten
        enter = true
      }
    }

    var oppsett = Ryddeoppsett(i, kategori: fokus.kategori)
    if fokus.erKI {
      // KI-prat og terminaler: skriv det som ble sagt, uten å pynte på tonen.
      oppsett.stil = .formell
    }
    if Appkategorier.erEnLinje(fokus.buntID) { oppsett.avsnitt = false }
    tekst = Rydding.fullfor(tekst, oppsett, tips: tips)
    guard !tekst.isEmpty else {
      tilHvile()
      return
    }
    sisteTekst = tekst

    let ut = Innliming.tilpass(tekst, til: fokus, mellomromEtter: i.mellomromEtter)
    var limt = false
    if let testUtgang {
      testUtgang(ut)
      limt = true
    } else if let limBareNaar, !limBareNaar() {
      logg("Innliming hoppet over av testen")
      limt = true
    } else if fokus.sikkertFelt {
      Innliming.kopier(tekst)
    } else {
      limt = Innliming.limInn(ut, fokus: fokus, trykkEnter: enter)
      // Retter du et ord like etterpå, spør Fonem om det skal inn i ordboka.
      if limt, !enter { Ordlaering.folg(limt: ut, fokus: fokus) }
    }
    lagre(o, tekst: tekst, raa: raa.joined(separator: " "), fokus: fokus)
    tilHvile()
    if !limt {
      visKort(Kort(tittel: t("Fant ikke noe tekstfelt"), tekst: t("Teksten er kopiert. Lim den inn med ⌘V."), sekunder: 6))
    }
  }

  /// Setter bitene sammen til én tekst. Der en bit sluttet midt i en setning,
  /// fortsetter neste med liten bokstav.
  static func settSammen(_ biter: [String]) -> String {
    var ut = ""
    for bit in biter {
      var b = bit.trimmingCharacters(in: .whitespaces)
      guard !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
      if ut.isEmpty {
        ut = b
        continue
      }
      let slutt = ut.trimmingCharacters(in: .whitespaces).last ?? "."
      if !".!?…:\n".contains(slutt), let forste = b.first, forste.isUppercase {
        let ord = String(b.prefix(while: { $0.isLetter }))
        if Innliming.smaaord.contains(ord.lowercased()), ord != "I" { b = forste.lowercased() + b.dropFirst() }
      }
      ut += (ut.hasSuffix("\n") || b.hasPrefix("\n")) ? b : " " + b
    }
    return ut.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func lagre(_ o: Okt, tekst: String, raa: String, fokus: Fokus, app: String? = nil) {
    let i = o.innstillinger
    let sek = Double(o.lyd.count) / Double(Self.rate)
    var rad = Historikkrad()
    rad.id = o.id
    rad.tekst = tekst
    rad.raa = raa
    rad.app = app ?? fokus.appnavn
    rad.sekunder = sek
    rad.ord = Rydding.antallOrd(tekst)
    rad.behandlingMs = Int(Date().timeIntervalSince(o.behandlingFra ?? Date()) * 1000)
    rad.kategori = fokus.erKI ? "ki" : fokus.kategori.rawValue
    rad.harLyd = i.lagreHistorikk && i.lagreLyd

    if i.lagreHistorikk {
      Lager.historikk.endre { h in
        h.insert(rad, at: 0)
        if h.count > 4000 { h.removeLast(h.count - 4000) }
      }
      if i.lagreLyd {
        let lyd = o.lyd
        let id = o.id
        DispatchQueue.global(qos: .utility).async { Opptakslager.lagre(lyd, id: id) }
      }
    }
    Lager.statistikk.endre { s in
      let n = Statistikk.nokkel(rad.tid)
      var d = s.dager[n] ?? Statistikk.Dag()
      d.ord += rad.ord
      d.sekunder += rad.sekunder
      d.antall += 1
      s.dager[n] = d
      if !rad.app.isEmpty { s.apper[rad.app, default: 0] += rad.ord }
      s.kategorier[rad.kategori, default: 0] += rad.ord
    }
    vedFerdig?(rad)
  }

  // MARK: Kommandomodus

  private func utforKommando(_ o: Okt, instruks: String, fokus: Fokus) {
    guard Sprakmodell.tilgjengelig else {
      tilHvile()
      Lydeffekter.delt.spill(.feil)
      visKort(Kort(slag: .feil, tittel: t("Kommandomodus trenger Apple Intelligence"), tekst: t("Språkmodellen på Macen er ikke klar (\(Sprakmodell.status))."), sekunder: 7))
      return
    }
    let sprak = o.innstillinger.sprak
    func kjor(_ markert: String?) {
      Task.detached(priority: .userInitiated) {
        let svar = await Sprakmodell.utfor(instruks: instruks, tekst: markert, sprak: sprak)
        await MainActor.run {
          let `self` = Diktering.delt
          guard self.okt === o, !o.erAvbrutt else { return }
          self.tregMelding?.cancel()
          guard let svar else {
            self.tilHvile()
            Lydeffekter.delt.spill(.feil)
            self.visKort(Kort(slag: .feil, tittel: t("Fikk ikke utført det"), tekst: t("Prøv igjen med en kortere instruks."), sekunder: 5))
            return
          }
          self.sisteTekst = svar
          var limt = false
          if fokus.sikkertFelt { Innliming.kopier(svar) } else { limt = Innliming.limInn(svar, fokus: fokus) }
          self.lagre(o, tekst: svar, raa: instruks, fokus: fokus, app: fokus.appnavn.isEmpty ? "Kommando" : fokus.appnavn)
          self.tilHvile()
          if !limt { self.visKort(Kort(tittel: t("Fant ikke noe tekstfelt"), tekst: t("Svaret er kopiert. Lim det inn med ⌘V."), sekunder: 6)) }
        }
      }
    }
    if let m = fokus.markert, !m.isEmpty {
      kjor(m)
    } else if fokus.kjentTekstfelt != false, !fokus.sikkertFelt, fokus.foran == nil {
      // Appen oppgir ikke markeringen selv (nettapper): hent den med ⌘C.
      Innliming.kopierMarkering { kjor($0) }
    } else {
      kjor(nil)
    }
  }

  // MARK: Finpuss (⌥ 1)

  /// Retter skrivefeil og tegnsetting i teksten som er markert. Ordene dine blir stående.
  func finpuss() {
    guard fase == .hvile else { return }
    let i = Lager.innstillinger.verdi
    guard i.finpuss else { return }
    guard Sprakmodell.tilgjengelig else {
      Lydeffekter.delt.spill(.feil)
      visKort(Kort(slag: .feil, tittel: t("Finpuss trenger Apple Intelligence"), tekst: t("Språkmodellen på Macen er ikke klar (\(Sprakmodell.status))."), sekunder: 7))
      return
    }
    let o = Okt(innstillinger: i)
    o.behandlingFra = Date()
    okt = o
    fase = .behandler
    kommandomodus = true
    hurtigtast.settOktAktiv(true)
    vedEndring?()

    DispatchQueue.global(qos: .userInitiated).async {
      let fokus = Innliming.fokus()
      DispatchQueue.main.async {
        guard self.okt === o, !o.erAvbrutt else { return }
        if fokus.sikkertFelt {
          self.tilHvile()
          return
        }
        if let m = fokus.markert, !m.isEmpty {
          self.finpuss(o, m, fokus)
        } else if fokus.kjentTekstfelt != false, fokus.foran == nil {
          // Appen oppgir ikke markeringen selv (nettapper): hent den med ⌘C.
          Innliming.kopierMarkering { self.finpuss(o, $0, fokus) }
        } else {
          self.finpuss(o, nil, fokus)
        }
      }
    }
  }

  private func finpuss(_ o: Okt, _ markert: String?, _ fokus: Fokus) {
    guard okt === o, !o.erAvbrutt else { return }
    guard let markert, markert.contains(where: { $0.isLetter }) else {
      tilHvile()
      visKort(Kort(slag: .hint, tittel: t("Marker teksten først"), tekst: t("Marker det du vil pusse, og trykk ⌥ 1."), sekunder: 4))
      return
    }
    guard Rydding.antallOrd(markert) <= Finpuss.maksOrd else {
      tilHvile()
      visKort(Kort(slag: .hint, tittel: t("For mye tekst på én gang"), tekst: t("Finpuss tar opptil \(Finpuss.maksOrd) ord. Marker en mindre del."), sekunder: 5))
      return
    }
    let sprak = o.innstillinger.sprak
    Task.detached(priority: .userInitiated) {
      let svar = await Finpuss.kjor(markert, sprak: sprak)
      await MainActor.run {
        let `self` = Diktering.delt
        guard self.okt === o, !o.erAvbrutt else { return }
        guard let svar else {
          self.tilHvile()
          Lydeffekter.delt.spill(.feil)
          self.visKort(Kort(slag: .feil, tittel: t("Fikk ikke pusset teksten"), tekst: t("Språkmodellen svarte ikke. Prøv igjen."), sekunder: 5))
          return
        }
        guard svar.tekst != markert else {
          self.tilHvile()
          self.visKort(Kort(tittel: t("Ingenting å rette"), tekst: svar.avvist > 0 ? t("Forslaget endret på ordene dine og ble forkastet.") : "", sekunder: 3))
          return
        }
        let limt = Innliming.limInn(svar.tekst, fokus: fokus)
        self.tilHvile()
        if limt {
          self.visKort(Kort(tittel: t("Finpusset"), tekst: t("⌘Z angrer."), sekunder: 2.4))
        } else {
          self.visKort(Kort(tittel: t("Fant ikke noe tekstfelt"), tekst: t("Den pussede teksten er kopiert. Lim den inn med ⌘V."), sekunder: 6))
        }
      }
    }
  }

  // MARK: Avbryt og angre

  private func avbryt(stille: Bool) {
    guard let o = okt else { return }
    let varFase = fase
    o.settAvbrutt()
    Talemotor.delt.avbryt()
    tappVenter?.cancel()
    tappVenter = nil
    tregMelding?.cancel()
    tregMelding = nil
    Systemlyd.gjenopprett()
    let handsfri = o.handsfri
    let ferdigLyd = o.lyd
    tilHvile()
    if !stille, o.startlydSpilt || varFase == .behandler { Lydeffekter.delt.spill(.avbrutt) }

    lydko.async { [weak self] in
      guard let self else { return }
      // Rett etter «slipp» kan opptaket ennå ligge i opptakeren: hent det derfra, så «Angre» virker.
      let lyd = varFase == .behandler && !ferdigLyd.isEmpty ? ferdigLyd : self.opptaker.stopp()
      guard !stille, lyd.count > Self.rate * 8 / 10 else { return }
      DispatchQueue.main.async {
        guard self.fase == .hvile else { return }
        self.avbrutt = (lyd, handsfri)
        self.visKort(Kort(tittel: t("Diktering avbrutt"), knapp: t("Angre"), handling: "angre", sekunder: 4))
      }
    }
  }

  /// Knappen i kortet «Diktering avbrutt»: gjør om opptaket likevel.
  private func angre() {
    guard fase == .hvile, let a = avbrutt else { return }
    avbrutt = nil
    behandleOpptak(a.lyd)
  }

  /// Kjører et ferdig opptak gjennom hele løpet og limer inn.
  private func behandleOpptak(_ lyd: [Float]) {
    let i = Lager.innstillinger.verdi
    let ny = Okt(innstillinger: i)
    okt = ny
    fase = .behandler
    ny.behandlingFra = Date()
    ny.hoyesteNivaa = 1
    hurtigtast.settOktAktiv(true)
    vedEndring?()
    DispatchQueue.global(qos: .userInitiated).async { ny.settFokus(Innliming.fokus()) }
    for bit in Self.delOpp(lyd) { koBit(ny, lyd: bit, til: 0) }
    ny.kuttet = lyd.count
    opptakFerdig(ny, lyd)
  }

  /// Deler et langt opptak i biter på under et halvt minutt, kuttet der det er stillest.
  static func delOpp(_ lyd: [Float]) -> [[Float]] {
    var biter: [[Float]] = []
    var fra = 0
    while lyd.count - fra > 28 * rate {
      let a = fra + 20 * rate
      let kutt = a + roligstePunkt(Array(lyd[a..<(fra + 28 * rate)]))
      biter.append(Array(lyd[fra..<kutt]))
      fra = kutt
    }
    if fra < lyd.count { biter.append(Array(lyd[fra...])) }
    return biter
  }

  private func tilHvile() {
    takt?.invalidate()
    takt = nil
    okt = nil
    fase = .hvile
    kommandomodus = false
    hurtigtast.settOktAktiv(false)
    vedEndring?()
  }

  // MARK: Kort og knapper

  func visKort(_ k: Kort?) { vedKort?(k) }

  /// Knappene i kortene.
  func utfor(_ handling: String) {
    switch handling {
    case "angre": angre()
    case "laer-ord": Ordlaering.godta()
    case "apne-mikrofon": Tillatelser.apne(.mikrofon)
    case "apne-modell": vedApne?("innstillinger")
    case "apne-innstillinger": vedApne?("innstillinger")
    case "apne": vedApne?("hjem")
    default: _ = Moter.utfor(handling, apne: vedApne)
    }
  }

  // MARK: Siste diktering

  var harSiste: Bool { !sisteTekst.isEmpty }

  func limInnSiste() {
    guard fase == .hvile else { return }
    guard !sisteTekst.isEmpty else {
      visKort(Kort(slag: .hint, tittel: t("Ingen diktering å lime inn ennå"), sekunder: 2.5))
      return
    }
    let tekst = sisteTekst
    let mellomrom = Lager.innstillinger.verdi.mellomromEtter
    DispatchQueue.global(qos: .userInitiated).async {
      let fokus = Innliming.fokus()
      DispatchQueue.main.async {
        let ut = Innliming.tilpass(tekst, til: fokus, mellomromEtter: mellomrom)
        if fokus.sikkertFelt || !Innliming.limInn(ut, fokus: fokus) {
          Innliming.kopier(tekst)
          self.visKort(Kort(tittel: t("Fant ikke noe tekstfelt"), tekst: t("Teksten er kopiert. Lim den inn med ⌘V."), sekunder: 5))
        }
      }
    }
  }

  // MARK: Historikk: prøv på nytt, spill av

  private var spiller: AVAudioPlayer?

  /// Kjører et lagret opptak på nytt med dagens innstillinger og oppdaterer raden.
  func provIgjen(_ id: String, ferdig: @escaping (Historikkrad?) -> Void) {
    guard Opptakslager.finnes(id) else { ferdig(nil); return }
    let i = Lager.innstillinger.verdi
    Task.detached(priority: .userInitiated) {
      guard let lyd = try? Lydfil.les(Opptakslager.sti(id)), !lyd.isEmpty else {
        await MainActor.run { ferdig(nil) }
        return
      }
      let o = Okt(innstillinger: i)
      let gammel = Lager.historikk.verdi.first { $0.id == id }
      let kategori = Appkategori(rawValue: gammel?.kategori ?? "") ?? .annet
      o.settKategori(kategori, ki: gammel?.kategori == "ki")
      for bit in Self.delOpp(lyd) { await Self.behandleBit(o, bit) }
      let (biter, raa, _) = o.resultat
      var oppsett = Ryddeoppsett(i, kategori: kategori)
      if gammel?.kategori == "ki" { oppsett.stil = .formell }
      let samlet = Self.settSammen(biter)
      let tekst = Rydding.fullfor(samlet, oppsett, tips: await Rydding.avsnittstips(samlet, oppsett))
      await MainActor.run {
        guard !tekst.isEmpty else { ferdig(nil); return }
        var ny: Historikkrad?
        Lager.historikk.endre { h in
          guard let n = h.firstIndex(where: { $0.id == id }) else { return }
          h[n].tekst = tekst
          h[n].raa = raa.joined(separator: " ")
          h[n].ord = Rydding.antallOrd(tekst)
          ny = h[n]
        }
        ferdig(ny)
      }
    }
  }

  /// Spiller av et lagret opptak. Returnerer false når det ikke finnes lenger.
  @discardableResult
  func spillAv(_ id: String) -> Bool {
    spiller?.stop()
    guard Opptakslager.finnes(id), let s = try? AVAudioPlayer(contentsOf: Opptakslager.sti(id)) else { return false }
    spiller = s
    s.play()
    return true
  }

  func stoppAvspilling() {
    spiller?.stop()
    spiller = nil
  }

  private static func ryddOpptak() {
    let fjernet = Set(Opptakslager.ryddGamle())
    // Rader der opptaket er borte, skal ikke tilby avspilling.
    let rader = Lager.historikk.verdi
    let mangler = rader.filter { $0.harLyd && !Opptakslager.finnes($0.id) }.map(\.id)
    guard !fjernet.isEmpty || !mangler.isEmpty else { return }
    let borte = fjernet.union(mangler)
    Lager.historikk.endre { h in
      for n in h.indices where borte.contains(h[n].id) { h[n].harLyd = false }
    }
  }

  // MARK: Mikrofontest (innføringen og innstillingene)

  private let testopptaker = Opptaker()
  private var testtakt: Timer?
  var vedTestnivaa: ((Float) -> Void)?

  func startMikrofontest() {
    guard fase == .hvile, Tillatelser.harMikrofon else { return }
    stoppMikrofontest()
    let uid = Lager.innstillinger.verdi.mikrofon
    lydko.async { [weak self] in
      guard let self else { return }
      do { try self.testopptaker.start(enhetUID: uid) } catch { logg("Mikrofontest: \(error.localizedDescription)") }
    }
    let startet = Date()
    testtakt = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.vedTestnivaa?(self.testopptaker.lydnivaa)
      if Date().timeIntervalSince(startet) > 90 { self.stoppMikrofontest() }
    }
    if let testtakt { RunLoop.main.add(testtakt, forMode: .common) }
  }

  func stoppMikrofontest() {
    guard testtakt != nil else { return }
    testtakt?.invalidate()
    testtakt = nil
    vedTestnivaa?(0)
    lydko.async { [weak self] in self?.testopptaker.stopp() }
  }

  func avslutt() {
    takt?.invalidate()
    tilgangsvakt?.invalidate()
    hurtigtast.stopp()
    Systemlyd.gjenopprett()
    lydko.sync {
      opptaker.stopp()
      testopptaker.stopp()
    }
  }
}

// MARK: - Én diktering

/// Det som hører til én diktering. Bitene fylles inn av arbeidskjeden, resten
/// eies av hovedtråden.
final class Okt: @unchecked Sendable {
  let id = UUID().uuidString
  let startet = Date()
  let innstillinger: Innstillinger
  let ordbok: [Ordbokoppforing]

  // Bare hovedtråden.
  var handsfri = false
  var handsfriFra: Date?
  var mikrofonKlar: Date?
  var startlydSpilt = false
  var varslet = false
  var kuttet = 0
  var hoyesteNivaa: Float = 0
  var behandlingFra: Date?
  var lyd: [Float] = []
  var kjede: Task<Void, Never>?

  private let las = NSLock()
  private var _kommando = false
  private var _avbrutt = false
  private var _biter: [String] = []
  private var _raa: [String] = []
  private var _feil: Error?
  private var _kategori: Appkategori = .annet
  private var _ki = false

  init(innstillinger: Innstillinger) {
    self.innstillinger = innstillinger
    ordbok = Lager.ordbok.verdi
  }

  var kommando: Bool {
    get { las.lock(); defer { las.unlock() }; return _kommando }
    set { las.lock(); _kommando = newValue; las.unlock() }
  }
  var erAvbrutt: Bool { las.lock(); defer { las.unlock() }; return _avbrutt }
  func settAvbrutt() { las.lock(); _avbrutt = true; las.unlock() }
  func settFeil(_ e: Error) { las.lock(); _feil = e; las.unlock() }
  func settFokus(_ f: Fokus) { settKategori(f.kategori, ki: f.erKI) }
  func settKategori(_ k: Appkategori, ki: Bool) { las.lock(); _kategori = k; _ki = ki; las.unlock() }

  func leggTil(raa: String, ryddet: String) {
    las.lock()
    _raa.append(raa)
    if !ryddet.isEmpty { _biter.append(ryddet) }
    las.unlock()
  }

  var raaSaLangt: String { las.lock(); defer { las.unlock() }; return _raa.joined(separator: " ") }
  var resultat: ([String], [String], Error?) { las.lock(); defer { las.unlock() }; return (_biter, _raa, _feil) }

  /// Oppsettet for å rydde én bit. Tonen legges på til slutt, når hele teksten er satt sammen.
  var oppsettForBit: Ryddeoppsett {
    las.lock()
    let k = _kategori
    let ki = _ki
    las.unlock()
    var o = Ryddeoppsett(innstillinger, kategori: k)
    o.ordbok = ordbok
    // KI-prat og terminaler får teksten slik den ble sagt, bare lett ryddet.
    if ki, o.nivaa == .smart { o.nivaa = .lett }
    return o
  }
}
