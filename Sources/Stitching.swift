import Foundation

// ============================================================
//  Long dictations are transcribed in chunks while you speak, so the
//  text is ready when you stop. A chunk often ends in the middle of a
//  sentence, and a speech model that hears half a sentence guesses: it
//  ends it with a period, and misses the words closest to the cut.
//
//  So every chunk also hears the last seconds of the one before. Here
//  the two are joined where they agree, word by word. The half sentence
//  is then written by the pass that heard all of it.
// ============================================================

enum Stitcher {
  /// How far back a new chunk listens, and the most the speech model gets in one go (its window is 30 seconds).
  static let overlapSeconds = 6.5
  static let longestSeconds = 29.5
  /// A chunk in a dictation is never longer than this, so there is room for the overlap.
  static let chunkSeconds = 24

  // MARK: Audio

  /// The end of the previous chunk, to be heard again in front of a chunk of `own` samples.
  /// It starts where it is quietest, so it does not begin in the middle of a word. Empty when there is no room.
  static func lead(_ previous: [Float], own: Int) -> [Float] {
    let rate = SpeechEngine.rate
    let room = Int(longestSeconds * Double(rate)) - own
    let most = min(Int(overlapSeconds * Double(rate)), room, previous.count)
    guard most >= rate * 3 / 2 else { return [] }
    let audio = Array(previous.suffix(most))
    // The whole of a short chunk is already cut at a pause.
    guard most < previous.count else { return audio }
    return Array(audio[Dictation.quietestPoint(Array(audio[..<(most * 2 / 5)]))...])
  }

  // MARK: Words

  struct Token: Equatable {
    var text: String
    var key: String
  }

  static func tokens(_ s: String) -> [Token] {
    s.split(whereSeparator: { $0.isWhitespace }).map { Token(text: String($0), key: LanguageBlend.key(String($0))) }
  }

  /// The most words a person can say in this time.
  static func reach(_ seconds: Double) -> Int { Int(seconds * 4.5) + 4 }

  /// The text without the words that will be heard again. Used as context for the speech model:
  /// if it has already seen the words, it may leave them out.
  static func withoutTail(_ text: String, seconds: Double) -> String {
    tokens(text).dropLast(reach(seconds)).map(\.text).joined(separator: " ")
  }

  /// Languages written without spaces between words cannot be compared this way.
  static func canJoin(_ text: String) -> Bool {
    let words = tokens(text)
    return words.count >= 3 && text.count / words.count < 20
  }

  /// Divides a joined text in two after the sentence that the first text ended in.
  static func divide(_ joined: String, after first: String) -> (String, String) {
    let s = ParagraphSplitter.sentences(joined)
    let words = Cleanup.wordCount(first) - 2
    var sum = 0
    var n = 0
    while n < s.count, n == 0 || sum < words {
      sum += Cleanup.wordCount(s[n])
      n += 1
    }
    return (s[..<n].joined(separator: " "), s[n...].joined(separator: " "))
  }

  /// Joins two texts where the last `seconds` of the first were heard again at the start of the second.
  /// nil when the two do not clearly agree. Then nothing is guessed, and the chunk is transcribed on its own.
  static func join(_ first: String, _ second: String, seconds: Double) -> String? {
    let a = tokens(first), b = tokens(second)
    guard !a.isEmpty, !b.isEmpty else { return nil }
    let start = max(0, a.count - reach(seconds)), end = min(b.count, reach(seconds))
    let n = a.count - start, m = end

    func alike(_ x: String, _ y: String) -> Bool { !x.isEmpty && (x == y || Polish.sameWords(x, y)) }

    // The longest common sequence of words.
    var l = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
      for j in stride(from: m - 1, through: 0, by: -1) {
        l[i][j] = alike(a[start + i].key, b[j].key) ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
      }
    }
    var pairs: [(i: Int, j: Int)] = []
    var i = 0, j = 0
    while i < n, j < m {
      if alike(a[start + i].key, b[j].key), l[i][j] == l[i + 1][j + 1] + 1 {
        pairs.append((start + i, j))
        i += 1
        j += 1
      } else if l[i + 1][j] >= l[i][j + 1] {
        i += 1
      } else {
        j += 1
      }
    }
    guard pairs.count >= 3 else { return nil }

