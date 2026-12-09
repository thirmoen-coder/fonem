import Foundation

// ============================================================
//  Hovedpunkter fra et møtenotat. Språkmodellen på Macen leser
//  én replikk om gangen og svarer bare med ETT ORD: bestemt,
//  fakta, oppgave eller annet. Fonem viser replikkene som ble
//  merket, ordrett. Modellen skriver altså aldri en eneste
//  setning selv, så ingenting kan bli diktet opp eller vridd
//  på. Utskriften røres aldri.
// ============================================================

enum Motesammendrag {
  static let minsteOrd = 30
  static let minsteReplikker = 5
  static let maksPunkter = 7
  static let maksPunkterLangt = 10   // møter med over 80 replikker
  static let maksOppfolging = 5
  static let maksSpurt = 500         // så et timelangt møte ikke holder Macen opptatt i minutter
  static let minsteKandidatOrd = 5

  enum Merke: String { case bestemt, fakta, oppgave, annet }

  struct Replikk: Equatable {
    var hvem: String
    var t: Double
    var tekst: String
    var navn: String { hvem == "meg" ? "Meg" : "Andre" }
  }

  /// Utskriften delt i setninger, med hvem som sa dem og når. Korte svar («Ja, bra.») henger på setningen etter.
  static func replikker(_ linjer: [Motelinje]) -> [Replikk] {
    var ut: [Replikk] = []
    for l in linjer {
      var setninger: [String] = []
      var naa = ""
      let tegn = Array(l.tekst)
      for (i, c) in tegn.enumerated() {
        naa.append(c)
        let slutt = ".!?…".contains(c) && (i + 1 == tegn.count || tegn[i + 1].isWhitespace)
        // «kl. 14» og «ca. 40» er ikke slutten på en setning.
        let forkortelse = c == "." && i + 2 < tegn.count && (tegn[i + 2].isNumber || tegn[i + 2].isLowercase)
        if slutt, !forkortelse {
          setninger.append(naa.trimmingCharacters(in: .whitespaces))
          naa = ""
        }
      }
      if !naa.trimmingCharacters(in: .whitespaces).isEmpty { setninger.append(naa.trimmingCharacters(in: .whitespaces)) }
      var venter = ""
      for (n, s) in setninger.enumerated() where !s.isEmpty {
        let samlet = venter.isEmpty ? s : venter + " " + s
        if Rydding.antallOrd(samlet) < 4, n + 1 < setninger.count {
          venter = samlet
        } else {
          ut.append(Replikk(hvem: l.hvem, t: l.t, tekst: samlet))
          venter = ""
        }
      }
    }
    return ut
  }

  /// Replikker det er verdt å spørre modellen om. Spørsmål og korte svar er aldri hovedpunkter.
  static func kandidat(_ r: Replikk) -> Bool {
    let t = r.tekst.trimmingCharacters(in: .whitespaces)
    let ord = Rydding.antallOrd(t)
    return !t.hasSuffix("?") && ord >= minsteKandidatOrd && ord <= 120
  }

  /// Merket i svaret. Svar uten et av de fire ordene kastes.
  static func tolk(_ svar: String) -> Merke? {
    let s = svar.uppercased()
    let ord: [(String, Merke)] = [
      ("BESTEMT", .bestemt), ("DECIDED", .bestemt), ("FAKTA", .fakta), ("FACT", .fakta), ("OPPGAVE", .oppgave), ("TASK", .oppgave), ("ANNET", .annet), ("OTHER", .annet),
    ]
    var best: (plass: String.Index, merke: Merke)? = nil
    for (o, m) in ord {
      if let r = s.range(of: o), best == nil || r.lowerBound < best!.plass { best = (r.lowerBound, m) }
    }
    return best?.merke
  }

  private static func treff(_ monster: String, _ tekst: String) -> Bool {
    tekst.range(of: monster, options: [.regularExpression, .caseInsensitive]) != nil
  }
  private static let presens = "(sender|ringer|sjekker|bestiller|ordner|fikser|lager|skriver|booker|oppdaterer|følger opp|purrer|spør|hører med|tar kontakt|kontakter|undersøker|gir beskjed|melder fra)"  // språk: ok
  private static let infinitiv = "(sende|ringe|sjekke|bestille|ordne|fikse|lage|skrive|booke|oppdatere|følge opp|purre|spørre|høre med|ta kontakt|kontakte|undersøke|gi beskjed|melde fra)"  // språk: ok
  private static let engelskVerb = "(send|call|check|order|fix|write|book|update|follow up|ask|email)"  // språk: ok

