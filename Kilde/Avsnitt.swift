import Foundation

// ============================================================
//  Avsnitt: deler lange dikteringer i avsnitt, slik at teksten
//  ikke kommer som én blokk. Ordene røres aldri. Det eneste som
//  skjer, er at mellomrommet mellom to setninger blir til en tom
//  linje. Rekkefølgen er alltid den taleren sa det i.
// ============================================================

enum Avsnittsdeler {

  /// Korte dikteringer står som ett avsnitt.
  static let minsteSetninger = 4
  static let minsteOrd = 55

  // MARK: Hele teksten

  /// Linjene som er lange nok til å deles: ikke lister, ikke linja foran en liste.
  static func langeLinjer(_ tekst: String) -> [String] {
    let linjer = tekst.components(separatedBy: "\n")
    var ut: [String] = []
    for (n, linje) in linjer.enumerated() where kanDeles(linjer, n) {
      let s = setninger(linje)
      if s.count >= minsteSetninger, s.reduce(0, { $0 + Rydding.antallOrd($1) }) >= minsteOrd { ut.append(linje) }
    }
    return ut
  }

  private static func kanDeles(_ linjer: [String], _ n: Int) -> Bool {
    let liste = #"^\s*(?:\d+[.)]|[-•])\s"#
    if Rydding.finnes(linjer[n], liste) { return false }
    if n + 1 < linjer.count, Rydding.finnes(linjer[n + 1], liste) { return false }
    return !linjer[n].trimmingCharacters(in: .whitespaces).isEmpty
  }

  /// Deler hver lange linje i avsnitt. Linjeskift taleren selv ba om, og lister, står urørt.
  /// `tips` er språkmodellens forslag til hvor et nytt tema starter (per linje), når den er spurt.
  static func del(_ tekst: String, tips: [String: Set<Int>] = [:]) -> String {
    let linjer = tekst.components(separatedBy: "\n")
    var ut: [String] = []
    for (n, linje) in linjer.enumerated() {
      if !kanDeles(linjer, n) {
        ut.append(linje)
        continue
      }
      let s = setninger(linje)
      let start = brudd(s, tips: tips[linje])
      guard start.count > 1 else {
        ut.append(linje)
        continue
      }
      var avsnitt: [String] = []
      for (k, fra) in start.enumerated() {
        let til = k + 1 < start.count ? start[k + 1] : s.count
        avsnitt.append(s[fra..<til].joined(separator: " "))
      }
      ut.append(avsnitt.joined(separator: "\n\n"))
    }
    let ny = ut.joined(separator: "\n")
    // Sperren: er noe annet enn blanke tegn endret, brukes teksten som den var.
    return sammeTegn(tekst, ny) ? ny : tekst
  }

  /// Sant når to tekster er like når alle blanke tegn er tatt bort.
  static func sammeTegn(_ a: String, _ b: String) -> Bool {
    a.filter { !$0.isWhitespace } == b.filter { !$0.isWhitespace }
  }

