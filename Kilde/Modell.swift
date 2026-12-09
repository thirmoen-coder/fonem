import AppKit
import SwiftUI
import UniformTypeIdentifiers

// ============================================================
//  Det vinduet viser, og det vinduet kan gjøre.
//
//  Én modell speiler appens tilstand (innstillinger, tillatelser,
//  historikk, tall) og tar imot alt brukeren gjør i vinduet.
//  Visningene leser herfra og kaller metodene her; ingenting i
//  visningene snakker direkte med lageret.
//
//  (Appen bygges uten Xcode. Da finnes ikke makroen bak @State,
//  så all tilstand ligger i ObservableObject-klasser.)
// ============================================================

struct Modellstatus: Equatable, Identifiable {
  var info: Modellinfo
  var installert: Bool
  var valgt: Bool
  var id: String { info.id }
}

struct Beskjed: Equatable {
  var id = UUID()
  var tekst: String
  var feil = false
}

/// Tallene på Hjem og Innsikt, regnet ut fra tellerne appen fører.
struct Nokkeltall: Equatable {
  var ord = 0
  var sekunder = 0.0
  var antall = 0
  var idagOrd = 0
  var idagAntall = 0
  var rekke = 0
  var ordPerMin = 0.0
  var spartSek = 0.0
  var aktiveDager = 0

  init(_ s: Statistikk = Statistikk()) {
    for d in s.dager.values {
      ord += d.ord
      sekunder += d.sekunder
      antall += d.antall
      if d.antall > 0 { aktiveDager += 1 }
    }
    let kalender = Calendar.current
    var dag = Date()
    if let idag = s.dager[Statistikk.nokkel(dag)] {
      idagOrd = idag.ord
      idagAntall = idag.antall
    } else {
      // Dagen har ikke begynt: rekka regnes fra i går.
      dag = kalender.date(byAdding: .day, value: -1, to: dag) ?? dag
    }
    while s.dager[Statistikk.nokkel(dag)] != nil {
      rekke += 1
      guard let forrige = kalender.date(byAdding: .day, value: -1, to: dag) else { break }
      dag = forrige
    }
    ordPerMin = sekunder >= 20 ? Double(ord) / (sekunder / 60) : 0
    // Spart tid: det samme skrevet på tastatur i 40 ord i minuttet.
    spartSek = max(0, Double(ord) / 40 * 60 - sekunder)
  }
}

/// Skjemaet for et ord i ordboka.
final class Ordskjema: ObservableObject {
  @Published var apent = false
  @Published var id = ""
  @Published var ord = ""
  @Published var erstatter = ""
  @Published var feil = ""
}

/// Skjemaet for en snarvei.
final class Snarveiskjema: ObservableObject {
  @Published var apent = false
  @Published var id = ""
  @Published var utloser = ""
  @Published var tekst = ""
  @Published var feil = ""
}

/// Utslaget fra mikrofonen mens den testes. Egen klasse, så bare måleren tegnes på nytt.
final class Lydmaler: ObservableObject {
  @Published var nivaa: Double = 0
  @Published var paa = false
}

final class Appmodell: ObservableObject {
  static let delt = Appmodell()

  // MARK: Navigasjon og det som bare gjelder vinduet

  @Published var side: String? = "hjem"
  @Published var fane = "generelt"
  @Published var sok = ""
  @Published var antallVist = 60
  @Published var spenn = "30d"
  @Published var stilkategori = "personlig"
  @Published var innforingssteg = 0
  /// Under utvikling: vis innføringen selv om den er fullført.
  @Published var tvingInnforing = false
  @Published var provetekst = ""
  @Published var proveVirket = false
  @Published var fangerTast = false
  @Published var beskjed: Beskjed?
  @Published var raaVist: Set<String> = []
  @Published var spiller: String?
  @Published var opptatt: String?
  @Published var slettRad: Historikkrad?
  @Published var moter: [Motenotat] = []
  @Published var moteAktivt: String?
  @Published var moteSekunder = 0
  @Published var moteAvslutter = false
  @Published var moteHorerAndre = false
  @Published var apentMote: String?
  @Published var slettMote: Motenotat?
  @Published var skriverSammendrag: String?
  @Published var sporSlettAlt = false
  @Published var valgtSoyle: String?

