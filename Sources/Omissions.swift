import Foundation

// ============================================================
//  Words the speech model skipped.
//
//  The Norwegian model now and then jumps over half a sentence, or writes
//  nothing at all for a stretch it heard perfectly well. It gives no sign
//  of it: the rest of the text looks right, it just starts too late or
//  has a hole in the middle.
//
//  The multilingual model hears the same audio. It spells Norwegian worse,
//  but it rarely skips the same words. Where it has written a whole run of
//  words that the Norwegian one has nothing for, the run is put back in.
//  What the Norwegian model wrote stays, except for a stray word or two
//  standing alone in the middle of a long hole.
// ============================================================

enum Omissions {
  /// Fewer words than this missing is a matter of taste: a model may well leave out an «altså» or a repeated word.
  static let shortest = 4
  /// How sure the multilingual model must be, on average, of the words it puts in.
  static let confidence: Float = 0.6

  struct Hole: Equatable {
    /// Where in the main model's words it goes.
    var at: Int
    /// Stray words there that it replaces (nearly always none).
    var strays = 0
    /// Which of the witness's words are missing.
    var missing: Range<Int>
  }

  private static func key(_ w: EngineWord) -> String { LanguageBlend.key(w.text) }

  private static func alike(_ a: String, _ b: String) -> Bool {
    guard !a.isEmpty, !b.isEmpty else { return false }
    return a == b || Double(LanguageBlend.distance(a, b)) <= 0.34 * Double(max(a.count, b.count))
  }

  /// How many of `a` are found in `b` in the same order.
  private static func common(_ a: [String], _ b: [String]) -> Int {
    guard !a.isEmpty, !b.isEmpty else { return 0 }
    var previous = [Int](repeating: 0, count: b.count + 1)
    for x in a {
      var row = [0]
      for (j, y) in b.enumerated() { row.append(alike(x, y) ? previous[j] + 1 : max(previous[j + 1], row[j])) }
      previous = row
    }
    return previous[b.count]
  }

  /// Where `main` lacks a whole run of words that `witness` heard.
  static func holes(_ main: [EngineWord], _ witness: [EngineWord]) -> [Hole] {
    let a = main.map(key), b = witness.map(key)
    let n = a.count, m = b.count
    guard m >= shortest else { return [] }
    var l = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
      for j in stride(from: m - 1, through: 0, by: -1) {
        l[i][j] = alike(a[i], b[j]) ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
      }
    }
    // The two must be about the same thing. If they agree on little, neither can correct the other.
    guard n == 0 || l[0][0] * 2 >= min(n, m) else { return [] }

    var found: [Hole] = []
    var i = 0, j = 0, fromI = 0, fromJ = 0
    func close() {
      let here = i - fromI, there = j - fromJ
      defer { fromI = i + 1; fromJ = j + 1 }
      // The main model must have (next to) nothing there. Other words for the same thing are no hole.
      guard there >= shortest, here == 0 || (here <= 2 && there >= 8) else { return }
      let run = Array(witness[fromJ..<j]), keys = Array(b[fromJ..<j])
      guard isTrustworthy(run) else { return }
      // «jeg skal, altså jeg skal»: a false start the main model has tidied away. It is not missing.
      // (A long run shares a few small words with whatever is next to it, so there it takes more.)
      let before = Array(a[max(0, fromI - there - 3)..<fromI]), after = Array(a[i..<min(n, i + there + 3)])
      let most = there <= 8 ? there / 2 : there * 3 / 4
      guard common(keys, before) <= most, common(keys, after) <= most else { return }
      found.append(Hole(at: fromI, strays: here, missing: fromJ..<j))
    }
    while i < n, j < m {
      if alike(a[i], b[j]), l[i][j] == l[i + 1][j + 1] + 1 {
        close()
        i += 1
        j += 1
      } else if l[i + 1][j] >= l[i][j + 1] {
        i += 1
      } else {
        j += 1
      }
    }
    i = n
    j = m
    close()
    return found
  }

  /// Is this something a person said, and not something the model made up?
  static func isTrustworthy(_ run: [EngineWord]) -> Bool {
    guard !run.isEmpty else { return false }
    let keys = run.map(key).filter { !$0.isEmpty }
    guard keys.count >= shortest, Set(keys).count * 2 > keys.count else { return false }
    guard run.map(\.p).reduce(0, +) / Float(run.count) >= confidence else { return false }
    return !Cleanup.isHallucination(Cleanup.normalize(run.map(\.text).joined(separator: " ")))
  }

  /// The main model's words with the missing ones put in. nil when nothing is missing.
  static func fill(_ main: [EngineWord], _ witness: [EngineWord]) -> [EngineWord]? {
    let all = holes(main, witness)
    guard !all.isEmpty else { return nil }
    func ends(_ s: String?) -> Bool { s?.last.map { ".!?…".contains($0) } ?? true }
    var out: [EngineWord] = []
    var from = 0
    for h in all {
      out += main[from..<h.at]
      from = h.at + h.strays
      var run = Array(witness[h.missing])
      // A capital letter after a full stop and only there (names keep theirs), and the sentence ends where it ended.
      let startsSentence = ends(out.last?.text)
      if let f = run.first {
        if startsSentence, let c = f.text.firstIndex(where: \.isLetter) { run[0].text.replaceSubrange(c...c, with: f.text[c].uppercased()) }
        else if !startsSentence, h.missing.lowerBound == 0 || ends(witness[h.missing.lowerBound - 1].text) { run[0].text = Paster.continued(f.text) }
      }
      if from < main.count, let last = run.last {
        let nextIsNew = main[from].text.first(where: \.isLetter)?.isUppercase == true
        if !nextIsNew, ends(last.text) { run[run.count - 1].text = String(last.text.reversed().drop(while: { ".!?…".contains($0) }).reversed()) }
        else if nextIsNew, startsSentence, !ends(last.text) { run[run.count - 1].text = String(last.text.reversed().drop(while: { ",;:".contains($0) }).reversed()) + "." }
      }
      out += run
    }
    out += main[from...]
    return out
  }
}
