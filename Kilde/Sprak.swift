import Foundation

// ============================================================
//  Språket i grensesnittet: norsk eller engelsk.
//
//  All tekst brukeren ser, skrives på norsk i koden og pakkes i
//  t("…"). På norsk vises teksten som den står. På engelsk slås
//  den opp i en.strings (bygd av bygg.sh fra Sprak/en/*.strings),
//  med den norske teksten som nøkkel.
//
//  Verdier som settes inn i teksten, blir {1}, {2} … i nøkkelen:
//
//    t("\(antall) ord i dag")      nøkkel: "{1} ord i dag"
//                                  engelsk: "{1} {1|word|words} today"
//
//  {1|en|flere} velger form etter tallet: den første når verdien
//  er 1, ellers den andre. Oversettelsen kan bytte om på
//  rekkefølgen av {1} og {2}.
//
//  Verktoy/sprak-lint.py sjekker at hver nøkkel har en
//  oversettelse og at plassholderne stemmer.
// ============================================================

enum Sprak {
  /// «nb» eller «en». Bestemmes én gang når appen starter; et nytt valg gjelder fra neste oppstart.
  static let kode: String = {
    let miljo = ProcessInfo.processInfo.environment
    if let s = miljo["FONEM_SPRAK"], s == "nb" || s == "en" { return s }
    let valg = Lager.innstillinger.verdi.appsprak
    if valg == "nb" || valg == "en" { return valg }
    // Testkjøringer med egne data er norske med mindre noe annet er bedt om, så de gir samme svar overalt.
    if miljo["FONEM_DATA"] != nil { return "nb" }
    return systemetErNorsk ? "nb" : "en"
  }()

  static let erNorsk = kode == "nb"

  /// Står Macen på norsk (bokmål eller nynorsk)?
  static var systemetErNorsk: Bool {
    guard let forste = Locale.preferredLanguages.first?.lowercased() else { return false }
    return ["nb", "nn", "no"].contains { forste == $0 || forste.hasPrefix($0 + "-") || forste.hasPrefix($0 + "_") }
  }

  /// Til datoer og tall. På engelsk følger formatet landet Macen er satt til.
  static let locale: Locale = {
    if erNorsk { return Locale(identifier: "nb_NO") }
    let land = Locale.current.region?.identifier ?? "US"
    return Locale(identifier: "en_\(land)")
  }()

  /// Den engelske tabellen: norsk tekst → engelsk tekst.
  private static let tabell: [String: String] = {
    guard !erNorsk else { return [:] }
    let fil = Stier.ressurser.appendingPathComponent("en.strings")
    guard let d = NSDictionary(contentsOf: fil) as? [String: String] else {
      logg("Fant ikke den engelske teksten (\(fil.lastPathComponent)).")
      return [:]
    }
    return d
  }()

  static func oversett(_ n: Tekstnokkel) -> String {
    let mal = erNorsk ? n.nokkel : (tabell[n.nokkel] ?? n.nokkel)
    return fyll(mal, verdier: n.verdier, tall: n.tall)
  }

  /// Setter verdiene inn i malen: {1} blir verdi 1, {1|en|flere} velger form etter tallet.
  static func fyll(_ mal: String, verdier: [String], tall: [Double?]) -> String {
    guard mal.contains("{") else { return mal }
    var ut = ""
    ut.reserveCapacity(mal.count + 16)
    var i = mal.startIndex
    while i < mal.endIndex {
      let c = mal[i]
      guard c == "{", let slutt = mal[i...].firstIndex(of: "}") else {
        ut.append(c)
        i = mal.index(after: i)
        continue
      }
      let inni = mal[mal.index(after: i)..<slutt]
      let deler = inni.split(separator: "|", omittingEmptySubsequences: false)
      if let nr = Int(deler[0]), nr >= 1, nr <= verdier.count, deler.count == 1 || deler.count == 3 {
        if deler.count == 1 {
          ut += verdier[nr - 1]
        } else {
          ut += tall[nr - 1] == 1 ? deler[1] : deler[2]
        }
        i = mal.index(after: slutt)
      } else {
        // Ikke en plassholder: klammen står som den er.
        ut.append(c)
        i = mal.index(after: i)
      }
    }
    return ut
  }
}

/// En tekst i koden, med verdiene som skal inn i den. Lages bare av en tekstliteral: t("Hei \(navn)").
struct Tekstnokkel: ExpressibleByStringInterpolation {
  var nokkel: String
  var verdier: [String] = []
  var tall: [Double?] = []

  init(stringLiteral v: String) { nokkel = v }
  init(stringInterpolation i: StringInterpolation) {
    nokkel = i.nokkel
    verdier = i.verdier
    tall = i.tall
  }

  struct StringInterpolation: StringInterpolationProtocol {
    var nokkel = ""
    var verdier: [String] = []
    var tall: [Double?] = []

    init(literalCapacity: Int, interpolationCount: Int) {}

    mutating func appendLiteral(_ s: String) { nokkel += s }

    private mutating func legg(_ s: String, _ n: Double?) {
      verdier.append(s)
      tall.append(n)
      nokkel += "{\(verdier.count)}"
    }

    mutating func appendInterpolation<T: BinaryInteger>(_ v: T) { legg("\(v)", Double(v)) }
    mutating func appendInterpolation(_ v: Double) { legg("\(v)", v) }
    /// Et ferdig formatert heltall («1 234», «1,234») teller også som tall, så {1|en|flere} virker med Tekst.tall.
    mutating func appendInterpolation(_ v: String) { legg(v, Self.heltall(v)) }

    private static func heltall(_ s: String) -> Double? {
      guard !s.isEmpty, s.count <= 20 else { return nil }
      var sifre = ""
      var siden = 0  // sifre siden forrige skilletegn
      var skilt = false
      for c in s {
        if c.isASCII, c.isNumber {
          sifre.append(c)
          siden += 1
        } else if c == " " || c == "\u{00A0}" || c == "\u{202F}" || c == "," || c == "." {
          // Bare tusenskiller: det må stå sifre foran, og tre sifre mellom hvert tegn.
          if sifre.isEmpty || (skilt && siden != 3) { return nil }
          skilt = true
          siden = 0
        } else {
          return nil
        }
      }
      if sifre.isEmpty || (skilt && siden != 3) { return nil }
      return Double(sifre)
    }

    mutating func appendInterpolation(_ v: Substring) { legg(String(v), nil) }
    mutating func appendInterpolation<T>(_ v: T) { legg("\(v)", nil) }
  }
}

/// Teksten på språket appen står på. Nøkkelen er den norske teksten, skrevet som en literal.
func t(_ n: Tekstnokkel) -> String { Sprak.oversett(n) }