  let ordskjema = Ordskjema()
  let snarveiskjema = Snarveiskjema()
  let maler = Lydmaler()

  // MARK: Speilet av appen

  @Published var i = Lager.innstillinger.verdi
  @Published var hurtigtast = "fn"
  @Published var fase: Diktering.Fase = .hvile
  @Published var mikrofon = "ikke-spurt"
  @Published var tilgjengelighet = false
  /// Brukeren har bedt om Tilgjengelighet i denne økten uten at den kom på plass. Da vises «Rett opp».
  @Published var tilgangForsokt = false
  @Published var lytter = false
  @Published var modeller: [Modellstatus] = []
  @Published var mikrofoner: [Lydenhet] = []
  @Published var standardMikrofon = ""
  @Published var sprakmodellKlar = false
  @Published var sprakmodellStatus = ""
  @Published var konkurrenter: [String] = []
  @Published var fnBruk: Int?
  @Published var pilleSkjult = false
  @Published var nedlasting: String?
  @Published var nedlastingAndel: Double = 0
  @Published var nedlastingsfeil: String?
  @Published var statistikk = Statistikk()
  @Published var tall = Nokkeltall()
  @Published var rader: [Historikkrad] = []
  @Published var antallRader = 0
  @Published var ordbok: [Ordbokoppforing] = []
  @Published var snarveier: [Tekstsnarvei] = []

  /// Bare til skjermbilder under utvikling, og bare med testdata (FONEM_DATA): navnet i hilsenen.
  /// Da vises også tillatelsene som gitt, og hilsenen er alltid «God morgen».
  static let demonavn: String? = {
    let miljo = ProcessInfo.processInfo.environment
    return miljo["FONEM_DATA"] != nil ? miljo["FONEM_DEMONAVN"] : nil
  }()

  let fornavn = Appmodell.demonavn ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
  let versjon = App.versjon

  private var beskjedklokke: DispatchWorkItem?
  private var spilleklokke: DispatchWorkItem?
  private var styrkeklokke: DispatchWorkItem?

  private init() { oppdater() }

  /// Setter en verdi bare når den er ny, så vinduet ikke tegnes på nytt uten grunn.
  private func ny<T: Equatable>(_ sti: ReferenceWritableKeyPath<Appmodell, T>, _ verdi: T) {
    if self[keyPath: sti] != verdi { self[keyPath: sti] = verdi }
  }

  // MARK: Oppdatering

  /// Henter alt på nytt fra appen.
  func oppdater() {
    oppdaterStatus()
    let s = Lager.statistikk.verdi
    if s != statistikk {
      statistikk = s
      tall = Nokkeltall(s)
    } else if tall.idagOrd > 0, s.dager[Statistikk.nokkel(Date())] == nil {
      tall = Nokkeltall(s)  // Døgnet har snudd siden sist.
    }
    let alle = Lager.historikk.verdi
    ny(\.antallRader, alle.count)
    ny(\.rader, Array(alle.prefix(1000)))
    ny(\.ordbok, Lager.ordbok.verdi)
    ny(\.snarveier, Lager.snarveier.verdi)
  }

