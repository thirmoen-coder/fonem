import AppKit
import Foundation

// ============================================================
//  Møtenotater: Fonem merker når en samtale starter (Zoom, Teams,
//  Meet, FaceTime, WhatsApp …), spør om du vil ta notat, og skriver
//  ned det som blir sagt — din mikrofon som «Meg», lyden fra Macen
//  som «Andre». Lyden lagres aldri, og teksten blir på maskinen.
// ============================================================

struct Motelinje: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var t: Double = 0            // sekunder fra start
  var varighet: Double = 0
  var hvem: String = "meg"     // «meg» eller «andre»
  var tekst: String = ""
}

struct Motenotat: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var startet: Date = Date()
  var sekunder: Double = 0
  var app: String = ""         // «Zoom», «Chrome» … tom når du startet selv
  var linjer: [Motelinje] = []
  var ferdig: Bool = false
  var sammendrag: String? = nil   // hovedpunkter: replikker valgt av språkmodellen på Macen, gjengitt ordrett
}

// MARK: - Samtalevakt

/// Følger med på hvilke apper som bruker mikrofonen. Leser ingen lyd.
final class Samtalevakt: @unchecked Sendable {
  static let delt = Samtalevakt()

  struct Samtale: Equatable {
    var app: String
    var nettleser: Bool
  }
  enum Hendelse: Equatable { case ingen, startet(Samtale), sluttet }

  /// Apper det ringes i. Hjelpeprosesser har samme start på bunt-ID-en.
  private static let kjente: [(start: String, navn: String, nettleser: Bool)] = [
    ("us.zoom.xos", "Zoom", false), ("com.microsoft.teams", "Teams", false), ("com.apple.FaceTime", "FaceTime", false),
    ("com.apple.avconferenced", "FaceTime", false), ("net.whatsapp.WhatsApp", "WhatsApp", false),
    ("com.tinyspeck.slackmacgap", "Slack", false),
    ("com.cisco.webexmeetingsapp", "Webex", false), ("Cisco-Systems.Spark", "Webex", false), ("com.skype.skype", "Skype", false),
    ("com.facebook.archon", "Messenger", false), ("ru.keepcoder.Telegram", "Telegram", false),
    ("org.whispersystems.signal-desktop", "Signal", false),
    ("com.google.Chrome", "Chrome", true), ("com.apple.Safari", "Safari", true), ("com.apple.WebKit.GPU", "Safari", true),
    ("company.thebrowser.Browser", "Arc", true), ("company.thebrowser.dia", "Dia", true), ("com.microsoft.edgemac", "Edge", true),
    ("org.mozilla.firefox", "Firefox", true), ("com.brave.Browser", "Brave", true), ("app.zen-browser.zen", "Zen", true),
    ("com.operasoftware.Opera", "Opera", true), ("com.vivaldi.Vivaldi", "Vivaldi", true),
  ]

  /// Finner samtalen i en liste over lydprosesser. Egne apper for samtaler går foran nettlesere.
  static func finn(_ prosesser: [Lydprosesser.Prosess], egenPID: pid_t = getpid()) -> Samtale? {
    var nettleser: Samtale?
    for p in prosesser where p.brukerMikrofon && p.pid != egenPID {
      guard let k = kjente.first(where: { p.buntID.hasPrefix($0.start) }) else { continue }
      if !k.nettleser { return Samtale(app: k.navn, nettleser: false) }
      if nettleser == nil { nettleser = Samtale(app: k.navn, nettleser: true) }
    }
    return nettleser
  }

  private var kandidat: Samtale?
  private var sett = 0
  private var borte = 0
  private var varslet: Samtale?
  private let las = NSLock()
  private var klokke: DispatchSourceTimer?

  /// Samtalen som pågår nå (etter at den er varslet).
  var aktiv: Samtale? { las.lock(); defer { las.unlock() }; return varslet }

  var vedSamtale: ((Samtale) -> Void)?
  var vedSlutt: (() -> Void)?

