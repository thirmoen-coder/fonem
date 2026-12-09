import AppKit
import ApplicationServices

// ============================================================
//  Lær ord av rettelsene dine. Når du retter et ord rett etter
//  en diktering («klavio» → «Klaviyo»), spør Fonem om ordet skal
//  inn i ordboka. Ingenting legges til uten at du sier ja.
//
//  Fonem ser bare på feltet teksten ble limt inn i, i et halvt
//  minutt etterpå, og bare i apper som oppgir teksten sin.
//  Ingenting lagres før du trykker «Legg til».
// ============================================================

enum Ordlaering {
  struct Rettelse: Equatable {
    var hort: String      // det Fonem skrev
    var riktig: String    // det du rettet det til
  }

  private static let skilletegn = CharacterSet(charactersIn: ".,;:!?…()[]{}«»\"'“”‘’–—")

  private static func ord(_ s: String) -> [String] {
    s.split(whereSeparator: { $0.isWhitespace }).map { String($0).trimmingCharacters(in: skilletegn) }.filter { !$0.isEmpty }
  }

  /// Finner det som nå står der dikteringen ble limt inn, ut fra teksten som sto foran og etter.
  static func omraade(felt: String, foran: String, etter: String) -> String? {
    let f = String(foran.suffix(40)), e = String(etter.prefix(40))
    var start = felt.startIndex
    if !f.isEmpty {
      guard let r = felt.range(of: f, options: .backwards) else { return nil }
      start = r.upperBound
    }
    var slutt = felt.endIndex
    if !e.isEmpty {
      guard let r = felt.range(of: e, range: start..<felt.endIndex) else { return nil }
      slutt = r.lowerBound
    }
    return String(felt[start..<slutt])
  }

  /// Har du rettet ett ord i det som ble limt inn? Da er det en kandidat til ordboka.
  /// Alt annet (omskriving, ny tekst, flere endringer, tall, vanlige småord) gir nil.
  static func finnRettelse(limt: String, naa: String) -> Rettelse? {
    let l = ord(limt), x = ord(naa)
    guard l.count >= 1, !x.isEmpty, l != x else { return nil }
    var p = 0
    while p < l.count, p < x.count, l[p] == x[p] { p += 1 }
    guard p < l.count else { return nil }  // alt du limte inn står der: du har bare skrevet videre

    for (gamle, nye) in [(1, 1), (2, 1), (1, 2), (2, 2)] {
      guard p + gamle <= l.count, p + nye <= x.count else { continue }
      let rest = Array(l[(p + gamle)...])
      let etter = Array(x[(p + nye)...])
      // Resten av dikteringen må stå urørt. Det du har skrevet videre etterpå, er lov.
      guard etter.count >= rest.count, Array(etter.prefix(rest.count)) == rest else { continue }
      // Var det siste ordet som ble rettet, kan vi ikke skille rettelsen fra ny tekst hvis det står mer etter.
      if rest.isEmpty, etter.count > 0 { continue }
      let hort = l[p..<(p + gamle)].joined(separator: " ")
      let riktig = x[p..<(p + nye)].joined(separator: " ")
      guard godkjent(hort: hort, riktig: riktig, forst: p == 0 || setningsslutt(limt, forOrd: p)) else { return nil }
      return Rettelse(hort: hort, riktig: riktig)
    }
    return nil
  }