  /// Det som kan endre seg utenfor appen: tillatelser, mikrofoner, andre apper.
  func oppdaterStatus() {
    let inn = Lager.innstillinger.verdi
    ny(\.i, inn)
    ny(\.hurtigtast, Hurtigtast.visning(inn))
    ny(\.fase, Diktering.delt.fase)
    ny(\.moter, Lager.moter.verdi)
    ny(\.skriverSammendrag, Moter.skriverSammendrag)
    ny(\.moteAktivt, Moteopptak.delt.aktivID)
    ny(\.moteSekunder, Int(Moteopptak.delt.sekunder))
    ny(\.moteAvslutter, Moteopptak.delt.avslutter)
    ny(\.moteHorerAndre, Moteopptak.delt.horerAndre)
    let demo = Appmodell.demonavn != nil
    ny(\.mikrofon, demo ? "gitt" : Tillatelser.mikrofon)
    ny(\.tilgjengelighet, demo || Tillatelser.harTilgjengelighet)
    ny(\.lytter, demo || Diktering.delt.hurtigtastKjorer)
    ny(\.modeller, Modellkatalog.alle.map { Modellstatus(info: $0, installert: Modellkatalog.erInstallert($0), valgt: $0.id == inn.modell) })
    ny(\.mikrofoner, Lydenheter.innganger())
    ny(\.standardMikrofon, Lydenheter.standardInngang()?.navn ?? "")
    ny(\.sprakmodellKlar, Sprakmodell.tilgjengelig)
    ny(\.sprakmodellStatus, Sprakmodell.status)
    ny(\.konkurrenter, Tillatelser.konkurrenter)
    ny(\.fnBruk, Tillatelser.fnBruk)
    ny(\.pilleSkjult, Overlay.delt.erSkjult)
    let n = Modellnedlasting.delt
    ny(\.nedlasting, n.aktiv)
    ny(\.nedlastingAndel, n.aktiv == nil ? 0 : n.andel)
    ny(\.nedlastingsfeil, n.feil)
    if fase != .hvile, maler.paa { stoppMikrofontest() }
  }

  func nyFase() {
    ny(\.fase, Diktering.delt.fase)
    if fase != .hvile, maler.paa { stoppMikrofontest() }
  }

  /// En diktering er ferdig og lagret.
  func nyRad(_ rad: Historikkrad) {
    if !i.innforingFerdig { proveVirket = true }
    oppdater()
  }

  // MARK: Avledet

  var valgtModell: Modellstatus? { modeller.first { $0.valgt } }
  var modellKlar: Bool { modeller.contains { $0.valgt && $0.installert } }
  var manglerMikrofon: Bool { mikrofon != "gitt" }
  /// Emojivelgeren kan dukke opp: sperren er av, eller macOS tok ikke imot valget.
  var fnVarsel: Bool { i.hurtigtast == .fn && fnBruk != 0 }
  /// Fonem har selv slått av emojivelgeren på fn i macOS.
  var fnSperret: Bool { i.hurtigtast == .fn && i.sperrEmoji && fnBruk == 0 && Fnsperre.sattAvAppen }

  /// Det sidefeltet sier nederst: er appen klar, lytter den, mangler noe?
  var status: (tone: Color, tekst: String, tast: Bool) {
    switch fase {
    case .tarOpp, .handsfri: return (Farger.opptak, t("Lytter …"), false)
    case .behandler: return (Farger.opptak, t("Skriver …"), false)
    case .hvile: break
    }
    if manglerMikrofon || !tilgjengelighet { return (Farger.varsel, t("Mangler tillatelser"), false) }
    if !modellKlar { return (Farger.varsel, t("Mangler talemodell"), false) }
    if !lytter { return (Farger.varsel, t("Hurtigtasten lytter ikke"), false) }
    return (Farger.god, t("Klar. Hold"), true)
  }

