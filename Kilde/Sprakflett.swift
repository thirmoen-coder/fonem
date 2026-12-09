import AppKit

// ============================================================
//  Engelske ord i norsk tale.
//
//  Den norske modellen skriver alt. En flerspråklig modell hører på
//  den samme lyden, og der de to er uenige, vinner den flerspråklige
//  bare når alt dette stemmer:
//    • den norske har skrevet noe som ikke er et ord («kustommer», «Adspand»),
//      eller et engelsk ord den selv var usikker på («shifted» for «shipped»)
//    • den flerspråklige har hørt ekte engelske ord
//    • de to høres like ut (samme lyd, ulik skrivemåte)
//  Ellers står den norske teksten urørt. Norske ord byttes aldri ut.
// ============================================================

enum Sprakflett {
  /// Modellen som lytter ved siden av den norske.
  static let stottemodell = "turbo-q5"

  /// Bare for måling: la den flerspråklige lytte på alt, også der den norske ikke trenger hjelp.
  static var alltidSpor = false

  /// Hvilken modell som skal lytte ved siden av, eller nil når det ikke er aktuelt:
  /// slått av, annet språk enn norsk, hovedmodellen er alt flerspråklig, eller modellen er ikke lastet ned.
  static func stotte(for i: Innstillinger) -> String? {
    guard i.engelskeOrd, Talesprak.erNorsk(i.sprak),
      let hoved = Modellkatalog.finn(i.modell), hoved.norsk,
      let m = Modellkatalog.finn(stottemodell), Modellkatalog.erInstallert(m)
    else { return nil }
    return stottemodell
  }

  /// Bare bokstaver og tall, små bokstaver: det ordene sammenlignes på.
  static func nokkel(_ s: String) -> String {
    String(s.lowercased().filter { $0.isLetter || $0.isNumber })
  }

  /// Ordet uten tegn foran og bak (apostrofen i «let's» beholdes).
  static func kjerne(_ s: String) -> String {
    let tegn = Array(s)
    guard let a = tegn.firstIndex(where: { $0.isLetter || $0.isNumber }),
      let b = tegn.lastIndex(where: { $0.isLetter || $0.isNumber })
    else { return "" }
    return String(tegn[a...b])
  }

  private static let las = NSLock()
  private static var husket: [String: Bool] = [:]