  /// Én runde med det som ble funnet nå. En samtale må vare litt før den varsles
  /// (lenger i nettlesere, der mikrofonen også brukes til annet), og være borte litt før den er over.
  func runde(_ funnet: Samtale?) -> Hendelse {
    las.lock(); defer { las.unlock() }
    if varslet != nil {
      if funnet != nil {
        borte = 0
        return .ingen
      }
      borte += 1
      guard borte >= 4 else { return .ingen }
      varslet = nil
      kandidat = nil
      sett = 0
      return .sluttet
    }
    guard let funnet else {
      kandidat = nil
      sett = 0
      return .ingen
    }
    if funnet == kandidat { sett += 1 } else {
      kandidat = funnet
      sett = 1
    }
    guard sett >= (funnet.nettleser ? 4 : 2) else { return .ingen }
    varslet = funnet
    borte = 0
    return .startet(funnet)
  }

  func start() {
    guard klokke == nil else { return }
    let k = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "app.fonem.samtalevakt", qos: .utility))
    k.schedule(deadline: .now() + 3, repeating: 2.0, leeway: .milliseconds(300))
    k.setEventHandler { [weak self] in
      guard let self else { return }
      switch self.runde(Self.finn(Lydprosesser.alle())) {
      case .ingen: break
      case .startet(let s): DispatchQueue.main.async { self.vedSamtale?(s) }
      case .sluttet: DispatchQueue.main.async { self.vedSlutt?() }
      }
    }
    klokke = k
    k.resume()
  }

  func stopp() {
    klokke?.cancel()
    klokke = nil
  }
}

// MARK: - Opptak og tekst

final class Moteopptak: @unchecked Sendable {
  static let delt = Moteopptak()
  static let lengsteSekunder = 2.0 * 3600
  private static let feilsok = ProcessInfo.processInfo.environment["FONEM_FEILSOK"] != nil

  private final class Strom {
    let hvem: String
    var buffer: [Float] = []
    var forskyvning = 0        // punktprøver som alt er sendt videre
    var sisteTekst = ""
    var startet = false        // har levert lyd, og tidslinja er stilt etter klokka
    init(_ hvem: String) { self.hvem = hvem }
  }

  /// Mikrofonen til møtet. Egen opptaker, så du kan diktere samtidig.
  let mikrofon = Opptaker()
  private let system = Systemlydopptak()
  private let ko = DispatchQueue(label: "app.fonem.mote", qos: .userInitiated)
  private let las = NSLock()
  private var meg = Strom("meg")
  private var andre = Strom("andre")
  private var klokke: DispatchSourceTimer?
  private var kjede: Task<Void, Never>?
  private var innstillinger = Innstillinger()
  private var harSystemlyd = false
  private var hortSystemlyd = false
  private var varsletSystemlyd = false

  private var _id: String?
  private var _startet: Date?
  private var _avslutter = false
  private var _fraSamtale = false

  var aktivID: String? { las.lock(); defer { las.unlock() }; return _id }
  var gaar: Bool { aktivID != nil }
  var avslutter: Bool { las.lock(); defer { las.unlock() }; return _avslutter }
  var fraSamtale: Bool { las.lock(); defer { las.unlock() }; return _fraSamtale }
  var sekunder: Double { las.lock(); defer { las.unlock() }; return _startet.map { Date().timeIntervalSince($0) } ?? 0 }
  /// Sant når lyden fra Macen (de andre i samtalen) kommer inn.
  var horerAndre: Bool { las.lock(); defer { las.unlock() }; return hortSystemlyd }

  /// Til tester: hvor langt hver lydstrøm har kommet, i sekunder fra start.
  var mottatt: (meg: Double, andre: Double) {
    let r = Double(Talemotor.rate)
    return (Double(meg.forskyvning + meg.buffer.count) / r, Double(andre.forskyvning + andre.buffer.count) / r)
  }

  /// Kalles på hovedtråden når notatet har fått en ny linje eller opptaket har byttet tilstand.
  var vedEndring: (() -> Void)?

  // MARK: Start

