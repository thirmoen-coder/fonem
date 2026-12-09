import Foundation
import NaturalLanguage

// ============================================================
//  Språkene du kan diktere på.
//
//  Talemodellen (Whisper) kjenner hundre språk. De norske
//  modellene fra Nasjonalbiblioteket er best på norsk; den
//  flerspråklige tar resten.
//
//  Ryddereglene (fyllord, småord, instruksene til språkmodellen
//  på Macen) er skrevet for norsk og engelsk. På andre språk
//  brukes bare det som er trygt overalt, så ingen ord forsvinner
//  fordi de ligner et norsk «eh».
// ============================================================

enum Talesprak {
  static let auto = "auto"

  /// Kodene talemodellen kjenner, med engelsk navn som reserve når macOS ikke har et navn på språket.
  static let alle: [(kode: String, engelsk: String)] = [
    ("af", "Afrikaans"), ("am", "Amharic"), ("ar", "Arabic"), ("as", "Assamese"), ("az", "Azerbaijani"),
    ("ba", "Bashkir"), ("be", "Belarusian"), ("bg", "Bulgarian"), ("bn", "Bengali"), ("bo", "Tibetan"),
    ("br", "Breton"), ("bs", "Bosnian"), ("ca", "Catalan"), ("cs", "Czech"), ("cy", "Welsh"),
    ("da", "Danish"), ("de", "German"), ("el", "Greek"), ("en", "English"), ("es", "Spanish"),
    ("et", "Estonian"), ("eu", "Basque"), ("fa", "Persian"), ("fi", "Finnish"), ("fo", "Faroese"),
    ("fr", "French"), ("gl", "Galician"), ("gu", "Gujarati"), ("ha", "Hausa"), ("haw", "Hawaiian"),
    ("he", "Hebrew"), ("hi", "Hindi"), ("hr", "Croatian"), ("ht", "Haitian Creole"), ("hu", "Hungarian"),
    ("hy", "Armenian"), ("id", "Indonesian"), ("is", "Icelandic"), ("it", "Italian"), ("ja", "Japanese"),
    ("jw", "Javanese"), ("ka", "Georgian"), ("kk", "Kazakh"), ("km", "Khmer"), ("kn", "Kannada"),
    ("ko", "Korean"), ("la", "Latin"), ("lb", "Luxembourgish"), ("ln", "Lingala"), ("lo", "Lao"),
    ("lt", "Lithuanian"), ("lv", "Latvian"), ("mg", "Malagasy"), ("mi", "Maori"), ("mk", "Macedonian"),
    ("ml", "Malayalam"), ("mn", "Mongolian"), ("mr", "Marathi"), ("ms", "Malay"), ("mt", "Maltese"),
    ("my", "Burmese"), ("ne", "Nepali"), ("nl", "Dutch"), ("nn", "Norwegian Nynorsk"), ("no", "Norwegian"),
    ("oc", "Occitan"), ("pa", "Punjabi"), ("pl", "Polish"), ("ps", "Pashto"), ("pt", "Portuguese"),
    ("ro", "Romanian"), ("ru", "Russian"), ("sa", "Sanskrit"), ("sd", "Sindhi"), ("si", "Sinhala"),
    ("sk", "Slovak"), ("sl", "Slovenian"), ("sn", "Shona"), ("so", "Somali"), ("sq", "Albanian"),
    ("sr", "Serbian"), ("su", "Sundanese"), ("sv", "Swedish"), ("sw", "Swahili"), ("ta", "Tamil"),
    ("te", "Telugu"), ("tg", "Tajik"), ("th", "Thai"), ("tk", "Turkmen"), ("tl", "Tagalog"),
    ("tr", "Turkish"), ("tt", "Tatar"), ("uk", "Ukrainian"), ("ur", "Urdu"), ("uz", "Uzbek"),
    ("vi", "Vietnamese"), ("yi", "Yiddish"), ("yo", "Yoruba"), ("yue", "Cantonese"), ("zh", "Chinese"),
  ]

  static let koder = Set(alle.map(\.kode))

  static func erNorsk(_ kode: String) -> Bool { kode == "no" || kode == "nn" }

  /// Gyldig valg: «auto» eller et språk talemodellen kjenner.
  static func erGyldig(_ kode: String) -> Bool { kode == auto || koder.contains(kode) }