  private static func staves(_ ord: String, _ sprak: [String]) -> Bool {
    let merke = sprak.joined() + ":" + ord
    las.lock()
    if let svar = husket[merke] { las.unlock(); return svar }
    las.unlock()
    let sjekker = NSSpellChecker.shared
    var svar = false
    for kode in sprak {
      if sjekker.checkSpelling(of: ord, startingAt: 0, language: kode, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound {
        svar = true
        break
      }
    }
    las.lock()
    if husket.count > 4000 { husket.removeAll() }
    husket[merke] = svar
    las.unlock()
    return svar
  }

  /// Vekker stavekontrollen i macOS, så det første oppslaget ikke kommer midt i en diktering.
  static func varmOpp() {
    DispatchQueue.global(qos: .utility).async {
      _ = erNorsk("hei")
      _ = erEngelsk("hello")
    }
  }

  /// Et norsk ord eller navn (bokmål eller nynorsk).
  static func erNorsk(_ ord: String) -> Bool {
    staves(ord, ["nb", "nn"]) || staves(ord.prefix(1).uppercased() + ord.dropFirst(), ["nb", "nn"])
  }

  /// Et engelsk ord. Prøves også med små bokstaver («Shop» og «shop» er samme ord).
  static func erEngelsk(_ ord: String) -> Bool {
    staves(ord, ["en"]) || staves(ord.lowercased(), ["en"])
  }

  private static var egneOrd: Set<String> {
    Set(Lager.ordbok.verdi.flatMap { $0.ord.split(separator: " ").map { nokkel(String($0)) } }.filter { !$0.isEmpty })
  }

  /// Ordet slik det omtrent høres ut, uavhengig av om det er stavet på norsk eller engelsk:
  /// «kustommer» og «customers», «nao» og «now», «sjekk» og «check» blir (nesten) like.
  static func lydform(_ s: String) -> String {
    var t = nokkel(s)
    for (fra, til) in [
      ("sch", "S"), ("skj", "S"), ("sj", "S"), ("sh", "S"), ("ch", "S"), ("kj", "S"), ("tj", "S"),
      ("ph", "f"), ("ck", "k"), ("ce", "se"), ("ci", "si"), ("cy", "sy"), ("gh", ""),
    ] {
      t = t.replacingOccurrences(of: fra, with: til)
    }
    var ut: [Character] = []
    for tegn in t {
      var ny: [Character]
      switch tegn {
      case "a", "e", "i", "o", "u", "y", "æ", "ø", "å": ny = ["a"]
      case "c", "q": ny = ["k"]
      case "w": ny = ["v"]
      case "z": ny = ["s"]
      case "x": ny = ["k", "s"]
      default: ny = [tegn]
      }
      for n in ny where ut.last != n { ut.append(n) }
    }
    return String(ut)
  }

  /// Antall bokstaver som må endres for å gjøre det ene til det andre.
  static func avstand(_ a: String, _ b: String) -> Int {
    let x = Array(a), y = Array(b)
    if x.isEmpty { return y.count }
    if y.isEmpty { return x.count }
    var forrige = Array(0...y.count)
    var denne = [Int](repeating: 0, count: y.count + 1)
    for i in 1...x.count {
      denne[0] = i
      for j in 1...y.count {
        denne[j] = min(forrige[j] + 1, denne[j - 1] + 1, forrige[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
      }
      swap(&forrige, &denne)
    }
    return forrige[y.count]
  }

  struct Regler {
    /// Et ikke-ord den norske modellen likevel er så sikker på, er trolig et navn. Det står.
    var sikkertNavn: Float = 0.92
    /// Under dette har den flerspråklige selv bare gjettet. Da får den ikke viljen sin.
    var gjetting: Float = 0.25
    /// Engelsk mot engelsk: så usikker må den norske være, og så sikker den flerspråklige.
    var norskUsikker: Float = 0.6
    var stotteSikker: Float = 0.75
    /// Hvor ulikt de to får høres ut (andel av lydene).
    var likhet: Double = 0.5
  }

  /// Skal den flerspråklige modellens ord `b` erstatte den norske modellens ord `a`?
  /// `midtI` = ordene står midt i en setning (stor forbokstav betyr da navn, ikke setningsstart).
  static func skalBytte(
    _ a: [Motorord], _ b: [Motorord], midtI: Bool = true, regler: Regler = Regler(),
    norsk: (String) -> Bool, engelsk: (String) -> Bool, vernet: Set<String>
  ) -> Bool {
    guard !a.isEmpty, !b.isEmpty, a.count <= 4, b.count <= 5 else { return false }
    let ak = a.map { nokkel($0.tekst) }, bk = b.map { nokkel($0.tekst) }
    // Bare rene ord. Tall og løse skilletegn røres ikke.
    guard (ak + bk).allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isLetter) }) else { return false }
    // Ord fra brukerens egen ordbok står alltid.
    guard !ak.contains(where: vernet.contains) else { return false }

    // De to må høres like ut. Billigste sjekk først.
    let x = lydform(ak.joined()), y = lydform(bk.joined())
    guard Double(avstand(x, y)) <= regler.likhet * Double(max(x.count, y.count)) else { return false }

    // Den flerspråklige må ha hørt ekte engelsk: bare engelske ord, og minst ett som ikke også er norsk.
    // Stavekontrollen er raus («ad» og «spend» godtas som norsk), så et uttrykk den flerspråklige
    // skrev med store forbokstaver midt i setningen («Ad Spend») regnes også som engelsk.
    let bOrd = b.map { kjerne($0.tekst) }
    let bSvakest = b.map(\.p).min() ?? 0
    let stor: (String) -> Bool = { $0.first?.isUppercase == true }
    guard bSvakest >= regler.gjetting, bOrd.allSatisfy(engelsk) else { return false }
    let klartEngelsk = bOrd.contains(where: { !norsk($0) })
    let somUttrykk = bOrd.count >= 2 ? bOrd.allSatisfy(stor) : (midtI && stor(bOrd[0]))
    guard klartEngelsk || somUttrykk else { return false }

    let aOrd = a.map { kjerne($0.tekst) }

    // 1) Den norske har skrevet noe som ikke er et ord.
    for (i, ord) in aOrd.enumerated() where !norsk(ord) && !engelsk(ord) && a[i].p < regler.sikkertNavn {
      // Stor forbokstav midt i en setning er et navn, med mindre også den andre modellen skrev det slik.
      let navn = stor(ord) && (midtI || i > 0)
      if !navn || bOrd.contains(where: stor) { return true }
    }

    // 2) Engelsk mot engelsk: den norske nølte, den flerspråklige var sikker.
    let aSvakest = a.map(\.p).min() ?? 1
    if klartEngelsk, aOrd.allSatisfy(engelsk), aOrd.contains(where: { !norsk($0) }),
      aSvakest <= regler.norskUsikker, bSvakest >= regler.stotteSikker
    {
      return true
    }
    return false
  }