  /// Den som snakker lover å gjøre noe: «jeg sender tilbudet», «så ringer jeg lageret», «jeg skal sjekke det», «I'll send it».
  static func lover(_ tekst: String) -> Bool {
    treff("\\bjeg\\s+(\\w+\\s+){0,2}" + presens + "\\b(?!\\s+ikke)", tekst) || treff("\\b" + presens + "\\s+jeg\\b(?!\\s+ikke)", tekst)
      || treff("\\bjeg\\s+(skal|kan|må)\\s+(\\w+\\s+){0,2}" + infinitiv + "\\b", tekst) || treff("\\bskal\\s+jeg\\s+(\\w+\\s+){0,2}" + infinitiv + "\\b", tekst)  // språk: ok
      || treff("\\bI\\s*(['’]ll| will| can)\\s+(\\w+\\s+)?" + engelskVerb + "\\b", tekst)  // språk: ok
  }

  /// Den som snakker sier bare hva møtet skal handle om: «jeg ville gå gjennom leveransen».
  static func innleder(_ tekst: String) -> Bool {
    treff("\\b(jeg|vi)\\s+(ville|lurte|tenkte\\s+vi)\\b", tekst) || treff("\\b(I|we)\\s+(wanted|was wondering|thought we)\\b", tekst)  // språk: ok
  }

  /// Faste regler oppå modellens merke, for de feilene den gjør oftest.
  static func juster(_ m: Merke, _ r: Replikk) -> Merke {
    if !kandidat(r) { return .annet }
    // Modellen overser ofte løfter, så de kjennes igjen på ordene, uansett merke.
    if lover(r.tekst) { return .oppgave }
    if innleder(r.tekst) { return .annet }
    return m
  }

  /// Jevnt utvalg når det er flere enn det er plass til.
  static func tynn(_ plasser: [Int], maks: Int) -> [Int] {
    guard plasser.count > maks, maks > 0 else { return maks > 0 ? plasser : [] }
    return (0..<maks).map { plasser[$0 * plasser.count / maks] }
  }

  static func antallOrd(_ n: Motenotat) -> Int { n.linjer.reduce(0) { $0 + Rydding.antallOrd($1.tekst) } }

  static func kanLages(_ n: Motenotat) -> Bool { antallOrd(n) >= minsteOrd && replikker(n.linjer).count >= minsteReplikker }

  static func linje(_ r: Replikk) -> String { "- \(r.navn) [\(Moter.tid(r.t))]: \(r.tekst)" }

  /// Velger hovedpunktene. nil når møtet er for kort, når språkmodellen ikke svarer, eller når ingenting peker seg ut.
  static func lag(_ n: Motenotat, sprak: String, modell: ((_ replikk: String, _ forrige: String?) async -> String?)? = nil) async -> String? {
    let alle = replikker(n.linjer)
    guard antallOrd(n) >= minsteOrd, alle.count >= minsteReplikker else { return nil }
    let engelsk = Talesprak.engelskInstruks(sprak)
    // Like replikker (noen gjentar seg) spørres og vises én gang.
    var sett: Set<String> = []
    let sporres = tynn(alle.indices.filter { kandidat(alle[$0]) && sett.insert(alle[$0].tekst.lowercased()).inserted }, maks: maksSpurt)

    var bestemt: [Int] = [], fakta: [Int] = [], oppgaver: [Int] = []
    var svarte = false
    for i in sporres {
      let forrige = i > 0 ? alle[i - 1].tekst : nil
      let svar: String?
      if let modell { svar = await modell(alle[i].tekst, forrige) } else { svar = await Sprakmodell.merkReplikk(alle[i].tekst, forrige: forrige, engelsk: engelsk) }
      guard let svar else { continue }
      svarte = true
      guard let m = tolk(svar) else { continue }
      switch juster(m, alle[i]) {
      case .bestemt: bestemt.append(i)
      case .fakta: fakta.append(i)
      case .oppgave: oppgaver.append(i)
      case .annet: break
      }
    }
    guard svarte, !(bestemt.isEmpty && fakta.isEmpty && oppgaver.isEmpty) else { return nil }

    // Det som ble bestemt går foran rene opplysninger når plassen er knapp.
    let maks = alle.count > 80 ? maksPunkterLangt : maksPunkter
    var viktige = tynn(bestemt, maks: maks)
    viktige += tynn(fakta, maks: maks - viktige.count)
    let v = viktige.sorted()
    let g = tynn(oppgaver, maks: maksOppfolging)
    var ut = v.map { linje(alle[$0]) }
    if !g.isEmpty { ut += ["Oppfølging:"] + g.map { linje(alle[$0]) } }  // språk: ok
    return ut.isEmpty ? nil : ut.joined(separator: "\n")
  }
}
