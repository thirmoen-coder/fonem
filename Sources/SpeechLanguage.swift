import Foundation
import NaturalLanguage

// ============================================================
//  The languages you can dictate in.
//
//  The speech model (Whisper) knows a hundred languages. The Norwegian
//  models from the National Library of Norway are best at Norwegian; the
//  multilingual one handles the rest.
//
//  The cleanup rules (filler words, small words, the instructions for the language model
//  on the Mac) are written for Norwegian and English. In other languages
//  only what is safe everywhere is used, so no words disappear
//  because they resemble a Norwegian «eh».
// ============================================================

enum SpeechLanguage {
  static let auto = "auto"

  /// The codes the speech model knows, with an English name as a fallback when macOS has no name for the language.
  static let all: [(code: String, english: String)] = [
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

  static let codes = Set(all.map(\.code))

  static func isNorwegian(_ code: String) -> Bool { code == "no" || code == "nn" }

  /// Valid choice: “auto” or a language the speech model knows.
  static func isValid(_ code: String) -> Bool { code == auto || codes.contains(code) }

  /// The name as shown in the app, in the app's language.
  static func name(_ code: String) -> String {
    switch code {
    case auto: return t("Kjenn igjen selv")
    case "no": return t("Norsk bokmål")
    case "nn": return t("Nynorsk")
    case "en": return t("Engelsk")
    default:
      // The speech model uses “jw” for Javanese; macOS calls it “jv”.
      let id = code == "jw" ? "jv" : code
      if let n = Localization.locale.localizedString(forLanguageCode: id), n.lowercased() != id { return Formatting.capitalizeFirst(n) }
      return all.first { $0.code == code }?.english ?? code
    }
  }

  /// The Mac's language, as a speech language. “auto” when the speech model does not know it.
  static var systemLanguage: String { code(for: Locale.preferredLanguages.first ?? "") }

  static func code(for systemLocale: String) -> String {
    guard !systemLocale.isEmpty, let k = Locale(identifier: systemLocale).language.languageCode?.identifier else { return auto }
    switch k {
    case "nb", "no": return "no"
    case "nn": return "nn"
    case "jv": return "jw"
    case "fil": return "tl"
    default: return codes.contains(k) ? k : auto
    }
  }

  /// The model that suits the language: the National Library's for Norwegian, the multilingual one for everything else.
  static func recommendedModel(_ code: String) -> String { isNorwegian(code) ? "nb-large-q5" : "turbo-q5" }

  /// The languages at the top of the list: the Mac's language, English, and Norwegian when the app or the Mac is Norwegian.
  static var atStart: [String] {
    var out: [String] = []
    func appendPart(_ k: String) { if k != auto, !out.contains(k) { out.append(k) } }
    if Localization.isNorwegian || Localization.systemIsNorwegian {
      appendPart("no")
      appendPart("nn")
      appendPart("en")
      appendPart(systemLanguage)
    } else {
      appendPart(systemLanguage)
      appendPart("en")
    }
    return out
  }

  /// The rest, sorted by name.
  static var otherLanguages: [String] {
    let top = Set(atStart)
    return all.map(\.code).filter { !top.contains($0) }
      .sorted { name($0).compare(name($1), options: [.caseInsensitive, .diacriticInsensitive], locale: Localization.locale) == .orderedAscending }
  }

  // MARK: Which rules apply?

  /// The language macOS thinks the text is written in (“nb”, “en”, “de” …), or nil when the text is too short to tell.
  static func guess(_ text: String) -> String? {
    guard text.count >= 24 else { return nil }
    let g = NLLanguageRecognizer()
    g.processString(text)
    guard let (language, confidence) = g.languageHypotheses(withMaximum: 1).first, confidence >= 0.6 else { return nil }
    return language.rawValue
  }

  /// Do the Norwegian and English word lists (filler words, repeated small words) apply to this text?
  /// With “auto” the text decides: Norwegian, Danish (Bokmål is often read as Danish) and English get them.
  static func hasWordLists(_ language: String, text: String) -> Bool {
    if isNorwegian(language) || language == "en" { return true }
    guard language == auto else { return false }
    // Too short to tell. «Um» and «em» are ordinary words in German and Portuguese, so it depends on the Mac.
    guard let g = guess(text) else { return Localization.isNorwegian || isNorwegian(systemLanguage) || systemLanguage == "en" }
    return ["nb", "nn", "no", "da", "en"].contains(g)
  }

  enum Instruction { case norwegian, english, noChange }

  /// The language the on-device language model gets its rules in when it cleans up a dictation.
  /// .noChange: the text is in a language the rules are not written for, so it is left alone.
  static func instruction(_ language: String, text: String) -> Instruction {
    if isNorwegian(language) { return .norwegian }
    if language == "en" { return .english }
    guard language == auto else { return .noChange }
    switch guess(text) {
    case "en": return .english
    case "nb", "nn", "no", "da": return .norwegian
    case nil: return Localization.isNorwegian ? .norwegian : .english
    default: return .noChange
    }
  }

  /// Where the model only sorts or follows an instruction (meetings, commands, polish), it is enough
  /// to know which language the instruction should be in: Norwegian for Norwegian speech, otherwise English.
  static func usesEnglishInstructions(_ language: String) -> Bool {
    if isNorwegian(language) { return false }
    if language == auto { return !Localization.isNorwegian }
    return true
  }
}