  /// Har den norske teksten noe den flerspråklige i det hele tatt kunne rettet? Et ikke-ord,
  /// et engelsk ord modellen nølte ved, eller et ord i BARE STORE BOKSTAVER. Er svaret nei,
  /// trenger ikke den flerspråklige å lytte, og dikteringen går like fort som uten.
  static func kanTrengeHjelp(
    _ a: [Motorord], regler: Regler = Regler(),
    norsk: (String) -> Bool = erNorsk, engelsk: (String) -> Bool = erEngelsk, vernet: Set<String>? = nil
  ) -> Bool {
    let vern = vernet ?? egneOrd
    let start = Date()
    for m in a {
      let k = nokkel(m.tekst)
      guard !k.isEmpty, k.allSatisfy(\.isLetter), !vern.contains(k) else { continue }
      let ord = kjerne(m.tekst)
      let bokstaver = ord.filter(\.isLetter)
      if bokstaver.count >= 3, bokstaver.allSatisfy(\.isUppercase) { return true }
      // Henger stavekontrollen, er det ingen vits i å spørre videre.
      if Date().timeIntervalSince(start) > tidsgrense { return false }
      let no = norsk(ord), en = engelsk(ord)
      if !no, !en, m.p < regler.sikkertNavn { return true }
      if en, !no, m.p <= regler.norskUsikker { return true }
    }
    return false
  }

  /// Setter de engelske ordene inn slik de norske sto: samme tegn rundt, samme bruk av stor forbokstav.
  static func tilpass(_ a: [Motorord], _ b: [Motorord]) -> [String] {
    guard let forste = a.first?.tekst, let siste = a.last?.tekst else { return b.map(\.tekst) }
    let foran = String(forste.prefix(while: { !($0.isLetter || $0.isNumber) }))
    let bak = String(siste.reversed().prefix(while: { !($0.isLetter || $0.isNumber) }).reversed())
    var ut: [String] = []
    for (i, m) in b.enumerated() {
      var ord = m.tekst
      // Tegn den flerspråklige satte i ytterkantene, viker for de som alt sto der.
      if i == 0 { ord = String(ord.drop(while: { !($0.isLetter || $0.isNumber) })) }
      if i == b.count - 1 {
        ord = String(ord.reversed().drop(while: { !($0.isLetter || $0.isNumber) }).reversed())
      }
      // «Shop Now» midt i en setning blir «shop now» når den norske skrev med små bokstaver.
      let mal = kjerne(a[min(i, a.count - 1)].tekst)
      let k = kjerne(ord)
      let tittel = k.count > 1 && k.first!.isUppercase && k.dropFirst().allSatisfy { !$0.isUppercase }
      if tittel, let f = mal.first, f.isLowercase, let sted = ord.firstIndex(where: \.isLetter) {
        ord.replaceSubrange(sted...sted, with: ord[sted].lowercased())
      } else if i == 0, let f = mal.first, f.isUppercase, let sted = ord.firstIndex(where: \.isLetter), ord[sted].isLowercase {
        ord.replaceSubrange(sted...sted, with: ord[sted].uppercased())
      }
      ut.append(ord)
    }
    if !ut.isEmpty {
      ut[0] = foran + ut[0]
      ut[ut.count - 1] += bak
    }
    return ut
  }

