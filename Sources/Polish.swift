import AppKit
import Foundation

// ============================================================
//  Polish: select text, press ⌥ 1, and the language model on the Mac
//  fixes typos, punctuation and capitalization.
//  It is not allowed to rewrite. Every word in the answer is checked against
//  the original: only words the macOS spell checker considers
//  misspelled may be corrected, all others are put back as you wrote
//  them. If words are missing, or new ones have appeared, the answer is discarded.
//  Line breaks and paragraphs are kept character for character.
// ============================================================

enum Polish {
  static let maxWords = 1200
  static let chunkWords = 120

  struct Bit: Equatable {
    var text: String
    var polishText: Bool      // false = spaces, line breaks and anything else that must stay completely untouched
  }

  struct PolishResult {
    var text: String
    var chunks = 0       // chunks sent to the model
    var changed = 0      // chunks that were actually corrected
    var rejected = 0      // chunks where the answer was discarded by the guard
    var response = 0        // chunks the model answered
  }

  /// Splits the text into chunks the model can handle. The chunks joined together are always exactly the text.
  static func chunks(_ text: String, maxWords: Int = chunkWords) -> [Bit] {
    var out: [Bit] = []
    func append(_ s: Substring, polishText: Bool) {
      guard !s.isEmpty else { return }
      if !polishText, let isLast = out.last, !isLast.polishText {
        out[out.count - 1].text += s
      } else {
        out.append(Bit(text: String(s), polishText: polishText))
      }
    }
    /// Separates out leading and trailing whitespace, so the model only gets the text itself.
    func appendCore(_ s: Substring) {
      let before = s.prefix(while: { $0.isWhitespace })
      let rest = s.dropFirst(before.count)
      let trailingLength = rest.reversed().prefix(while: { $0.isWhitespace }).count
      let core = rest.dropLast(trailingLength)
      append(before, polishText: false)
      append(core, polishText: core.contains(where: { $0.isLetter }))
      append(rest.suffix(trailingLength), polishText: false)
    }

    var lineStart = text.startIndex
    while lineStart < text.endIndex {
      let lineEnd = text[lineStart...].firstIndex(where: { $0.isNewline }) ?? text.endIndex
      let line = text[lineStart..<lineEnd]
      if Cleanup.wordCount(String(line)) <= maxWords {
        appendCore(line)
      } else {
        // Long line: split by sentences and gather them into chunks of a suitable size.
        var start = line.startIndex
        var word = 0
        var i = line.startIndex
        var previousWasEndMark = false
        var inWord = false
        while i < line.endIndex {
          let c = line[i]
          if c.isWhitespace {
            if inWord { word += 1; inWord = false }
            if previousWasEndMark, word >= maxWords / 2 {
              appendCore(line[start..<i])
              start = i
              word = 0
            }
          } else {
            inWord = true
            previousWasEndMark = ".!?…".contains(c)
          }
          i = line.index(after: i)
        }
        appendCore(line[start..<line.endIndex])
      }
      if lineEnd < text.endIndex {
        let next = text.index(after: lineEnd)
        append(text[lineEnd..<next], polishText: false)
        lineStart = next
      } else {
        lineStart = lineEnd
      }
    }
    return out
  }

  static func wordList(_ s: String) -> [String] {
    s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
  }