    // Only words that stand next to another word they agree on can be trusted.
    // One word in common («og», «det») can be a coincidence.
    var steady: [Int] = []
    for k in pairs.indices {
      let before = k > 0 && pairs[k - 1].i == pairs[k].i - 1 && pairs[k - 1].j == pairs[k].j - 1
      let after = k + 1 < pairs.count && pairs[k + 1].i == pairs[k].i + 1 && pairs[k + 1].j == pairs[k].j + 1
      if before || after, a[pairs[k].i].key == b[pairs[k].j].key { steady.append(k) }
    }
    guard let f = steady.first, let last = steady.last, steady.count >= 3 else { return nil }

    // Both must be about the same words all the way. Where they differ, the second may have heard another word than the first,
    // but it must not have skipped any: then words would be lost. And the first must not lack what the second begins with.
    var previous = (i: pairs[f].i, j: pairs[f].j)
    for p in pairs[(f + 1)...] {
      let lost = (p.i - previous.i - 1) - (p.j - previous.j - 1)
      // «fonem.tom app» heard again as «funnet i en punktum app»: more words the second time is no loss.
      guard lost <= 2, lost >= -4 else { return nil }
      previous = p
    }
    let after = a[(previous.i + 1)...], ahead = b[..<pairs[f].j]
    guard after.count <= 3, ahead.count <= 3 else { return nil }
    // «… Ring henne først.» + «Ring henne først. …»: what comes last in the first text comes first in the second.
    // Then the words they agree on are not the ones that were heard twice.
    let ends = Set(after.map(\.key).filter { $0.count >= 3 })
    guard !ahead.contains(where: { ends.contains($0.key) }) else { return nil }
    guard steady.count * 2 >= a.count - pairs[f].i - 2, last >= f else { return nil }

    // Switch in the middle: the first text has heard what comes before, the second what comes after.
    let k = steady[steady.count / 2]
    var out = a[..<pairs[k].i].map(\.text)
    if k > 0, pairs[k - 1].i == pairs[k].i - 1, pairs[k - 1].j == pairs[k].j - 1, a[pairs[k - 1].i].key == b[pairs[k - 1].j].key, !out.isEmpty {
      // The punctuation in front of the switch belongs to the second text as well. The capital letter stays.
      let old = out[out.count - 1], new = b[pairs[k - 1].j].text
      out[out.count - 1] = LanguageBlend.core(old) + String(new.reversed().prefix(while: { !($0.isLetter || $0.isNumber) }).reversed())
      let opening = String(old.prefix(while: { !($0.isLetter || $0.isNumber) }))
      out[out.count - 1] = opening + out[out.count - 1]
    }
    out += b[pairs[k].j...].map(\.text)
    return out.joined(separator: " ")
  }

  // MARK: What is finished

  private static let startsSomethingJoined =
    #"^(?:(?:en|ett|one)(?=,)|nei|eller|rettere|stryk|glem|jeg mener|jeg mente|unnskyld|og to|og tre|og fire|to|tre|fire|fem|punkt|nummer|for det|no|or|scratch|never mind|i mean|two|three|four|and|second|third|number|ny linje|nytt avsnitt|ny paragraf|linjeskift|new line|newline|new paragraph)(?![\p{L}\p{N}])"#
  private static let endsWithCommand = #"(?:ny linje|nytt avsnitt|ny paragraf|linjeskift|new line|newline|new paragraph)\s*[.,!?;:…]*\s*$"#

  /// Splits off the whole sentences at the start that no later chunk will touch, so they can be cleaned up while you speak.
  /// At least `keep` words are held back, and sentences that belong together (a correction, a list) are not separated.
  static func settled(_ text: String, keep: Int) -> (done: String, rest: String) {
    let s = ParagraphSplitter.sentences(text)
    var held = 0
    var n = s.count
    while n > 0 {
      held += Cleanup.wordCount(s[n - 1])
      n -= 1
      if held >= keep { break }
    }
    while n > 0, Cleanup.exists(s[n], startsSomethingJoined) || Cleanup.exists(s[n - 1], endsWithCommand) { n -= 1 }
    guard n > 0 else { return ("", text) }
    return (s[..<n].joined(separator: " "), s[n...].joined(separator: " "))
  }
}
