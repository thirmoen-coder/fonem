import AppKit
import Foundation

// ============================================================
//  Finpuss: marker tekst, trykk ⌥ 1, og språkmodellen på Macen
//  retter skrivefeil, tegnsetting og store/små bokstaver.
//  Den får ikke skrive om. Hvert ord i svaret holdes opp mot
//  originalen: bare ord stavekontrollen i macOS regner som
//  feilstavet får rettes, alle andre settes tilbake slik du skrev
//  dem. Mangler det ord, eller er det kommet nye, forkastes svaret.
//  Linjeskift og avsnitt beholdes tegn for tegn.
// ============================================================

enum Finpuss {
  static let maksOrd = 1200
  static let bitOrd = 120

  struct Bit: Equatable {
    var tekst: String
    var puss: Bool      // false = mellomrom, linjeskift og annet som skal stå helt urørt
  }

  struct Resultat {
    var tekst: String
    var biter = 0       // biter sendt til modellen
    var endret = 0      // biter som faktisk ble rettet
    var avvist = 0      // biter der svaret ble forkastet av vernet
    var svar = 0        // biter modellen svarte på
  }

  /// Deler teksten i biter modellen klarer. Bitene satt sammen er alltid nøyaktig teksten.
  static func biter(_ tekst: String, maksOrd: Int = bitOrd) -> [Bit] {
    var ut: [Bit] = []
    func leggTil(_ s: Substring, puss: Bool) {
      guard !s.isEmpty else { return }
      if !puss, let siste = ut.last, !siste.puss {
        ut[ut.count - 1].tekst += s
      } else {
        ut.append(Bit(tekst: String(s), puss: puss))
      }
    }
    /// Skiller ut mellomrom foran og bak, så modellen bare får selve teksten.
    func leggTilKjerne(_ s: Substring) {
      let foran = s.prefix(while: { $0.isWhitespace })
      let rest = s.dropFirst(foran.count)
      let bakLengde = rest.reversed().prefix(while: { $0.isWhitespace }).count
      let kjerne = rest.dropLast(bakLengde)
      leggTil(foran, puss: false)
      leggTil(kjerne, puss: kjerne.contains(where: { $0.isLetter }))
      leggTil(rest.suffix(bakLengde), puss: false)
    }

    var linjestart = tekst.startIndex
    while linjestart < tekst.endIndex {
      let linjeslutt = tekst[linjestart...].firstIndex(where: { $0.isNewline }) ?? tekst.endIndex
      let linje = tekst[linjestart..<linjeslutt]
      if Rydding.antallOrd(String(linje)) <= maksOrd {
        leggTilKjerne(linje)
      } else {
        // Lang linje: del etter setninger og samle dem til passe store biter.
        var start = linje.startIndex
        var ord = 0
        var i = linje.startIndex
        var forrigeSluttegn = false
        var iOrd = false
        while i < linje.endIndex {
          let c = linje[i]
          if c.isWhitespace {
            if iOrd { ord += 1; iOrd = false }
            if forrigeSluttegn, ord >= maksOrd / 2 {
              leggTilKjerne(linje[start..<i])
              start = i
              ord = 0
            }
          } else {
            iOrd = true
            forrigeSluttegn = ".!?…".contains(c)
          }
          i = linje.index(after: i)
        }
        leggTilKjerne(linje[start..<linje.endIndex])
      }
      if linjeslutt < tekst.endIndex {
        let neste = tekst.index(after: linjeslutt)
        leggTil(tekst[linjeslutt..<neste], puss: false)
        linjestart = neste
      } else {
        linjestart = linjeslutt
      }
    }
    return ut
  }

  static func ordliste(_ s: String) -> [String] {
    s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
  }

