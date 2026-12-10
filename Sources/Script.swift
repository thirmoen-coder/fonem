import Foundation

// ============================================================
//  Writing systems. Most of Fonem's rules about spaces, periods and
//  capital letters come from languages written with Latin letters.
//  Here is what differs in the others.
// ============================================================

enum Script {
  /// Chinese and Japanese, with their punctuation: written without spaces, also between sentences.
  /// Korean has spaces and is not included.
  static func isCJK(_ c: Character) -> Bool {
    guard let v = c.unicodeScalars.first?.value else { return false }
    switch v {
    case 0x3130...0x318F: return false  // Hangul letters
    case 0x2E80...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF: return true
    default: return false
    }
  }

  /// Thai, Lao, Burmese and Khmer: no spaces between words, but often one between sentences.
  static func isSoutheastAsian(_ c: Character) -> Bool {
    guard let v = c.unicodeScalars.first?.value else { return false }
    return (0x0E00...0x0EFF).contains(v) || (0x1000...0x109F).contains(v) || (0x1780...0x17FF).contains(v)
  }

  static func isGreek(_ s: String) -> Bool {
    s.unicodeScalars.contains { (0x0370...0x03FF).contains($0.value) || (0x1F00...0x1FFF).contains($0.value) }
  }

  /// Sentences put back after each other. Chinese and Japanese get no space between them.
  static func joinSentences<S: Sequence>(_ sentences: S) -> String where S.Element == String {
    var out = ""
    for s in sentences {
      if let end = out.last, !isCJK(end) { out += " " }
      out += s
    }
    return out
  }

  /// Chinese and Japanese have their own wide punctuation. The speech model often writes the narrow Latin one instead.
  static func fullWidth(_ s: String) -> String {
    guard s.contains(where: { isCJK($0) && $0.isLetter }) else { return s }
    let japanese = s.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
    let wide: [Character: String] = [",": japanese ? "、" : "，", "?": "？", "!": "！", ":": "：", ";": "；"]
    var out = ""
    var previous: Character = " "
    var skipSpace = false
    for c in s {
      if skipSpace, c == " " { continue }
      skipSpace = false
      if let w = wide[c], isCJK(previous) {
        out += w
        skipSpace = true
        previous = "，"
      } else if c == ".", isCJK(previous), previous.isLetter {
        // A period right after the letter; «U.S.» and «3.5» are left alone.
        out += "。"
        skipSpace = true
        previous = "。"
      } else {
        out.append(c)
        previous = c
      }
    }
    return out
  }

  /// What ends a sentence after this letter, or nothing where sentences are written without a mark.
  static func endMark(after c: Character, language: String) -> String {
    guard let v = c.unicodeScalars.first?.value else { return "." }
    if isCJK(c) { return "。" }
    switch v {
    case 0x0900...0x0A7F: return language == "mr" ? "." : "।"  // Hindi, Nepali, Bengali, Punjabi
    case 0x0E00...0x0FFF: return ""  // Thai, Lao, Tibetan
    case 0x1000...0x109F: return "။"
    case 0x1780...0x17FF: return "។"
    case 0x0530...0x058F: return "։"
    case 0x1200...0x139F: return "።"
    case 0x0600...0x06FF: return language == "ur" ? "۔" : "."
    default: return "."
    }
  }

  /// A letter as it looks at the start of a sentence. Turkish has its own «İ», and Georgian has no capital letters there.
  static func capital(_ c: Character, language: String) -> String {
    if language == "tr" || language == "az" { return String(c).uppercased(with: Locale(identifier: language)) }
    return c.unicodeScalars.map { $0.properties.titlecaseMapping }.prefix(1).joined() + String(String.UnicodeScalarView(c.unicodeScalars.dropFirst()))
  }
}