  /// Navnet slik det vises i appen, på språket appen står på.
  static func navn(_ kode: String) -> String {
    switch kode {
    case auto: return t("Kjenn igjen selv")
    case "no": return t("Norsk bokmål")
    case "nn": return t("Nynorsk")
    case "en": return t("Engelsk")
    default:
      // Talemodellen bruker «jw» for javanesisk; macOS kaller det «jv».
      let id = kode == "jw" ? "jv" : kode
      if let n = Sprak.locale.localizedString(forLanguageCode: id), n.lowercased() != id { return Tekst.storForbokstav(n) }
      return alle.first { $0.kode == kode }?.engelsk ?? kode
    }
  }

  /// Språket Macen står på, som talespråk. «auto» når talemodellen ikke kjenner det.
  static var systemets: String { kode(for: Locale.preferredLanguages.first ?? "") }

  static func kode(for systemsprak: String) -> String {
    guard !systemsprak.isEmpty, let k = Locale(identifier: systemsprak).language.languageCode?.identifier else { return auto }
    switch k {
    case "nb", "no": return "no"
    case "nn": return "nn"
    case "jv": return "jw"
    case "fil": return "tl"
    default: return koder.contains(k) ? k : auto
    }
  }

  /// Modellen som passer språket: Nasjonalbibliotekets for norsk, den flerspråklige for alt annet.
  static func anbefaltModell(_ kode: String) -> String { erNorsk(kode) ? "nb-large-q5" : "turbo-q5" }

  /// Språkene øverst i lista: Macens språk, engelsk, og norsk når appen eller Macen er norsk.
  static var forst: [String] {
    var ut: [String] = []
    func legg(_ k: String) { if k != auto, !ut.contains(k) { ut.append(k) } }
    if Sprak.erNorsk || Sprak.systemetErNorsk {
      legg("no")
      legg("nn")
      legg("en")
      legg(systemets)
    } else {
      legg(systemets)
      legg("en")
    }
    return ut
  }

  /// Resten, sortert etter navn.
  static var ovrige: [String] {
    let oppe = Set(forst)
    return alle.map(\.kode).filter { !oppe.contains($0) }
      .sorted { navn($0).compare(navn($1), options: [.caseInsensitive, .diacriticInsensitive], locale: Sprak.locale) == .orderedAscending }
  }

  // MARK: Hvilke regler gjelder?

  /// Språket macOS mener teksten er skrevet på («nb», «en», «de» …), eller nil når teksten er for kort til å si.
  static func gjett(_ tekst: String) -> String? {
    guard tekst.count >= 24 else { return nil }
    let g = NLLanguageRecognizer()
    g.processString(tekst)
    guard let (sprak, sikkerhet) = g.languageHypotheses(withMaximum: 1).first, sikkerhet >= 0.6 else { return nil }
    return sprak.rawValue
  }

  /// Gjelder de norske og engelske ordlistene (fyllord, gjentatte småord) for denne teksten?
  /// Med «auto» avgjør teksten selv: norsk, dansk (bokmål leses ofte som dansk) og engelsk får dem.
  static func harOrdlister(_ sprak: String, tekst: String) -> Bool {
    if erNorsk(sprak) || sprak == "en" { return true }
    guard sprak == auto else { return false }
    guard let g = gjett(tekst) else { return true }
    return ["nb", "nn", "no", "da", "en"].contains(g)
  }

  enum Instruks { case norsk, engelsk, ingen }

  /// Språket språkmodellen på Macen får reglene sine på når den rydder en diktering.
  /// .ingen: teksten er på et språk reglene ikke er skrevet for, og da røres den ikke.
  static func instruks(_ sprak: String, tekst: String) -> Instruks {
    if erNorsk(sprak) { return .norsk }
    if sprak == "en" { return .engelsk }
    guard sprak == auto else { return .ingen }
    switch gjett(tekst) {
    case "en": return .engelsk
    case "nb", "nn", "no", "da": return .norsk
    case nil: return Sprak.erNorsk ? .norsk : .engelsk
    default: return .ingen
    }
  }

  /// Der modellen bare sorterer eller følger en instruks (møter, kommandoer, finpuss), holder det
  /// å vite hvilket språk instruksen skal stå på: norsk for norsk tale, ellers engelsk.
  static func engelskInstruks(_ sprak: String) -> Bool {
    if erNorsk(sprak) { return false }
    if sprak == auto { return !Sprak.erNorsk }
    return true
  }
}