  /// Starter et møtenotat. Kalles på hovedtråden.
  @discardableResult
  func start(app: String, fraSamtale: Bool = false) -> Bool {
    guard !gaar else { return false }
    let i = Lager.innstillinger.verdi
    guard Tillatelser.harMikrofon || mikrofon.testlyd != nil else {
      Diktering.delt.visKort(Kort(slag: .feil, tittel: t("Fonem har ikke tilgang til mikrofonen"), tekst: t("Slå den på i Systeminnstillinger."), knapp: t("Åpne"), handling: "apne-mikrofon", sekunder: 7))
      return false
    }
    guard let m = Modellkatalog.finn(i.modell), Modellkatalog.erInstallert(m) else {
      Diktering.delt.visKort(Kort(slag: .feil, tittel: t("Talemodellen er ikke lastet ned"), tekst: t("Hent den i Fonem før du tar møtenotat."), knapp: t("Åpne Fonem"), handling: "apne-modell", sekunder: 7))
      return false
    }
    let notat = Motenotat(app: app)
    Lager.moter.endre { $0.insert(notat, at: 0) }
    las.lock()
    _id = notat.id
    _startet = Date()
    _avslutter = false
    _fraSamtale = fraSamtale
    hortSystemlyd = false
    varsletSystemlyd = false
    innstillinger = i
    meg = Strom("meg")
    andre = Strom("andre")
    kjede = nil
    las.unlock()
    Talemotor.delt.varmOpp(i.modell, stotte: Sprakflett.stotte(for: i))

    ko.async { [weak self] in
      guard let self else { return }
      do {
        try self.mikrofon.start(enhetUID: i.mikrofon)
      } catch {
        self.forkast(notat.id)
        DispatchQueue.main.async {
          Diktering.delt.visKort(Kort(slag: .feil, tittel: t("Fikk ikke startet mikrofonen"), tekst: error.localizedDescription, sekunder: 7))
          self.vedEndring?()
        }
        return
      }
      do {
        try self.system.start()
        self.harSystemlyd = true
      } catch {
        self.harSystemlyd = false
        logg("Møtenotat uten lyd fra Macen: \(error.localizedDescription)")
      }
      let k = DispatchSource.makeTimerSource(queue: self.ko)
      k.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(100))
      k.setEventHandler { [weak self] in self?.tikk() }
      self.klokke = k
      k.resume()
    }
    vedEndring?()
    return true
  }

  private func forkast(_ id: String) {
    Lager.moter.endre { $0.removeAll { $0.id == id } }
    las.lock()
    _id = nil
    _startet = nil
    _avslutter = false
    las.unlock()
  }

  // MARK: Mens møtet går (på køen)

  private func hent(notat: String) {
    leggTil(meg, mikrofon.hentOgTom(), notat: notat)
    let s = system.hentOgTom()
    if !hortSystemlyd, s.contains(where: { $0 != 0 }) {
      las.lock()
      hortSystemlyd = true
      las.unlock()
    }
    leggTil(andre, s, notat: notat)
  }

  /// Legger ny lyd til en strøm. Har strømmen stått stille en stund (lydenheten leverte ingenting),
  /// flyttes tidslinja fram, så tidsstemplene fortsatt følger klokka.
  private func leggTil(_ s: Strom, _ ny: [Float], notat: String) {
    let ventet = Int(sekunder * Double(Talemotor.rate))
    let hull = ventet - (s.forskyvning + s.buffer.count + ny.count)
    if !s.startet {
      // Mikrofonen og lyden fra Macen kommer i gang til litt ulik tid: første levering stiller klokka.
      guard !ny.isEmpty else { return }
      s.startet = true
      s.forskyvning = max(0, ventet - ny.count)
      if Self.feilsok { logg("møte: \(s.hvem) første lyd, klokka \(ventet / 160) cs, fikk \(ny.count / 160) cs") }
    } else if hull > Talemotor.rate / 2 {
      if !s.buffer.isEmpty { send(s, til: s.buffer.count, notat: notat) }
      s.forskyvning += hull
    }
    s.buffer.append(contentsOf: ny)
  }

  private func tikk() {
    guard let id = aktivID, !avslutter else { return }
    hent(notat: id)
    for s in [andre, meg] {
      let n = s.buffer.count
      if let kutt = Diktering.kuttpunkt(antall: n, kuttet: 0, utsnitt: { Array(s.buffer[max(0, $0)..<n]) }) {
        send(s, til: min(max(kutt, 1), n), notat: id)
      }
    }
    let gatt = sekunder
    // Kommer det bare stillhet fra Macen mens en annen app spiller lyd, mangler tillatelsen.
    if !varsletSystemlyd, gatt > 20, !horerAndre, Lydprosesser.alle().contains(where: { $0.spillerLyd && $0.pid != getpid() }) {
      varsletSystemlyd = true
      DispatchQueue.main.async {
        Diktering.delt.visKort(Kort(slag: .hint, tittel: t("Fonem hører bare mikrofonen din"), tekst: t("Gi tilgang til systemlyd for å få med de andre i samtalen."), knapp: t("Åpne"), handling: "apne-systemlyd", sekunder: 9))
      }
    }
    if gatt >= Self.lengsteSekunder {
      DispatchQueue.main.async { self.stopp() }
    }
  }

  /// Sender de første `til` punktprøvene i en strøm til transkribering.
  private func send(_ s: Strom, til: Int, notat: String) {
    var lyd = Array(s.buffer[..<til])
    let start = s.forskyvning
    s.buffer.removeFirst(til)
    s.forskyvning += til
    guard Lydnivaa.harLyd(lyd) else { return }
    // Tidsstempelet skal vise når det ble sagt, ikke når biten begynte: stillheten foran tas bort.
    let ramme = Talemotor.rate / 50
    var forste = 0
    while forste + ramme <= lyd.count, Lydnivaa.rms(lyd[forste..<(forste + ramme)]) <= 0.012 { forste += ramme }
    let kutt = max(0, forste - Talemotor.rate * 3 / 10)
    if kutt > 0 { lyd.removeFirst(kutt) }
    let t0 = Double(start + kutt) / Double(Talemotor.rate)
    if Self.feilsok { logg("møte: \(s.hvem) sender \(til / 160) cs fra \(start / 160) cs, stillhet foran \(forste / 160) cs") }
    let forrige = kjede
    let i = innstillinger
    kjede = Task.detached(priority: .utility) { [weak self] in
      await forrige?.value
      await self?.behandle(lyd, strom: s, t0: t0, notat: notat, i)
    }
  }

  private func nullstill() {
    las.lock()
    _id = nil
    _startet = nil
    _avslutter = false
    _fraSamtale = false
    las.unlock()
  }

  private func siste(_ s: Strom) -> String { las.lock(); defer { las.unlock() }; return s.sisteTekst }
  private func settSiste(_ s: Strom, _ t: String) { las.lock(); s.sisteTekst = t; las.unlock() }

  private func behandle(_ lyd: [Float], strom s: Strom, t0: Double, notat: String, _ i: Innstillinger) async {
    let forrige = siste(s)
    let ledetekst = Ledetekst.bygg(ordbok: Lager.ordbok.verdi, forrige: forrige)
    guard let t = try? await Talemotor.delt.transkriberAsynk(
      lyd, modell: i.modell, sprak: i.sprak, ledetekst: ledetekst, stotte: Sprakflett.stotte(for: i)), t.harTale
    else { return }
    // Et møtenotat er et referat av det som ble sagt: bare lett rydding, aldri omskriving.
    var o = Ryddeoppsett(i, kategori: .annet)
    if o.nivaa == .smart { o.nivaa = .lett }
    o.snarveier = []
    o.avsnitt = false
    o.stil = .formell
    o.talekommandoer = false
    let tekst = Rydding.fullfor(await Rydding.ryddBit(t.tekst, o), o)
    guard !tekst.isEmpty else { return }
    settSiste(s, tekst)
    let linje = Motelinje(t: t0, varighet: Double(lyd.count) / Double(Talemotor.rate), hvem: s.hvem, tekst: tekst)
    Lager.moter.endre { liste in
      guard let n = liste.firstIndex(where: { $0.id == notat }) else { return }
      liste[n].linjer.append(linje)
      liste[n].linjer.sort { $0.t < $1.t }
      liste[n].linjer = Self.utenEkko(liste[n].linjer)
      liste[n].sekunder = max(liste[n].sekunder, linje.t + linje.varighet)
    }
    DispatchQueue.main.async { self.vedEndring?() }
  }

  /// Uten hodetelefoner fanger mikrofonen også de andre. Da kommer det samme to ganger:
  /// en «meg»-linje som nesten bare består av ord fra en «andre»-linje på samme tid, tas bort.
  static func utenEkko(_ linjer: [Motelinje]) -> [Motelinje] {
    func ord(_ s: String) -> [String] {
      s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init).filter { $0.count >= 3 }
    }
    return linjer.filter { l in
      guard l.hvem == "meg" else { return true }
      let mine = ord(l.tekst)
      guard mine.count >= 4 else { return true }
      var deres = Set<String>()
      for a in linjer where a.hvem == "andre" && a.t < l.t + l.varighet + 4 && a.t + a.varighet > l.t - 4 {
        deres.formUnion(ord(a.tekst))
      }
      guard !deres.isEmpty else { return true }
      let felles = mine.filter { deres.contains($0) }.count
      return Double(felles) / Double(mine.count) < 0.7
    }
  }

  // MARK: Stopp

  /// Stopper opptaket og gjør ferdig teksten. Kalles på hovedtråden.
  func stopp(ferdig: ((Motenotat?) -> Void)? = nil) {
    las.lock()
    guard let id = _id, !_avslutter else {
      las.unlock()
      ferdig?(nil)
      return
    }
    _avslutter = true
    las.unlock()
    vedEndring?()

    ko.async { [weak self] in
      guard let self else { return }
      self.klokke?.cancel()
      self.klokke = nil
      Thread.sleep(forTimeInterval: Diktering.hale)
      self.leggTil(self.meg, self.mikrofon.stopp(), notat: id)
      let s = self.system.hentOgTom()
      if s.contains(where: { $0 != 0 }) {
        self.las.lock()
        self.hortSystemlyd = true
        self.las.unlock()
      }
      self.leggTil(self.andre, s, notat: id)
      self.system.stopp()
      let varighet = self.sekunder
      for s in [self.andre, self.meg] where s.buffer.count >= Talemotor.rate / 2 {
        self.send(s, til: s.buffer.count, notat: id)
      }
      let siste = self.kjede
      Task.detached { [weak self] in
        await siste?.value
        guard let self else { return }
        var notat: Motenotat?
        Lager.moter.endre { liste in
          guard let n = liste.firstIndex(where: { $0.id == id }) else { return }
          liste[n].ferdig = true
          liste[n].sekunder = varighet
          if liste[n].linjer.isEmpty { liste.remove(at: n) } else { notat = liste[n] }
        }
        self.nullstill()
        let ferdigNotat = notat
        await MainActor.run {
          if ferdigNotat != nil {
            Diktering.delt.visKort(Kort(tittel: t("Møtenotatet er lagret"), tekst: t("Du finner det under Møter i Fonem."), knapp: t("Åpne"), handling: "apne-moter", sekunder: 7))
          } else {
            Diktering.delt.visKort(Kort(slag: .hint, tittel: t("Ingen tale i møtet"), tekst: t("Notatet ble ikke lagret."), sekunder: 4))
          }
          self.vedEndring?()
          ferdig?(ferdigNotat)
          if let n = ferdigNotat { Moter.lagSammendrag(n) }
        }
      }
    }
  }
}