  var treff: [Historikkrad] {
    let q = sok.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return rader }
    return rader.filter { $0.tekst.lowercased().contains(q) || $0.app.lowercased().contains(q) }
  }

  var ordtreff: [Ordbokoppforing] {
    let q = sok.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return ordbok }
    return ordbok.filter { $0.ord.lowercased().contains(q) || $0.erstatter.lowercased().contains(q) }
  }

  // MARK: Beskjeder

  func si(_ tekst: String, feil: Bool = false) {
    beskjedklokke?.cancel()
    let b = Beskjed(tekst: tekst, feil: feil)
    withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) { beskjed = b }
    let lukk = DispatchWorkItem { [weak self] in
      guard let self, self.beskjed?.id == b.id else { return }
      withAnimation(.easeOut(duration: 0.22)) { self.beskjed = nil }
    }
    beskjedklokke = lukk
    DispatchQueue.main.asyncAfter(deadline: .now() + (feil ? 5.2 : 2.2), execute: lukk)
  }

  // MARK: Innstillinger

  func sett(_ endring: (inout Innstillinger) -> Void) {
    let gammel = Lager.innstillinger.verdi
    var endret = gammel
    endring(&endret)
    guard endret != gammel else { return }
    Lager.innstillinger.endre { $0 = endret }
    Appen.innstillingerEndret(fra: gammel, til: endret)
  }

  /// En binding rett til ett felt i innstillingene.
  func felt<T>(_ sti: WritableKeyPath<Innstillinger, T>) -> Binding<T> {
    Binding(get: { self.i[keyPath: sti] }, set: { ny in self.sett { $0[keyPath: sti] = ny } })
  }

  /// Lydstyrken lagres først når glidebryteren har stått stille et øyeblikk.
  var lydstyrke: Binding<Double> {
    Binding(
      get: { self.i.lydstyrke },
      set: { ny in
        self.i.lydstyrke = ny
        self.styrkeklokke?.cancel()
        let lagre = DispatchWorkItem { self.sett { $0.lydstyrke = ny } }
        self.styrkeklokke = lagre
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: lagre)
      })
  }

  func gaTil(_ ny: String) {
    if side != ny {
      sok = ""
      antallVist = 60
      side = ny
    }
  }

  // MARK: Historikk

  func kopier(_ r: Historikkrad) {
    Innliming.kopier(r.tekst)
    si(t("Kopiert"))
  }

  func vekslRaa(_ id: String) {
    if raaVist.contains(id) { raaVist.remove(id) } else { raaVist.insert(id) }
  }

  func spill(_ r: Historikkrad) {
    spilleklokke?.cancel()
    if spiller == r.id {
      spiller = nil
      Diktering.delt.stoppAvspilling()
      return
    }
    guard Diktering.delt.spillAv(r.id) else {
      si(t("Opptaket finnes ikke lenger."), feil: true)
      Lager.historikk.endre { liste in
        if let n = liste.firstIndex(where: { $0.id == r.id }) { liste[n].harLyd = false }
      }
      oppdater()
      return
    }
    spiller = r.id
    let ferdig = DispatchWorkItem { [weak self] in
      if self?.spiller == r.id { self?.spiller = nil }
    }
    spilleklokke = ferdig
    DispatchQueue.main.asyncAfter(deadline: .now() + max(1, r.sekunder) + 0.4, execute: ferdig)
  }

  func provIgjen(_ r: Historikkrad) {
    guard opptatt == nil else { return }
    opptatt = r.id
    Diktering.delt.provIgjen(r.id) { [weak self] rad in
      DispatchQueue.main.async {
        guard let self else { return }
        self.opptatt = nil
        self.oppdater()
        if rad != nil {
          self.si(t("Transkribert på nytt"))
        } else {
          self.si(t("Opptaket finnes ikke lenger, eller det var ingen tale i det."), feil: true)
        }
      }
    }
  }

  // MARK: Møter

  func startMote() {
    let samtale = Samtalevakt.delt.aktiv
    _ = Moteopptak.delt.start(app: samtale?.app ?? "", fraSamtale: samtale != nil)
    oppdaterStatus()
  }

  func stoppMote() {
    Moteopptak.delt.stopp()
    oppdaterStatus()
  }

  func lagSammendrag(_ n: Motenotat) {
    guard Sprakmodell.tilgjengelig else {
      si(t("Språkmodellen på Macen er ikke klar"), feil: true)
      return
    }
    Moter.lagSammendrag(n) { [weak self] ok in
      if !ok { self?.si(t("Fant ingen hovedpunkter"), feil: true) }
    }
    oppdaterStatus()
  }

  func kopier(_ n: Motenotat) {
    Innliming.kopier(Moter.somTekst(n))
    si(t("Kopiert"))
  }

  func slett(_ n: Motenotat) {
    Lager.moter.endre { $0.removeAll { $0.id == n.id } }
    if apentMote == n.id { apentMote = nil }
    oppdaterStatus()
  }

  func slett(_ r: Historikkrad) {
    if spiller == r.id {
      Diktering.delt.stoppAvspilling()
      spiller = nil
    }
    Lager.historikk.endre { $0.removeAll { $0.id == r.id } }
    Opptakslager.slett(r.id)
    oppdater()
  }

  func slettHistorikk(ogsaTall: Bool) {
    Diktering.delt.stoppAvspilling()
    spiller = nil
    Lager.historikk.endre { $0.removeAll() }
    Opptakslager.slettAlle()
    if ogsaTall { Lager.statistikk.endre { $0 = Statistikk() } }
    oppdater()
    si(t("Historikken er slettet"))
  }

  // MARK: Ordbok

  func apneOrd(_ o: Ordbokoppforing? = nil) {
    let s = ordskjema
    s.id = o?.id ?? ""
    s.ord = o?.ord ?? ""
    s.erstatter = o?.erstatter ?? ""
    s.feil = ""
    s.apent = true
  }

  func lagreOrd() {
    let s = ordskjema
    let ord = s.ord.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !ord.isEmpty else { s.feil = t("Skriv ordet først."); return }
    guard ord.count <= 60 else { s.feil = t("Ordet må ha mellom 1 og 60 tegn."); return }
    let erstatter = s.erstatter.trimmingCharacters(in: .whitespacesAndNewlines)
    let id = s.id
    Lager.ordbok.endre { liste in
      if let n = liste.firstIndex(where: { $0.id == id }) {
        liste[n].ord = ord
        liste[n].erstatter = erstatter
      } else if let n = liste.firstIndex(where: { $0.ord.lowercased() == ord.lowercased() }) {
        liste[n].ord = ord
        if !erstatter.isEmpty { liste[n].erstatter = erstatter }
      } else {
        liste.insert(Ordbokoppforing(ord: ord, erstatter: erstatter), at: 0)
      }
    }
    s.apent = false
    oppdater()
  }

  /// Henter ord fra en CSV-fil: ordet først på linja, feilhøringene etter.
  func importerOrd() {
    let panel = NSOpenPanel()
    panel.title = t("Importer ord")
    panel.message = t("Velg en CSV- eller tekstfil. Én linje per ord: ordet først, så feilhøringene, skilt med komma.")
    panel.prompt = t("Importer")
    panel.allowedContentTypes = [.commaSeparatedText, .plainText, .tabSeparatedText]
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard let data = try? Data(contentsOf: url), data.count <= Ordimport.maksByte else {
      si(t("Fila kunne ikke leses, eller den er over 3 MB"), feil: true)
      return
    }
    guard let tekst = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: .isoLatin1) else {
      si(t("Fila er ikke en tekstfil"), feil: true)
      return
    }
    let rader = Ordimport.les(tekst)
    guard !rader.isEmpty else {
      si(t("Fant ingen ord i fila"), feil: true)
      return
    }
    var resultat = (nye: 0, utvidet: 0)
    Lager.ordbok.endre { resultat = Ordimport.flett(&$0, rader) }
    oppdater()
    if resultat.nye == 0, resultat.utvidet == 0 {
      si(t("Alle ordene i fila fantes fra før"))
    } else {
      var deler: [String] = []
      if resultat.nye > 0 { deler.append(t("\(resultat.nye) nye ord")) }
      if resultat.utvidet > 0 { deler.append(t("\(resultat.utvidet) fikk flere feilhøringer")) }
      si(t("Importert: \(deler.joined(separator: ", "))"))
    }
  }

  func eksporterOrd() {
    let panel = NSSavePanel()
    panel.title = t("Eksporter ordboka")
    panel.nameFieldStringValue = t("Fonem-ordbok.csv")
    panel.allowedContentTypes = [.commaSeparatedText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try Ordimport.skriv(Lager.ordbok.verdi).write(to: url, atomically: true, encoding: .utf8)
      si(t("Ordboka er lagret som CSV"))
    } catch {
      si(t("Kunne ikke lagre fila"), feil: true)
    }
  }

  func slettOrd(_ o: Ordbokoppforing) {
    Lager.ordbok.endre { $0.removeAll { $0.id == o.id } }
    oppdater()
    si(t("Fjernet «\(o.ord)»"))
  }

  // MARK: Snarveier

  func apneSnarvei(_ v: Tekstsnarvei? = nil) {
    let s = snarveiskjema
    s.id = v?.id ?? ""
    s.utloser = v?.utloser ?? ""
    s.tekst = v?.tekst ?? ""
    s.feil = ""
    s.apent = true
  }

  func lagreSnarvei() {
    let s = snarveiskjema
    let utloser = s.utloser.trimmingCharacters(in: .whitespacesAndNewlines)
    let innhold = s.tekst.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !utloser.isEmpty, !innhold.isEmpty else { s.feil = t("Fyll ut begge feltene."); return }
    guard utloser.count <= 60 else { s.feil = t("Det du sier, må ha mellom 1 og 60 tegn."); return }
    guard innhold.count <= 4000 else { s.feil = t("Teksten må ha mellom 1 og 4000 tegn."); return }
    let id = s.id
    var finnes = false
    Lager.snarveier.endre { liste in
      if liste.contains(where: { $0.id != id && $0.utloser.lowercased() == utloser.lowercased() }) {
        finnes = true
        return
      }
      if let n = liste.firstIndex(where: { $0.id == id }) {
        liste[n].utloser = utloser
        liste[n].tekst = innhold
      } else {
        liste.insert(Tekstsnarvei(utloser: utloser, tekst: innhold), at: 0)
      }
    }
    if finnes {
      s.feil = t("Du har alt en snarvei for «\(utloser)».")
      return
    }
    s.apent = false
    oppdater()
  }

  func slettSnarvei(_ v: Tekstsnarvei) {
    Lager.snarveier.endre { $0.removeAll { $0.id == v.id } }
    oppdater()
    si(t("Fjernet «\(v.utloser)»"))
  }

  // MARK: Tillatelser og system

  func beOmMikrofon() {
    Tillatelser.beOmMikrofon { _ in Appen.tilstandEndret() }
  }

  func beOmTilgjengelighet() {
    Tillatelser.beOmTilgjengelighet()
    tilgangForsokt = true
  }

  /// Bryteren står på, men macOS knytter den til en eldre utgave av appen: fjern oppføringen og spør på nytt.
  func rettOppTilgjengelighet() {
    Tillatelser.nullstillTilgjengelighet()
    tilgangForsokt = true
  }

  /// Brukeren har bedt om å avslutte en annen dikteringsapp som lytter på samme tast.
  func avslutt(app navn: String) {
    for app in NSWorkspace.shared.runningApplications where app.localizedName == navn && app.bundleIdentifier != Bundle.main.bundleIdentifier {
      app.terminate()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { Appen.tilstandEndret() }
  }

  func visPille() {
    Overlay.delt.visIgjen()
    oppdaterStatus()
  }

  func visMappe() { NSWorkspace.shared.open(Stier.stotte) }

  // MARK: Modeller

  func lastNed(_ id: String) {
    Modellnedlasting.delt.start(id)
    oppdaterStatus()
  }

  func avbrytNedlasting() {
    Modellnedlasting.delt.avbryt()
    oppdaterStatus()
  }

  func slettModell(_ id: String) {
    guard let m = Modellkatalog.finn(id) else { return }
    guard Lager.innstillinger.verdi.modell != id else {
      si(t("Velg en annen modell før du sletter denne."), feil: true)
      return
    }
    try? FileManager.default.removeItem(at: Modellkatalog.sti(m))
    oppdaterStatus()
  }

  // MARK: Talespråket

  /// Velger talespråk i innføringen, og med det modellen som passer: Nasjonalbibliotekets for norsk,
  /// den flerspråklige for alt annet. En modell som alt er lastet ned og kan språket, beholdes.
  func velgTalesprak(_ kode: String) {
    sett {
      $0.sprak = kode
      let valgt = Modellkatalog.finn($0.modell)
      let kanSpraket = valgt.map { Talesprak.erNorsk(kode) || !$0.norsk } ?? false
      let installert = valgt.map(Modellkatalog.erInstallert) ?? false
      if !(kanSpraket && installert) { $0.modell = Talesprak.anbefaltModell(kode) }
    }
  }

  // MARK: Språket i appen

  /// Språket appen skal stå på etter neste oppstart: «nb» eller «en».
  var onsketAppsprak: String {
    i.appsprak == "nb" || i.appsprak == "en" ? i.appsprak : (Sprak.systemetErNorsk ? "nb" : "en")
  }

  /// Avslutter og åpner appen igjen, så et nytt språk tas i bruk.
  func startPaaNytt() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "sleep 0.8; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
    try? p.run()
    NSApp.terminate(nil)
  }

  // MARK: Hurtigtast

  func fangTast() {
    guard tilgjengelighet else {
      si(t("Slå på Tilgjengelighet for Fonem først."), feil: true)
      return
    }
    Diktering.delt.hurtigtast.startFangst()
    fangerTast = Diktering.delt.hurtigtastKjorer
  }

  func avbrytFangst() {
    guard fangerTast else { return }
    fangerTast = false
    Diktering.delt.hurtigtast.stoppFangst()
  }

  /// Hurtigtastlytteren har fanget en kombinasjon (eller fangsten ble avbrutt).
  func fanget(_ h: Hurtigtast.Hendelse) {
    fangerTast = false
    if case .fanget(let kode, let flagg, let valg, let visning) = h {
      sett {
        $0.hurtigtast = valg
        $0.egenTastekode = kode
        $0.egneModifikatorer = flagg
        $0.egenVisning = visning
      }
    }
  }

  // MARK: Mikrofontest

  func vekslMikrofontest() {
    if maler.paa {
      stoppMikrofontest()
      return
    }
    guard !manglerMikrofon else {
      si(t("Fonem har ikke tilgang til mikrofonen."), feil: true)
      return
    }
    maler.nivaa = 0
    maler.paa = true
    Diktering.delt.startMikrofontest()
  }

  func stoppMikrofontest() {
    guard maler.paa else { return }
    maler.paa = false
    maler.nivaa = 0
    Diktering.delt.stoppMikrofontest()
  }

  func testnivaa(_ n: Float) {
    guard maler.paa else { return }
    // Faller rolig, så utslaget er lett å se.
    maler.nivaa = max(Double(n), maler.nivaa * 0.86)
  }

  func provLyd() { Lydeffekter.delt.spill(.start) }

  // MARK: Innføringen

  func innforingFerdig() {
    provetekst = ""
    proveVirket = false
    innforingssteg = 0
    side = "hjem"
    sett { $0.innforingFerdig = true }
  }

  func visInnforing() {
    innforingssteg = 0
    proveVirket = false
    provetekst = ""
    sett { $0.innforingFerdig = false }
  }

  /// Vinduet lukkes: det som bare lever mens det er åpent, stoppes.
  func vinduLukket() {
    avbrytFangst()
    stoppMikrofontest()
    if spiller != nil {
      Diktering.delt.stoppAvspilling()
      spiller = nil
    }
  }
}

