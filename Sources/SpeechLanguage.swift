import Foundation
import NaturalLanguage

// ============================================================
//  The languages you can dictate in.
//
//  The speech model (Whisper) knows a hundred languages. The Norwegian
//  models handle Norwegian, Edda handles Danish and KB-Whisper handles
//  Swedish. Multilingual models also support automatic detection.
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

  /// These two fine-tunes only support their own language. Never use them for
  /// automatic detection or as the Norwegian model's English-language helper.
  static let specialists = ["da": "da-edda-q5", "sv": "sv-kb-q5"]

  static func specialistLanguage(_ id: String) -> String? {
    specialists.first(where: { $0.value == id })?.key
  }

  static func recommendedModel(_ code: String) -> String {
    specialists[code] ?? (isNorwegian(code) ? "nb-large-q5" : "turbo-q5")
  }

  /// A saved region tag can come from an older client. Unknown tags must not force Norwegian.
  static func normalized(_ code: String) -> String {
    let tag = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return isValid(tag) ? tag : self.code(for: tag)
  }

  // No ModelCatalog lookup during settings decoding: localized names depend on Store.settings.
  static func multilingual(_ id: String) -> Bool { id == "turbo-q5" || id == "large-v3-q5" }

  /// NB can translate foreign speech into Norwegian even with translate=false.
  /// A missing multilingual model is still the user's choice. Show the download
  /// action for that model rather than silently substituting another one.
  static func compatibleModel(_ current: String, for code: String) -> String {
    if multilingual(current) || specialists[code] == current { return current }
    if isNorwegian(code), current.hasPrefix("nb-") { return current }
    return recommendedModel(code)
  }

  static func model(for code: String, after old: String, current: String, isInstalled: (ModelInfo) -> Bool) -> String {
    guard isNorwegian(code) else { return compatibleModel(current, for: code) }
    let selected = ModelCatalog.find(current)
    if let selected, isInstalled(selected), selected.norwegian || (isNorwegian(old) && multilingual(current)) { return current }
    let best = ModelCatalog.all.filter { $0.norwegian && isInstalled($0) }
    if let local = best.first(where: { $0.id == recommendedModel(code) }) ?? best.first { return local.id }
    if let selected, multilingual(current), isInstalled(selected) { return current }
    if let local = ModelCatalog.all.first(where: { multilingual($0.id) && isInstalled($0) }) { return local.id }
    return recommendedModel(code)
  }

  static func needsOtherModel(_ code: String, _ model: String) -> Bool {
    compatibleModel(model, for: code) != model
  }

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
    appendPart("da")
    appendPart("sv")
    return out
  }

  /// The rest, sorted by name.
  static var otherLanguages: [String] {
    let top = Set(atStart)
    return all.map(\.code).filter { !top.contains($0) }
      .sorted { name($0).compare(name($1), options: [.caseInsensitive, .diacriticInsensitive], locale: Localization.locale) == .orderedAscending }
  }

  // MARK: An example for the speech model

  /// A short example the speech model sees first, in the languages where it otherwise leaves out the punctuation.
  /// The model copies the style, so in Chinese it also decides between simplified and traditional characters.
  static func example(_ code: String, systemLanguages: [String] = Locale.preferredLanguages) -> String? {
    switch code {
    case "zh": return traditionalChinese(systemLanguages) ? "你好，今天怎麼樣？我很好，謝謝。" : "你好，今天怎么样？我很好，谢谢。"
    case "yue": return "你好，你今日點呀？我幾好，唔該。"
    case "ja": return "こんにちは、お元気ですか？はい、元気です。"
    case "ar": return "مرحبا، كيف حالك اليوم؟ أنا بخير، شكرا."
    case "hi": return "नमस्ते, आप कैसे हैं? मैं ठीक हूँ। धन्यवाद।"
    case "vi": return "Xin chào, bạn khỏe không? Tôi khỏe. Cảm ơn."
    default: return nil
    }
  }

  /// Taiwan, Hong Kong and Macau write traditional characters.
  static func traditionalChinese(_ systemLanguages: [String]) -> Bool {
    guard let first = systemLanguages.first(where: { $0.hasPrefix("zh") || $0.hasPrefix("yue") }) else { return false }
    return Locale.Language(identifier: first).maximalIdentifier.contains("Hant")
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

  /// Never send detected Danish through Norwegian rewriting. A short or inconclusive
  /// auto result is not evidence of the language of the Mac's interface.
  static func forRules(_ chosen: String, heard: String?) -> String {
    guard chosen == auto, let heard, codes.contains(heard) else { return chosen }
    return heard
  }

  static func hasWordLists(_ language: String, text: String) -> Bool {
    if language == auto { return ["nb", "nn", "no", "en"].contains(guess(text) ?? "") }
    return isNorwegian(language) || language == "en"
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
    case "nb", "nn", "no": return .norwegian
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