  /// The number of characters that must change to turn a into b. Two adjacent letters that have swapped places count as one error.
  static func distance(_ a: String, _ b: String) -> Int {
    let x = Array(a), y = Array(b)
    if x.isEmpty { return y.count }
    if y.isEmpty { return x.count }
    var d = [[Int]](repeating: [Int](repeating: 0, count: y.count + 1), count: x.count + 1)
    for i in 0...x.count { d[i][0] = i }
    for j in 0...y.count { d[0][j] = j }
    for i in 1...x.count {
      for j in 1...y.count {
        let stepCost = x[i - 1] == y[j - 1] ? 0 : 1
        d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + stepCost)
        if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
      }
    }
    return d[x.count][y.count]
  }

  /// The same word, possibly with a typo fixed. Short words and numbers must be identical:
  /// «ti» and «to» (ten, two), «han» and «hun» (he, she) are different words, not typos.
  static func sameWords(_ a: String, _ b: String) -> Bool {
    if a == b { return true }
    let longest = max(a.count, b.count)
    if longest <= 3 || abs(a.count - b.count) > 2 { return false }
    if a.contains(where: { $0.isNumber }) || b.contains(where: { $0.isNumber }) { return false }
    let tolerance = longest <= 6 ? 1 : longest <= 11 ? 2 : 3
    return distance(a, b) <= tolerance
  }

  struct Word {
    var location: Range<String.Index>
    var text: String     // as written
    var key: String    // lowercase, without punctuation
  }

  static func wordsWithPositions(_ s: String) -> [Word] {
    var out: [Word] = []
    var start: String.Index?
    var i = s.startIndex
    while i <= s.endIndex {
      let inWord = i < s.endIndex && (s[i].isLetter || s[i].isNumber)
      if inWord, start == nil { start = i }
      if !inWord, let from = start {
        out.append(Word(location: from..<i, text: String(s[from..<i]), key: s[from..<i].lowercased()))
        start = nil
      }
      if i == s.endIndex { break }
      i = s.index(after: i)
    }
    return out
  }

  /// Split compounds: «data maskin» in one text and «datamaskin» in the other count as the same word.
  static func combine(_ a: [Word], against b: [Word], i text: String) -> [Word] {
    let others = Set(b.map { $0.key })
    var out: [Word] = []
    var i = 0
    while i < a.count {
      if i + 1 < a.count, !others.contains(a[i].key), others.contains(a[i].key + a[i + 1].key) {
        let location = a[i].location.lowerBound..<a[i + 1].location.upperBound
        out.append(Word(location: location, text: String(text[location]), key: a[i].key + a[i + 1].key))
        i += 2
      } else {
        out.append(a[i])
        i += 1
      }
    }
    return out
  }

  /// The macOS spell checker: is this a word in Bokmål, Nynorsk or English?
  /// Names are also tried with a capital initial. Words in Fonem's own dictionary are always valid.
  static func isValidWord(_ word: String) -> Bool {
    if ownWords.contains(word.lowercased()) { return true }
    let spellChecker = NSSpellChecker.shared
    let former = [word, word.prefix(1).uppercased() + word.dropFirst()]
    for language in ["nb", "nn", "en"] {
      for form in former {
        if spellChecker.checkSpelling(of: form, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound {
          return true
        }
      }
    }
    return false
  }

  private static var ownWords: Set<String> {
    Set(Store.dictionary.value.flatMap { $0.word.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init) })
  }

  /// The guard. Goes through the answer word by word against the original and returns the text that can safely be inserted,
  /// or nil when the answer must be discarded.
  ///  • The same word (only capitalization or the punctuation around it changed): accepted.
  ///  • A misspelled word corrected to a real word that resembles it: accepted.
  ///  • Anything else (a real word or name swapped out): the word is put back as it was.
  ///  • Words that are missing or added, or many swapped words: the whole answer is discarded.
  static func protect(input: String, out response: String, validator: (String) -> Bool = isValidWord) -> String? {
    let out = response.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !out.isEmpty, !out.contains("```"), !out.contains("<") else { return nil }
    if out.contains(where: { $0.isNewline }), !input.contains(where: { $0.isNewline }) { return nil }
    let rawA = wordsWithPositions(input), rawB = wordsWithPositions(out)
    guard !rawA.isEmpty, !rawB.isEmpty else { return nil }
    let a = combine(rawA, against: rawB, i: input), b = combine(rawB, against: rawA, i: out)
    guard a.count == b.count else { return nil }

    var restored: [(Range<String.Index>, String)] = []
    for (from, to) in zip(a, b) where from.key != to.key {
      if sameWords(from.key, to.key), !validator(from.text), validator(to.text) { continue }
      // Put the word back. If it now comes first in a sentence, it keeps the capital initial.
      var prior = from.text
      if let f = to.text.first, f.isUppercase, let g = prior.first, g.isLowercase { prior = g.uppercased() + prior.dropFirst() }
      restored.append((to.location, prior))
    }
    // Many swapped words mean the answer is a rewrite: then the punctuation cannot be trusted either.
    guard restored.count <= max(1, a.count / 5) else { return nil }
    var safe = out
    for (location, prior) in restored.reversed() { safe.replaceSubrange(location, with: prior) }
    return safe
  }

  /// Polishes the text chunk by chunk. nil when the language model answered nothing.
  static func execute(_ text: String, language: String, model: ((String) async -> String?)? = nil, validator: (String) -> Bool = isValidWord) async -> PolishResult? {
    var r = PolishResult(text: "")
    for bit in chunks(text) {
      guard bit.polishText else {
        r.text += bit.text
        continue
      }
      r.chunks += 1
      let response: String?
      if let model { response = await model(bit.text) } else { response = await LanguageModel.proofread(bit.text, english: SpeechLanguage.usesEnglishInstructions(language)) }
      guard let response else {
        r.text += bit.text
        continue
      }
      r.response += 1
      let new = response.trimmingCharacters(in: .whitespacesAndNewlines)
      if new == bit.text {
        r.text += bit.text
      } else if let safe = protect(input: bit.text, out: new, validator: validator) {
        r.text += safe
        if safe != bit.text { r.changed += 1 }
      } else {
        r.text += bit.text
        r.rejected += 1
      }
    }
    return r.chunks > 0 && r.response == 0 ? nil : r
  }
}