// MARK: - Farger og tall

enum Farger {
  static let aksent = Color(red: 0.96, green: 0.52, blue: 0.24)
  static let god = Color(red: 0.42, green: 0.86, blue: 0.56)
  static let varsel = Color(red: 1, green: 0.72, blue: 0.3)
  static let opptak = Color(red: 1, green: 0.42, blue: 0.36)
}

enum Tekst {
  private static let tallformat: NumberFormatter = {
    let f = NumberFormatter()
    f.locale = Sprak.locale
    f.numberStyle = .decimal
    f.maximumFractionDigits = 0
    return f
  }()

  static func tall(_ n: Int) -> String { tallformat.string(from: NSNumber(value: n)) ?? "\(n)" }
  static func tall(_ n: Double) -> String { tall(Int(n.rounded())) }

  /// «2 t 14 min», «38 min», «45 s».
  static func varighet(_ sekunder: Double) -> String {
    if sekunder < 60 { return t("\(Int(sekunder.rounded())) s") }
    let min = Int((sekunder / 60).rounded())
    if min < 60 { return t("\(min) min") }
    let timer = min / 60
    let rest = min % 60
    return rest > 0 ? t("\(timer) t \(rest) min") : t("\(timer) t")
  }

  static func storrelse(_ mb: Int) -> String {
    if mb >= 1000 {
      let f = NumberFormatter()
      f.locale = Sprak.locale
      f.maximumFractionDigits = 1
      return (f.string(from: NSNumber(value: Double(mb) / 1000)) ?? "\(mb / 1000)") + " GB"
    }
    return tall(mb) + " MB"
  }