  /// Sant når to tekster har de samme bokstavene og tallene i samme rekkefølge (store og små regnes likt).
  static func sammeOrd(_ a: String, _ b: String) -> Bool {
    func ren(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
    return ren(a) == ren(b)
  }

  // MARK: Setninger

  private static let forkortelser: Set<String> = [
    "f.eks.", "bl.a.", "dvs.", "ca.", "kl.", "nr.", "evt.", "inkl.", "ekskl.", "mrd.", "mill.", "tlf.", "pga.", "mht.", "ift.",
    "jf.", "o.l.", "m.m.", "mv.", "m.a.o.", "t.o.m.", "f.o.m.", "st.", "gt.", "vs.", "etc.", "e.g.", "i.e.", "mr.", "mrs.", "ms.",
    "dr.", "prof.", "no.", "approx.", "inc.", "ltd.", "co.",
  ]

  /// Deler én linje i setninger. Forkortelser og forbokstaver deler ikke.
  static func setninger(_ linje: String) -> [String] {
    let ns = linje as NSString
    guard let re = try? NSRegularExpression(pattern: #"[.!?…]+["»”)]*\s+(?=["«“(]*[\p{Lu}\d])"#) else { return [linje] }
    var ut: [String] = []
    var pos = 0
    for m in re.matches(in: linje, range: NSRange(location: 0, length: ns.length)) {
      let til = m.range.location + m.range.length
      let hittil = ns.substring(with: NSRange(location: pos, length: til - pos)).trimmingCharacters(in: .whitespaces)
      let sisteOrd = (hittil.split(separator: " ").last.map(String.init) ?? "").lowercased()
      let bare = sisteOrd.trimmingCharacters(in: CharacterSet(charactersIn: "\"»”)(«“"))
      if forkortelser.contains(bare) { continue }
      // «J. K. Rowling»: en enkelt bokstav med punktum er en forbokstav.
      if bare.count == 2, bare.hasSuffix("."), bare.first?.isLetter == true { continue }
      if !hittil.isEmpty { ut.append(hittil) }
      pos = til
    }
    let rest = ns.substring(from: pos).trimmingCharacters(in: .whitespaces)
    if !rest.isEmpty { ut.append(rest) }
    return ut
  }

  // MARK: Hvor avsnittene starter

  /// Slik starter en setning som tar opp noe nytt.
  private static let nyttTema = [
    "når det gjelder", "når det kommer til", "angående", "apropos", "i tillegg", "videre", "dessuten", "til slutt", "til sist",
    "avslutningsvis", "for det første", "for det andre", "for det tredje", "det andre", "det neste", "neste punkt", "neste ting",
    "en annen ting", "et annet punkt", "en ting til", "en siste ting", "så til", "over til", "ellers", "oppsummert", "kort sagt",
    "alt i alt", "uansett", "på den andre siden", "på den annen side", "samtidig", "først og fremst", "med tanke på", "så har vi",
    "så er det", "det andre jeg", "det siste", "og så",
    "regarding", "as for", "in addition", "additionally", "furthermore", "moreover", "next", "finally", "lastly", "secondly",
    "thirdly", "another thing", "one more thing", "moving on", "on the other hand", "anyway", "in summary", "to sum up",
    "overall", "first of all", "also",
  ]
  /// Slik starter en setning som henger på den forrige.
  private static let fortsetter = [
    "og", "men", "så", "derfor", "dermed", "fordi", "for", "altså", "likevel", "da", "i så fall", "det vil si", "dvs", "eller",
    "and", "but", "so", "because", "therefore", "then", "which", "or",
  ]
  private static let viserTilbake = [
    "det", "den", "dette", "disse", "de", "han", "hun", "dem", "der", "her", "slik", "sånn",
    "it", "this", "that", "these", "those", "they", "he", "she",
  ]
  private static let stoppord: Set<String> = [
    "jeg", "vi", "du", "dere", "de", "det", "den", "dette", "disse", "han", "hun", "som", "at", "og", "men", "eller", "for", "fordi",
    "med", "uten", "til", "fra", "på", "av", "om", "ved", "hos", "etter", "før", "over", "under", "mellom", "mot", "en", "et", "ei",
    "er", "var", "har", "hadde", "blir", "ble", "vil", "skal", "skulle", "kan", "kunne", "må", "måtte", "bør", "burde", "ikke",
    "også", "bare", "veldig", "litt", "mye", "mer", "mest", "noe", "noen", "alle", "alt", "hver", "når", "hvor", "hva", "hvem",
    "hvordan", "hvorfor", "her", "der", "nå", "da", "så", "slik", "sånn", "være", "vært", "gjøre", "gjør", "gjort", "få", "får",
    "fikk", "ha", "si", "sier", "sa", "tror", "synes", "mener", "kanskje", "egentlig", "faktisk", "altså", "sin", "sitt", "sine",
    "min", "mitt", "mine", "vår", "vårt", "våre", "din", "ditt", "dine", "seg", "oss", "meg", "deg", "dem", "the", "and", "but",
    "that", "this", "with", "from", "have", "has", "had", "will", "would", "should", "could", "there", "their", "they", "them",
    "what", "when", "where", "which", "about", "into", "than", "then", "also", "just", "very", "some", "more", "been", "were",
    "your", "yours", "ours", "like", "really", "think",
  ]

  private static func ord(_ s: String) -> [String] {
    s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
  }

  private static func starterMed(_ setning: String, _ fraser: [String]) -> Bool {
    let o = ord(String(setning.prefix(60)))
    for f in fraser {
      let fo = f.split(separator: " ").map(String.init)
      if o.count >= fo.count, Array(o.prefix(fo.count)) == fo { return true }
    }
    return false
  }

  /// Innholdsordene i en setning, kuttet til stammen, så «leveransen» og «leveranser» teller som samme ord.
  private static func stammer(_ s: String) -> Set<String> {
    var ut = Set<String>()
    for o in ord(s) where o.count >= 4 && !stoppord.contains(o) { ut.insert(String(o.prefix(5))) }
    return ut
  }

  /// Hvor godt det passer å starte et nytt avsnitt foran setning nr. `i`.
  static func poeng(_ s: [String], foran i: Int) -> Double {
    var p = 0.0
    if starterMed(s[i], nyttTema) {
      p += 3.0
    } else if starterMed(s[i], fortsetter) {
      p -= 3.0
    } else if starterMed(s[i], viserTilbake) {
      p -= 1.2
    } else if ord(s[i]).prefix(5).contains(where: { $0 == "også" || $0 == "also" }) {
      // «Nettsiden trenger også …»: taleren legger til en ny sak.
      p += 1.5
    }
    // Deler setningene foran og bak få ord, har taleren trolig byttet tema.
    let foran = s[max(0, i - 2)..<i].reduce(into: Set<String>()) { $0.formUnion(stammer($1)) }
    let bak = s[i..<min(s.count, i + 2)].reduce(into: Set<String>()) { $0.formUnion(stammer($1)) }
    if !foran.isEmpty, !bak.isEmpty {
      let likhet = Double(foran.intersection(bak).count) / Double(min(foran.count, bak.count))
      p += max(-1.5, min(1.2, (0.35 - likhet) * 4))
    }
    // Et spørsmål hører sammen med svaret eller utdypingen som følger.
    if s[i - 1].hasSuffix("?") { p -= 0.8 }
    return p
  }

  /// Hva et avsnitt «koster»: rundt 55 ord er best, veldig korte og veldig lange er dårligst.
  private static func kostnad(ord w: Int, setninger k: Int) -> Double {
    var c = pow(Double(w - 55) / 38, 2)
    if w > 95 { c += Double(w - 95) / 12 }
    if w < 28 { c += 0.8 }
    if k == 1, w < 22 { c += 2.5 }
    return c
  }

  /// Indeksene til setningene som starter et avsnitt (alltid med 0 først).
  static func brudd(_ s: [String], tips: Set<Int>? = nil) -> [Int] {
    let n = s.count
    let antall = s.map { Rydding.antallOrd($0) }
    guard n >= minsteSetninger, antall.reduce(0, +) >= minsteOrd else { return [0] }
    var sum = [0]
    for a in antall { sum.append(sum.last! + a) }
    // Språkmodellens forslag veier tungt, men størrelsen på avsnittene bestemmer reglene fortsatt.
    let p = (0..<n).map { i -> Double in
      guard i > 0 else { return 0 }
      guard let tips else { return poeng(s, foran: i) }
      return poeng(s, foran: i) + (tips.contains(i) ? 3.5 : -1.0)
    }

    // best[j]: beste sum for de første j setningene. fra[j]: hvor det siste avsnittet starter.
    var best = [Double](repeating: -.infinity, count: n + 1)
    var fra = [Int](repeating: 0, count: n + 1)
    best[0] = 0
    for j in 1...n {
      for i in 0..<j {
        let verdi = best[i] + p[i] - kostnad(ord: sum[j] - sum[i], setninger: j - i)
        if verdi > best[j] {
          best[j] = verdi
          fra[j] = i
        }
      }
    }
    var start: [Int] = []
    var j = n
    while j > 0 {
      start.append(fra[j])
      j = fra[j]
    }
    return start.reversed()
  }

  // MARK: E-post

  /// Hilsenen og avslutningen i en e-post får stå for seg selv. Ordene er de samme.
  static func epost(_ tekst: String) -> String {
    var t = tekst
    let hilsen = #"^((?:(?i:hei hei|heisann|hei|hallo|god morgen|god dag|god kveld|kjære|hi|hello|hey|dear|good morning))(?:\s+[\p{Lu}][\p{L}\-]+){0,3}\s*[,!])[ \t]+(?=\S)"#
    if let re = try? NSRegularExpression(pattern: hilsen),
      let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length))
    {
      let ns = t as NSString
      let hode = ns.substring(with: m.range(at: 1))
      let rest = ns.substring(from: m.range.location + m.range.length)
      if Rydding.antallOrd(rest) >= 4, let forste = rest.first {
        t = hode + "\n\n" + String(forste).uppercased() + rest.dropFirst()
      }
    }
    let slutt = #"(?:(?<=[.!?])[ \t]+|\n+)((?i:med vennlig hilsen|vennlig hilsen|beste hilsen|mvh|hilsen|best regards|kind regards|regards|sincerely))[,.]?(?:[ \t]+([\p{Lu}][\p{L}\-]+(?:[ \t]+[\p{Lu}][\p{L}\-]+){0,2}))?\.?\s*$"#
    if let re = try? NSRegularExpression(pattern: slutt),
      let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length))
    {
      let ns = t as NSString
      let kropp = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
      let frase = ns.substring(with: m.range(at: 1))
      let navn = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
      if !kropp.isEmpty {
        t = kropp + "\n\n" + frase + (navn.isEmpty ? "" : "\n" + navn)
      }
    }
    return sammeOrd(tekst, t) ? t : tekst
  }
}