  /// Står ordet på plass `n` først i en setning?
  private static func setningsslutt(_ tekst: String, forOrd n: Int) -> Bool {
    let raa = tekst.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.trimmingCharacters(in: skilletegn).isEmpty }
    guard n > 0, n - 1 < raa.count, let siste = raa[n - 1].last else { return true }
    return ".!?:…".contains(siste)
  }

  private static func godkjent(hort: String, riktig: String, forst: Bool) -> Bool {
    guard hort != riktig, riktig.count >= 2, riktig.count <= 60, hort.count <= 60 else { return false }
    guard riktig.contains(where: { $0.isLetter }), hort.contains(where: { $0.isLetter }) else { return false }
    if riktig.contains(where: { $0.isNumber }) || hort.contains(where: { $0.isNumber }) { return false }
    let a = hort.lowercased().filter { $0.isLetter }, b = riktig.lowercased().filter { $0.isLetter }
    if a == b {
      // Bare store og små bokstaver (eller bindestrek og mellomrom) er endret: «vacova» → «Vacova», «va cova» → «Vacova».
      // Stor bokstav først i en setning er ikke et egennavn.
      if hort.lowercased() == riktig.lowercased(), forst { return false }
      return hort.lowercased() != riktig.lowercased() || riktig.contains(where: { $0.isUppercase })
    }
    // Vanlige småord rettes av grammatikk, ikke av ordboka («og» → «å»).
    if Innliming.smaaord.contains(hort.lowercased()) || Innliming.smaaord.contains(riktig.lowercased()) { return false }
    // Det må ligne på det som ble hørt. Et helt annet ord er en omskriving.
    let lengst = max(a.count, b.count)
    guard lengst >= 3 else { return false }
    return Double(Finpuss.avstand(a, b)) / Double(lengst) <= 0.5
  }

  /// Hva som skjer i ordboka. Er det Fonem skrev et ekte ord, legges bare det nye ordet til
  /// (så talemodellen kjenner det igjen). Er det ikke et ord, rettes det også til det nye heretter.
  static func erstatterOgsaa(_ r: Rettelse, gyldig: (String) -> Bool = Finpuss.gyldigOrd) -> Bool {
    let deler = r.hort.split(separator: " ").map(String.init)
    return deler.count > 1 || !deler.allSatisfy(gyldig)
  }

  /// Står ordet (med denne feilhøringen) alt i ordboka?
  static func kjent(_ r: Rettelse, i ordbok: [Ordbokoppforing]) -> Bool {
    guard let o = ordbok.first(where: { $0.ord.lowercased() == r.riktig.lowercased() }) else { return false }
    if o.ord != r.riktig { return false }
    let varianter = o.erstatter.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    return varianter.contains(r.hort.lowercased()) || !erstatterOgsaa(r)
  }

  @discardableResult
  static func leggTil(_ r: Rettelse, i liste: inout [Ordbokoppforing], erstatt: Bool) -> Ordbokoppforing {
    if let n = liste.firstIndex(where: { $0.ord.lowercased() == r.riktig.lowercased() }) {
      liste[n].ord = r.riktig
      var varianter = liste[n].erstatter.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      if erstatt, !varianter.contains(where: { $0.lowercased() == r.hort.lowercased() }), r.hort.lowercased() != r.riktig.lowercased() {
        varianter.append(r.hort)
        liste[n].erstatter = varianter.joined(separator: ", ")
      }
      return liste[n]
    }
    let ny = Ordbokoppforing(ord: r.riktig, erstatter: erstatt && r.hort.lowercased() != r.riktig.lowercased() ? r.hort : "")
    liste.insert(ny, at: 0)
    return ny
  }

  // MARK: Vakten etter en innliming

  private static var vakt = 0
  private(set) static var forslag: Rettelse?
  private static let ko = DispatchQueue(label: "app.fonem.ordlaering", qos: .utility)

  /// Kalles rett etter at en diktering er limt inn. Følger feltet i et halvt minutt.
  static func folg(limt: String, fokus: Fokus) {
    stopp()
    guard Lager.innstillinger.verdi.laerOrd, let foran = fokus.foran, !fokus.sikkertFelt, fokus.kjentTekstfelt == true else { return }
    let tekst = limt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard ord(tekst).count >= 1, tekst.count <= 4000 else { return }
    vakt += 1
    let denne = vakt
    let etter = fokus.etter ?? ""
    var forrige: String?
    var runde = 0
    func neste() {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
        guard denne == vakt, runde < 15 else { return }
        runde += 1
        guard Diktering.delt.fase == .hvile else { return }  // en ny diktering er i gang: denne er ferdig fulgt
        let notat = fokus.notatblokk
        let notattekst = notat ? Notatblokk.delt.tekst : nil
        if notat, !Notatblokk.delt.erSynlig { return }
        ko.async {
          let felt = notattekst ?? feltverdi(buntID: fokus.buntID)
          DispatchQueue.main.async {
            guard denne == vakt, let felt else { return }  // feltet er borte eller en annen app er foran
            defer { forrige = felt }
            // Først når teksten har stått stille i to sekunder, er du ferdig med å rette.
            guard felt == forrige, let naa = omraade(felt: felt, foran: foran, etter: etter),
              let r = finnRettelse(limt: tekst, naa: naa), !kjent(r, i: Lager.ordbok.verdi)
            else { neste(); return }
            foresla(r)
          }
        }
      }
    }
    neste()
  }

  static func stopp() {
    vakt += 1
  }

  private static func foresla(_ r: Rettelse) {
    forslag = r
    let erstatt = erstatterOgsaa(r)
    Diktering.delt.visKort(
      Kort(
        slag: .hint, tittel: t("Legg «\(r.riktig)» til i ordboka?"),
        tekst: erstatt ? t("Da blir «\(r.hort)» til «\(r.riktig)» heretter.") : t("Da kjenner Fonem igjen ordet neste gang."),
        knapp: t("Legg til"), handling: "laer-ord", sekunder: 9))
  }

  /// Knappen i kortet.
  static func godta() {
    guard let r = forslag else { return }
    forslag = nil
    let erstatt = erstatterOgsaa(r)
    Lager.ordbok.endre { leggTil(r, i: &$0, erstatt: erstatt) }
    Appmodell.delt.oppdater()
    Diktering.delt.visKort(Kort(tittel: t("«\(r.riktig)» ligger i ordboka"), sekunder: 2.4))
  }

  /// Teksten i feltet som har fokus, hvis appen foran fortsatt er den dikteringen gikk til.
  private static func feltverdi(buntID: String) -> String? {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == buntID else { return nil }
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(axApp, 0.25)
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    let felt = v as! AXUIElement
    AXUIElementSetMessagingTimeout(felt, 0.25)
    var underrolle: CFTypeRef?
    if AXUIElementCopyAttributeValue(felt, kAXSubroleAttribute as CFString, &underrolle) == .success, (underrolle as? String) == (kAXSecureTextFieldSubrole as String) { return nil }
    var antall: CFTypeRef?
    if AXUIElementCopyAttributeValue(felt, kAXNumberOfCharactersAttribute as CFString, &antall) == .success, let n = antall as? Int, n > 30_000 { return nil }
    var verdi: CFTypeRef?
    guard AXUIElementCopyAttributeValue(felt, kAXValueAttribute as CFString, &verdi) == .success, let s = verdi as? String, s.count <= 30_000 else { return nil }
    return s
  }
}