  static func storForbokstav(_ s: String) -> String {
    guard let forste = s.first else { return s }
    // «macOS» og «iPhone» skrives som de er.
    if let ord = s.split(separator: " ").first, ord.dropFirst().contains(where: \.isUppercase) { return s }
    return forste.uppercased() + s.dropFirst()
  }

  private static func format(_ mal: String) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Sprak.locale
    f.setLocalizedDateFormatFromTemplate(mal)
    return f
  }

  static let klokke: DateFormatter = {
    let f = DateFormatter()
    f.locale = Sprak.locale
    if Sprak.erNorsk {
      f.dateFormat = "HH:mm"
    } else {
      f.dateStyle = .none
      f.timeStyle = .short
    }
    return f
  }()
  static let dagLang = format("EEEEdMMMM")
  static let dagLangAar = format("EEEEdMMMMy")
  static let dagKort = format("dMMM")

  static func dagnavn(_ d: Date) -> String {
    let k = Calendar.current
    if k.isDateInToday(d) { return t("I dag") }
    if k.isDateInYesterday(d) { return t("I går") }
    let sammeAar = k.component(.year, from: d) == k.component(.year, from: Date())
    return storForbokstav((sammeAar ? dagLang : dagLangAar).string(from: d))
  }

  /// Appnavnet i historikken og statistikken. Fonems egne flater lagres med norsk navn og vises på språket appen står på.
  static func appnavn(_ lagret: String) -> String {
    switch lagret {
    case "Notatblokk": return t("Notatblokk")
    case "Kommando": return t("Kommando")
    default: return lagret
    }
  }

  static func hilsen(_ navn: String) -> String {
    let time = Appmodell.demonavn != nil ? 8 : Calendar.current.component(.hour, from: Date())
    let h = time < 5 ? t("God natt") : time < 10 ? t("God morgen") : time < 18 ? t("Hei") : t("God kveld")
    return navn.isEmpty ? h : "\(h), \(navn)"
  }
}