  /// Samme ord i begge, men den norske skrev det med BARE STORE BOKSTAVER og den flerspråklige ikke:
  /// da er det ikke en forkortelse, og den flerspråkliges skrivemåte brukes. Tegnene rundt står.
  static func utenRoping(_ a: String, _ b: String) -> String? {
    let ka = kjerne(a), kb = kjerne(b)
    let bokstaver = ka.filter(\.isLetter)
    guard bokstaver.count >= 3, bokstaver.allSatisfy(\.isUppercase), ka.lowercased() == kb.lowercased(),
      !kb.filter(\.isLetter).allSatisfy(\.isUppercase), let sted = a.range(of: ka)
    else { return nil }
    return a.replacingCharacters(in: sted, with: kb)
  }

  /// Lengste tid en fletting får bruke på oppslag i stavekontrollen.
  static let tidsgrense: TimeInterval = 0.8

  /// Fletter de to modellenes ord. Gir teksten og hvor mange steder som ble byttet.
  static func flett(
    norsk a: [Motorord], stotte b: [Motorord], regler: Regler = Regler(),
    norskOrd: (String) -> Bool = erNorsk, engelskOrd: (String) -> Bool = erEngelsk, vernet: Set<String>? = nil
  ) -> (tekst: String, byttet: Int) {
    let urort = a.map(\.tekst).joined(separator: " ")
    guard !a.isEmpty, !b.isEmpty else { return (urort, 0) }
    let vern = vernet ?? egneOrd
    let ak = a.map { nokkel($0.tekst) }, bk = b.map { nokkel($0.tekst) }
    let n = ak.count, m = bk.count

    // Lengste felles rekke av ord: det de to er enige om.
    var l = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
      for j in stride(from: m - 1, through: 0, by: -1) {
        l[i][j] = ak[i] == bk[j] ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
      }
    }

    var ut: [String] = []
    var byttet = 0
    var i = 0, j = 0
    var blokkA: [Motorord] = [], blokkB: [Motorord] = []
    let start = Date()
    func tomBlokk() {
      defer { blokkA = []; blokkB = [] }
      guard !blokkA.isEmpty else { return }
      // Løse tegn («…», «–») i kantene hører ikke til ordene. De står der de sto.
      var kjerneA = blokkA[...]
      var foran: [String] = [], bak: [String] = []
      while let f = kjerneA.first, nokkel(f.tekst).isEmpty { foran.append(f.tekst); kjerneA = kjerneA.dropFirst() }
      while let l = kjerneA.last, nokkel(l.tekst).isEmpty { bak.insert(l.tekst, at: 0); kjerneA = kjerneA.dropLast() }
      let kjerneB = blokkB.filter { !nokkel($0.tekst).isEmpty }
      let forrige = ut.last ?? ""
      let midtI = !ut.isEmpty && !(forrige.last.map { ".!?:".contains($0) } ?? false)
      // Stavekontrollen svarer på millisekunder. Henger den, får resten av teksten stå urørt.
      let iTide = Date().timeIntervalSince(start) < tidsgrense
      ut.append(contentsOf: foran)
      if iTide, skalBytte(Array(kjerneA), kjerneB, midtI: midtI, regler: regler, norsk: norskOrd, engelsk: engelskOrd, vernet: vern) {
        ut.append(contentsOf: tilpass(Array(kjerneA), kjerneB))
        byttet += 1
      } else {
        ut.append(contentsOf: kjerneA.map(\.tekst))
      }
      ut.append(contentsOf: bak)
    }
    while i < n || j < m {
      if i < n, j < m, ak[i] == bk[j] {
        tomBlokk()
        if let rolig = utenRoping(a[i].tekst, b[j].tekst) {
          ut.append(rolig)
          byttet += 1
        } else {
          ut.append(a[i].tekst)
        }
        i += 1
        j += 1
      } else if j < m, i == n || l[i][j + 1] >= l[i + 1][j] {
        blokkB.append(b[j])
        j += 1
      } else {
        blokkA.append(a[i])
        i += 1
      }
    }
    tomBlokk()
    return (byttet > 0 ? ut.joined(separator: " ") : urort, byttet)
  }
}