// MARK: - Koblingen til resten av appen

enum Moter {
  /// Starter samtalevakta og kobler den til kortene.
  static func koble() {
    let vakt = Samtalevakt.delt
    vakt.vedSamtale = { s in tilby(s, forsok: 0) }
    vakt.vedSlutt = {
      // Et notat som ble startet fra en samtale, stopper når samtalen er over.
      if Moteopptak.delt.gaar, Moteopptak.delt.fraSamtale { Moteopptak.delt.stopp() }
    }
    vakt.start()
  }

  private static func tilby(_ s: Samtalevakt.Samtale, forsok: Int) {
    guard Lager.innstillinger.verdi.oppdagSamtaler, !Moteopptak.delt.gaar, Samtalevakt.delt.aktiv == s else { return }
    // Midt i en diktering venter spørsmålet til den er ferdig.
    if Diktering.delt.fase != .hvile, forsok < 10 {
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { tilby(s, forsok: forsok + 1) }
      return
    }
    let hvor = s.nettleser ? t("Samtale i \(s.app)?") : t("Samtale i \(s.app)")
    Diktering.delt.visKort(Kort(tittel: hvor, tekst: t("Vil du ta møtenotat? Alt blir på Macen."), knapp: t("Start"), handling: "start-mote", sekunder: 14))
  }

