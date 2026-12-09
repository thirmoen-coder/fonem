import Foundation

// ============================================================
//  The interface language: Norwegian or English.
//
//  All text the user sees is written in Norwegian in the code and wrapped in
//  t("…"). In Norwegian the text is shown as written. In English it is
//  looked up in en.strings (built by build.sh from Localization/en/*.strings),
//  with the Norwegian text as the key.
//
//  Values inserted into the text become {1}, {2} … in the key:
//
//    t("\(count) ord i dag")       key:     "{1} ord i dag"
//                                  English: "{1} {1|word|words} today"
//
//  {1|en|flere} picks a form by the number: the first when the value
//  is 1, otherwise the second. The translation may swap the
//  order of {1} and {2}.
//
//  Tools/l10n-lint.py checks that every key has a
//  translation and that the placeholders match.
// ============================================================

enum Localization {
  /// “nb” or “en”. Decided once when the app starts; a new choice takes effect from the next launch.
  static let code: String = {
    let environment = ProcessInfo.processInfo.environment
    if let s = environment["FONEM_SPRAK"], s == "nb" || s == "en" { return s }
    let choice = Store.settings.value.appLanguage
    if choice == "nb" || choice == "en" { return choice }
    // Test runs with their own data are in Norwegian unless asked otherwise, so they give the same result everywhere.
    if environment["FONEM_DATA"] != nil { return "nb" }
    return systemIsNorwegian ? "nb" : "en"
  }()

  static let isNorwegian = code == "nb"

  /// Is the Mac set to Norwegian (Bokmål or Nynorsk)?
  static var systemIsNorwegian: Bool {
    guard let initial = Locale.preferredLanguages.first?.lowercased() else { return false }
    return ["nb", "nn", "no"].contains { initial == $0 || initial.hasPrefix($0 + "-") || initial.hasPrefix($0 + "_") }
  }

  /// For dates and numbers. In English the format follows the region the Mac is set to.
  static let locale: Locale = {
    if isNorwegian { return Locale(identifier: "nb_NO") }
    let country = Locale.current.region?.identifier ?? "US"
    return Locale(identifier: "en_\(country)")
  }()

  /// The English table: Norwegian text → English text.
  private static let table: [String: String] = {
    guard !isNorwegian else { return [:] }
    let file = Paths.resources.appendingPathComponent("en.strings")
    guard let d = NSDictionary(contentsOf: file) as? [String: String] else {
      log("Could not find the English text (\(file.lastPathComponent)).")
      return [:]
    }
    return d
  }()

  static func translate(_ n: TextKey) -> String {
    let template = isNorwegian ? n.key : (table[n.key] ?? n.key)
    return populate(template, values: n.values, numbers: n.numbers)
  }

  /// Inserts the values into the template: {1} becomes value 1, {1|en|flere} picks a form by the number.
  static func populate(_ template: String, values: [String], numbers: [Double?]) -> String {
    guard template.contains("{") else { return template }
    var out = ""
    out.reserveCapacity(template.count + 16)
    var i = template.startIndex
    while i < template.endIndex {
      let c = template[i]
      guard c == "{", let end = template[i...].firstIndex(of: "}") else {
        out.append(c)
        i = template.index(after: i)
        continue
      }
      let inner = template[template.index(after: i)..<end]
      let parts = inner.split(separator: "|", omittingEmptySubsequences: false)
      if let number = Int(parts[0]), number >= 1, number <= values.count, parts.count == 1 || parts.count == 3 {
        if parts.count == 1 {
          out += values[number - 1]
        } else {
          out += numbers[number - 1] == 1 ? parts[1] : parts[2]
        }
        i = template.index(after: end)
      } else {
        // Not a placeholder: the brace stays as it is.
        out.append(c)
        i = template.index(after: i)
      }
    }
    return out
  }
}

/// A text in the code, with the values to go into it. Only created from a string literal: t("Hei \(name)").
struct TextKey: ExpressibleByStringInterpolation {
  var key: String
  var values: [String] = []
  var numbers: [Double?] = []

  init(stringLiteral v: String) { key = v }
  init(stringInterpolation i: StringInterpolation) {
    key = i.key
    values = i.values
    numbers = i.numbers
  }

  struct StringInterpolation: StringInterpolationProtocol {
    var key = ""
    var values: [String] = []
    var numbers: [Double?] = []

    init(literalCapacity: Int, interpolationCount: Int) {}

    mutating func appendLiteral(_ s: String) { key += s }

    private mutating func appendPart(_ s: String, _ n: Double?) {
      values.append(s)
      numbers.append(n)
      key += "{\(values.count)}"
    }

    mutating func appendInterpolation<T: BinaryInteger>(_ v: T) { appendPart("\(v)", Double(v)) }
    mutating func appendInterpolation(_ v: Double) { appendPart("\(v)", v) }
    /// An already formatted integer (“1 234”, “1,234”) also counts as a number, so {1|en|flere} works with Formatting.numbers.
    mutating func appendInterpolation(_ v: String) { appendPart(v, Self.parseInteger(v)) }

    private static func parseInteger(_ s: String) -> Double? {
      guard !s.isEmpty, s.count <= 20 else { return nil }
      var digits = ""
      var sinceSeparator = 0  // digits since the previous separator
      var hasSeparator = false
      for c in s {
        if c.isASCII, c.isNumber {
          digits.append(c)
          sinceSeparator += 1
        } else if c == " " || c == "\u{00A0}" || c == "\u{202F}" || c == "," || c == "." {
          // Thousands separators only: there must be digits in front, and three digits between each separator.
          if digits.isEmpty || (hasSeparator && sinceSeparator != 3) { return nil }
          hasSeparator = true
          sinceSeparator = 0
        } else {
          return nil
        }
      }
      if digits.isEmpty || (hasSeparator && sinceSeparator != 3) { return nil }
      return Double(digits)
    }

    mutating func appendInterpolation(_ v: Substring) { appendPart(String(v), nil) }
    mutating func appendInterpolation<T>(_ v: T) { appendPart("\(v)", nil) }
  }
}

/// The text in the app's language. The key is the Norwegian text, written as a literal.
func t(_ n: TextKey) -> String { Localization.translate(n) }
