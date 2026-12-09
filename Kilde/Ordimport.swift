import Foundation

// ============================================================
//  Ordboka inn og ut som CSV. Én linje per ord: ordet først, så
//  feilhøringene det skal rette, skilt med komma, semikolon eller
//  tabulator:
//      Klaviyo, klavio, klavijo
//      Triple Whale
// ============================================================

enum Ordimport {
  static let maksRader = 1000
  static let maksByte = 3 * 1024 * 1024

  struct Rad: Equatable {
    var ord: String
    var erstatter: [String]
  }

  /// Leser linjene. Tomme linjer, overskriftslinja og for lange ord hoppes over.
  static func les(_ tekst: String) -> [Rad] {
    var ut: [Rad] = []
    var sett = Set<String>()
    let linjer = tekst.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    for (n, linje) in linjer.enumerated() {
      guard ut.count < maksRader else { break }
      var felt = del(linje).map { $0.trimmingCharacters(in: .whitespaces) }
      if n == 0, let f = felt.first { felt[0] = f.replacingOccurrences(of: "\u{FEFF}", with: "") }
      guard let ord = felt.first, !ord.isEmpty, ord.count <= 60 else { continue }
      if n == 0, ["ord", "word", "words", "term", "phrase", "uttrykk"].contains(ord.lowercased()) { continue }
      guard sett.insert(ord.lowercased()).inserted else { continue }
      var feil: [String] = []
      for f in felt.dropFirst() where !f.isEmpty && f.count <= 60 && f.lowercased() != ord.lowercased() {
        if !feil.contains(where: { $0.lowercased() == f.lowercased() }) { feil.append(f) }
      }
      ut.append(Rad(ord: ord, erstatter: feil))
    }
    return ut
  }

  /// Deler én linje i felt. Felt i anførselstegn kan inneholde skilletegn, og «""» er et anførselstegn.
  static func del(_ linje: String) -> [String] {
    var felt: [String] = []
    var naa = ""
    var iSitat = false
    var tegn = Array(linje)[...]
    while let t = tegn.first {
      tegn = tegn.dropFirst()
      if iSitat {
        if t == "\"" {
          if tegn.first == "\"" {
            naa.append("\"")
            tegn = tegn.dropFirst()
          } else {
            iSitat = false
          }
        } else {
          naa.append(t)
        }
      } else if t == "\"", naa.trimmingCharacters(in: .whitespaces).isEmpty {
        naa = ""
        iSitat = true
      } else if t == "," || t == ";" || t == "\t" {
        felt.append(naa)
        naa = ""
      } else {
        naa.append(t)
      }
    }
    felt.append(naa)
    return felt
  }

  /// Legger radene inn i ordboka. Ord som finnes fra før beholder det de har og får nye feilhøringer i tillegg.
  @discardableResult
  static func flett(_ liste: inout [Ordbokoppforing], _ rader: [Rad]) -> (nye: Int, utvidet: Int) {
    var nye = 0, utvidet = 0
    for r in rader.reversed() {
      if let n = liste.firstIndex(where: { $0.ord.lowercased() == r.ord.lowercased() }) {
        var har = liste[n].erstatter.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let for0 = har.count
        for f in r.erstatter where !har.contains(where: { $0.lowercased() == f.lowercased() }) { har.append(f) }
        if har.count != for0 {
          liste[n].erstatter = har.joined(separator: ", ")
          utvidet += 1
        }
      } else {
        liste.insert(Ordbokoppforing(ord: r.ord, erstatter: r.erstatter.joined(separator: ", ")), at: 0)
        nye += 1
      }
    }
    return (nye, utvidet)
  }

  /// Hele ordboka som CSV, i samme form som den leses.
  static func skriv(_ liste: [Ordbokoppforing]) -> String {
    func felt(_ s: String) -> String {
      s.contains(where: { ",;\t\"\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
    return liste.map { o in
      ([o.ord] + o.erstatter.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }).map(felt).joined(separator: ",")
    }.joined(separator: "\n") + "\n"
  }
}