  /// Knappene i kortene som gjelder møter. Sant når handlingen ble tatt.
  static func utfor(_ handling: String, apne: ((String) -> Void)?) -> Bool {
    switch handling {
    case "start-mote":
      if Moteopptak.delt.start(app: Samtalevakt.delt.aktiv?.app ?? "", fraSamtale: Samtalevakt.delt.aktiv != nil) {
        Diktering.delt.visKort(Kort(tittel: t("Møtenotatet er i gang"), tekst: t("Stopp det fra menylinja eller under Møter i Fonem."), knapp: t("Åpne"), handling: "apne-moter", sekunder: 5))
      }
    case "apne-moter": apne?("moter")
    case "apne-systemlyd":
      if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(u) }
    default: return false
    }
    return true
  }

  /// Hvilket notat det skrives sammendrag til akkurat nå.
  private(set) static var skriverSammendrag: String?
  static var vedSammendrag: (() -> Void)?

  /// Finner hovedpunktene i bakgrunnen og lagrer dem på notatet. Utskriften røres ikke.
  static func lagSammendrag(_ n: Motenotat, ferdig: ((Bool) -> Void)? = nil) {
    guard skriverSammendrag == nil, Sprakmodell.tilgjengelig, Motesammendrag.kanLages(n) else {
      ferdig?(false)
      return
    }
    skriverSammendrag = n.id
    vedSammendrag?()
    let sprak = Lager.innstillinger.verdi.sprak
    Task.detached(priority: .utility) {
      let s = await Motesammendrag.lag(n, sprak: sprak)
      if let s, !s.isEmpty {
        Lager.moter.endre { liste in
          if let i = liste.firstIndex(where: { $0.id == n.id }) { liste[i].sammendrag = s }
        }
      }
      await MainActor.run {
        skriverSammendrag = nil
        vedSammendrag?()
        ferdig?(s?.isEmpty == false)
      }
    }
  }

  static func tid(_ sekunder: Double) -> String {
    let s = Int(sekunder.rounded(.down))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
  }

  static func varighet(_ sekunder: Double) -> String {
    let min = Int((sekunder / 60).rounded())
    if sekunder < 60 { return t("under ett minutt") }
    return min >= 60 ? t("\(min / 60) t \(min % 60) min") : t("\(min) min")
  }

  static func tittel(_ n: Motenotat) -> String {
    let f = DateFormatter()
    if Sprak.erNorsk {
      f.locale = Locale(identifier: "nb_NO")
      f.dateFormat = "d. MMMM 'kl.' HH.mm"  // språk: ok
    } else {
      f.locale = Sprak.locale
      f.setLocalizedDateFormatFromTemplate("dMMMMjmm")
    }
    return (n.app.isEmpty ? t("Møte") : n.app) + " · " + f.string(from: n.startet)
  }

  /// Hovedpunktene lagres med norske merkelapper («- Meg [00:12]: …», «Oppfølging:»). Her får de språket appen står på.
  static func visSammendrag(_ s: String) -> String {
    guard !Sprak.erNorsk else { return s }
    return s.components(separatedBy: "\n").map { l -> String in
      if l == "Oppfølging:" { return t("Oppfølging") + ":" }
      if l.hasPrefix("- Meg [") { return "- " + t("Meg") + l.dropFirst(5) }
      if l.hasPrefix("- Andre [") { return "- " + t("Andre") + l.dropFirst(7) }
      return l
    }.joined(separator: "\n")
  }

  /// Hele notatet som tekst, til kopiering.
  static func somTekst(_ n: Motenotat) -> String {
    var ut = tittel(n) + "\n"
    if let s = n.sammendrag, !s.isEmpty { ut += "\n" + t("Hovedpunkter") + "\n" + visSammendrag(s) + "\n\n" + t("Utskrift") }
    for l in n.linjer {
      ut += "\n[\(tid(l.t))] \(l.hvem == "meg" ? t("Meg") : t("Andre")): \(l.tekst)"
    }
    return ut
  }
}