  /// Antall tegn som må endres for å gjøre a til b. To nabobokstaver som har byttet plass, teller som én feil.
  static func avstand(_ a: String, _ b: String) -> Int {
    let x = Array(a), y = Array(b)
    if x.isEmpty { return y.count }
    if y.isEmpty { return x.count }
    var d = [[Int]](repeating: [Int](repeating: 0, count: y.count + 1), count: x.count + 1)
    for i in 0...x.count { d[i][0] = i }
    for j in 0...y.count { d[0][j] = j }
    for i in 1...x.count {
      for j in 1...y.count {
        let pris = x[i - 1] == y[j - 1] ? 0 : 1
        d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + pris)
        if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
      }
    }
    return d[x.count][y.count]
  }

  /// Samme ord, eventuelt med en skrivefeil rettet. Korte ord og tall må være helt like:
  /// «ti» og «to», «han» og «hun» er forskjellige ord, ikke skrivefeil.
  static func sammeOrd(_ a: String, _ b: String) -> Bool {
    if a == b { return true }
    let lengst = max(a.count, b.count)
    if lengst <= 3 || abs(a.count - b.count) > 2 { return false }
    if a.contains(where: { $0.isNumber }) || b.contains(where: { $0.isNumber }) { return false }
    let toleranse = lengst <= 6 ? 1 : lengst <= 11 ? 2 : 3
    return avstand(a, b) <= toleranse
  }

  struct Ord {
    var sted: Range<String.Index>
    var tekst: String     // slik det står
    var nokkel: String    // små bokstaver, uten skilletegn
  }

  static func ordMedSted(_ s: String) -> [Ord] {
    var ut: [Ord] = []
    var start: String.Index?
    var i = s.startIndex
    while i <= s.endIndex {
      let iOrd = i < s.endIndex && (s[i].isLetter || s[i].isNumber)
      if iOrd, start == nil { start = i }
      if !iOrd, let fra = start {
        ut.append(Ord(sted: fra..<i, tekst: String(s[fra..<i]), nokkel: s[fra..<i].lowercased()))
        start = nil
      }
      if i == s.endIndex { break }
      i = s.index(after: i)
    }
    return ut
  }

  /// Særskriving: «data maskin» i den ene teksten og «datamaskin» i den andre regnes som samme ord.
  static func slaaSammen(_ a: [Ord], mot b: [Ord], i tekst: String) -> [Ord] {
    let andre = Set(b.map { $0.nokkel })
    var ut: [Ord] = []
    var i = 0
    while i < a.count {
      if i + 1 < a.count, !andre.contains(a[i].nokkel), andre.contains(a[i].nokkel + a[i + 1].nokkel) {
        let sted = a[i].sted.lowerBound..<a[i + 1].sted.upperBound
        ut.append(Ord(sted: sted, tekst: String(tekst[sted]), nokkel: a[i].nokkel + a[i + 1].nokkel))
        i += 2
      } else {
        ut.append(a[i])
        i += 1
      }
    }
    return ut
  }

  /// Stavekontrollen i macOS: er dette et ord på bokmål, nynorsk eller engelsk?
  /// Navn prøves også med stor forbokstav. Ord i Fonems egen ordbok er alltid gyldige.
  static func gyldigOrd(_ ord: String) -> Bool {
    if egneOrd.contains(ord.lowercased()) { return true }
    let sjekker = NSSpellChecker.shared
    let former = [ord, ord.prefix(1).uppercased() + ord.dropFirst()]
    for sprak in ["nb", "nn", "en"] {
      for form in former {
        if sjekker.checkSpelling(of: form, startingAt: 0, language: sprak, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound {
          return true
        }
      }
    }
    return false
  }

  private static var egneOrd: Set<String> {
    Set(Lager.ordbok.verdi.flatMap { $0.ord.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init) })
  }

  /// Vernet. Går gjennom svaret ord for ord mot originalen og gir tilbake teksten som trygt kan settes inn,
  /// eller nil når svaret må forkastes.
  ///  • Samme ord (bare store/små bokstaver eller tegn rundt er endret): godtas.
  ///  • Et feilstavet ord rettet til et ekte ord som ligner: godtas.
  ///  • Alt annet (et ekte ord eller navn byttet ut): ordet settes tilbake slik det sto.
  ///  • Ord som mangler eller er lagt til, eller mange byttede ord: hele svaret forkastes.
  static func vern(inn: String, ut svar: String, gyldig: (String) -> Bool = gyldigOrd) -> String? {
    let ut = svar.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !ut.isEmpty, !ut.contains("```"), !ut.contains("<") else { return nil }
    if ut.contains(where: { $0.isNewline }), !inn.contains(where: { $0.isNewline }) { return nil }
    let raaA = ordMedSted(inn), raaB = ordMedSted(ut)
    guard !raaA.isEmpty, !raaB.isEmpty else { return nil }
    let a = slaaSammen(raaA, mot: raaB, i: inn), b = slaaSammen(raaB, mot: raaA, i: ut)
    guard a.count == b.count else { return nil }

    var tilbake: [(Range<String.Index>, String)] = []
    for (fra, til) in zip(a, b) where fra.nokkel != til.nokkel {
      if sammeOrd(fra.nokkel, til.nokkel), !gyldig(fra.tekst), gyldig(til.tekst) { continue }
      // Sett ordet tilbake. Står det nå først i en setning, beholder det den store forbokstaven.
      var gammelt = fra.tekst
      if let f = til.tekst.first, f.isUppercase, let g = gammelt.first, g.isLowercase { gammelt = g.uppercased() + gammelt.dropFirst() }
      tilbake.append((til.sted, gammelt))
    }
    // Mange byttede ord betyr at svaret er en omskriving: da er heller ikke tegnsettingen til å stole på.
    guard tilbake.count <= max(1, a.count / 5) else { return nil }
    var trygg = ut
    for (sted, gammelt) in tilbake.reversed() { trygg.replaceSubrange(sted, with: gammelt) }
    return trygg
  }

  /// Pusser teksten bit for bit. nil når språkmodellen ikke svarte på noe.
  static func kjor(_ tekst: String, sprak: String, modell: ((String) async -> String?)? = nil, gyldig: (String) -> Bool = gyldigOrd) async -> Resultat? {
    var r = Resultat(tekst: "")
    for bit in biter(tekst) {
      guard bit.puss else {
        r.tekst += bit.tekst
        continue
      }
      r.biter += 1
      let svar: String?
      if let modell { svar = await modell(bit.tekst) } else { svar = await Sprakmodell.korrektur(bit.tekst, engelsk: Talesprak.engelskInstruks(sprak)) }
      guard let svar else {
        r.tekst += bit.tekst
        continue
      }
      r.svar += 1
      let ny = svar.trimmingCharacters(in: .whitespacesAndNewlines)
      if ny == bit.tekst {
        r.tekst += bit.tekst
      } else if let trygg = vern(inn: bit.tekst, ut: ny, gyldig: gyldig) {
        r.tekst += trygg
        if trygg != bit.tekst { r.endret += 1 }
      } else {
        r.tekst += bit.tekst
        r.avvist += 1
      }
    }
    return r.biter > 0 && r.svar == 0 ? nil : r
  }
}
