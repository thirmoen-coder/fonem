import AppKit

// ============================================================
//  English words in Norwegian speech.
//
//  The Norwegian model writes everything. A multilingual model listens to
//  the same audio, and where the two disagree, the multilingual one wins
//  only when all of this holds:
//    • the Norwegian one has written something that is not a word («kustommer», «Adspand»),
//      or an English word it was itself unsure of (“shifted” for “shipped”)
//    • the multilingual one has heard real English words
//    • the two sound alike (same sound, different spelling)
//  Otherwise the Norwegian text is left untouched. Norwegian words are never replaced.
// ============================================================

enum LanguageBlend {
  /// The model that listens alongside the Norwegian one.
  static let supportModel = "turbo-q5"

  /// For measurement only: let the multilingual model listen to everything, even where the Norwegian one needs no help.
  static var alwaysQuery = false

  /// Which model should listen alongside, or nil when it does not apply:
  /// turned off, a language other than Norwegian, the main model is already multilingual, or the model is not downloaded.
  static func support(for i: Settings) -> String? {
    guard i.fixEnglishWords, SpeechLanguage.isNorwegian(i.language),
      let primary = ModelCatalog.find(i.model), primary.norwegian,
      let m = ModelCatalog.find(supportModel), ModelCatalog.isInstalled(m)
    else { return nil }
    return supportModel
  }

  /// Letters and digits only, lowercase: what the words are compared on.
  static func key(_ s: String) -> String {
    String(s.lowercased().filter { $0.isLetter || $0.isNumber })
  }

  /// The word without leading and trailing punctuation (the apostrophe in “let's” is kept).
  static func core(_ s: String) -> String {
    let chars = Array(s)
    guard let a = chars.firstIndex(where: { $0.isLetter || $0.isNumber }),
      let b = chars.lastIndex(where: { $0.isLetter || $0.isNumber })
    else { return "" }
    return String(chars[a...b])
  }

  private static let lock = NSLock()
  private static var remembered: [String: Bool] = [:]

  /// The Norwegian word lists this Mac has. With none of them both are kept: then no word is called
  /// wrong, and nothing is changed.
  private static var norwegianLists: [String] {
    let found = ["nb", "nn"].filter(SpellCheck.hasWordList)
    return found.isEmpty ? ["nb", "nn"] : found
  }

  private static func isSpelled(_ word: String, _ language: [String]) -> Bool {
    let marker = language.joined() + ":" + word
    lock.lock()
    if let response = remembered[marker] { lock.unlock(); return response }
    lock.unlock()
    let spellChecker = NSSpellChecker.shared
    var response = false
    for code in language {
      if spellChecker.checkSpelling(of: word, startingAt: 0, language: code, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound {
        response = true
        break
      }
    }
    lock.lock()
    if remembered.count > 4000 { remembered.removeAll() }
    remembered[marker] = response
    lock.unlock()
    return response
  }

  /// Wakes the macOS spell checker, so the first lookup does not happen in the middle of a dictation.
  static func warmUp() {
    DispatchQueue.global(qos: .utility).async {
      _ = isNorwegian("hei")
      _ = isEnglish("hello")
    }
  }

  /// A Norwegian word or name (Bokmål or Nynorsk).
  static func isNorwegian(_ word: String) -> Bool {
    isSpelled(word, norwegianLists) || isSpelled(word.prefix(1).uppercased() + word.dropFirst(), norwegianLists)
  }

  /// An English word. Also tried in lowercase (“Shop” and “shop” are the same word).
  static func isEnglish(_ word: String) -> Bool {
    isSpelled(word, ["en"]) || isSpelled(word.lowercased(), ["en"])
  }

  private static var ownWords: Set<String> {
    Set(Store.dictionary.value.flatMap { $0.word.split(separator: " ").map { key(String($0)) } }.filter { !$0.isEmpty })
  }

  /// The word roughly as it sounds, whether it is spelled the Norwegian or the English way:
  /// «kustommer» and “customers”, «nao» and “now”, «sjekk» and “check” become (almost) the same.
  static func phonetic(_ s: String) -> String {
    var t = key(s)
    for (from, to) in [
      ("sch", "S"), ("skj", "S"), ("sj", "S"), ("sh", "S"), ("ch", "S"), ("kj", "S"), ("tj", "S"),
      ("ph", "f"), ("ck", "k"), ("ce", "se"), ("ci", "si"), ("cy", "sy"), ("gh", ""),
    ] {
      t = t.replacingOccurrences(of: from, with: to)
    }
    var out: [Character] = []
    for chars in t {
      var new: [Character]
      switch chars {
      case "a", "e", "i", "o", "u", "y", "æ", "ø", "å": new = ["a"]
      case "c", "q": new = ["k"]
      case "w": new = ["v"]
      case "z": new = ["s"]
      case "x": new = ["k", "s"]
      default: new = [chars]
      }
      for n in new where out.last != n { out.append(n) }
    }
    return String(out)
  }

  /// Number of letters that must change to turn one into the other.
  static func distance(_ a: String, _ b: String) -> Int {
    let x = Array(a), y = Array(b)
    if x.isEmpty { return y.count }
    if y.isEmpty { return x.count }
    var previous = Array(0...y.count)
    var thisOne = [Int](repeating: 0, count: y.count + 1)
    for i in 1...x.count {
      thisOne[0] = i
      for j in 1...y.count {
        thisOne[j] = min(previous[j] + 1, thisOne[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
      }
      swap(&previous, &thisOne)
    }
    return previous[y.count]
  }

  struct Rules {
    /// A non-word the Norwegian model is nonetheless this sure of is probably a name. It stays.
    var nameConfidence: Float = 0.92
    /// Below this the multilingual model was only guessing itself. Then it does not get its way.
    var guessThreshold: Float = 0.25
    /// English against English: how unsure the Norwegian model must be, and how sure the multilingual one.
    var norwegianUncertainty: Float = 0.6
    var supportConfidence: Float = 0.75
    /// How different the two may sound (share of the sounds).
    var similarity: Double = 0.5
  }

  /// Should the multilingual model's word `b` replace the Norwegian model's word `a`?
  /// `midSentence` = the words are in the middle of a sentence (a capital first letter then means a name, not the start of a sentence).
  static func shouldSwitch(
    _ a: [EngineWord], _ b: [EngineWord], midSentence: Bool = true, rules: Rules = Rules(),
    norwegian: (String) -> Bool, english: (String) -> Bool, protectedWords: Set<String>
  ) -> Bool {
    guard !a.isEmpty, !b.isEmpty, a.count <= 4, b.count <= 5 else { return false }
    let aKeys = a.map { key($0.text) }, bKeys = b.map { key($0.text) }
    // Plain words only. Numbers and stray punctuation are left alone.
    guard (aKeys + bKeys).allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isLetter) }) else { return false }
    // Words from the user's own dictionary always stay.
    guard !aKeys.contains(where: protectedWords.contains) else { return false }

    // «en kustommer som» is not «customers»: the small words around it would be lost.
    guard a.count == b.count || !aKeys.contains(where: Paster.smallWords.contains) else { return false }

    // The two must sound alike. Cheapest check first.
    let x = phonetic(aKeys.joined()), y = phonetic(bKeys.joined())
    guard Double(distance(x, y)) <= rules.similarity * Double(max(x.count, y.count)) else { return false }

    // The multilingual model must have heard real English: English words only, and at least one that is not also Norwegian.
    // The spell checker is lenient (“ad” and “spend” are accepted as Norwegian), so a phrase the multilingual model
    // wrote with capital first letters mid-sentence (“Ad Spend”) also counts as English.
    let bWords = b.map { core($0.text) }
    let bWeakest = b.map(\.p).min() ?? 0
    let large: (String) -> Bool = { $0.first?.isUppercase == true }
    guard bWeakest >= rules.guessThreshold, bWords.allSatisfy(english) else { return false }
    let clearlyEnglish = bWords.contains(where: { !norwegian($0) })
    let asPhrase = bWords.count >= 2 ? bWords.allSatisfy(large) : (midSentence && large(bWords[0]))
    guard clearlyEnglish || asPhrase else { return false }

    let aWords = a.map { core($0.text) }

    // 1) The Norwegian model has written something that is not a word.
    for (i, word) in aWords.enumerated() where !norwegian(word) && !english(word) && a[i].p < rules.nameConfidence {
      // A capital first letter mid-sentence is a name, unless the other model also wrote it that way.
      let name = large(word) && (midSentence || i > 0)
      if !name || bWords.contains(where: large) { return true }
    }

    // 2) English against English: the Norwegian model hesitated, the multilingual one was sure.
    let aWeakest = a.map(\.p).min() ?? 1
    if clearlyEnglish, aWords.allSatisfy(english), aWords.contains(where: { !norwegian($0) }),
      aWeakest <= rules.norwegianUncertainty, bWeakest >= rules.supportConfidence
    {
      return true
    }
    return false
  }

  /// Does the Norwegian text have anything the multilingual model could fix at all? A non-word,
  /// an English word the model hesitated on, or a word in ALL CAPS. If the answer is no,
  /// the multilingual model does not need to listen, and dictation runs as fast as without it.
  static func mayNeedHelp(
    _ a: [EngineWord], rules: Rules = Rules(),
    norwegian: (String) -> Bool = isNorwegian, english: (String) -> Bool = isEnglish, protectedWords: Set<String>? = nil
  ) -> Bool {
    let protect = protectedWords ?? ownWords
    let start = Date()
    for m in a {
      let k = key(m.text)
      guard !k.isEmpty, k.allSatisfy(\.isLetter), !protect.contains(k) else { continue }
      let word = core(m.text)
      let letters = word.filter(\.isLetter)
      if letters.count >= 3, letters.allSatisfy(\.isUppercase) { return true }
      // If the spell checker hangs, there is no point asking further.
      if Date().timeIntervalSince(start) > timeLimit { return false }
      let no = norwegian(word), en = english(word)
      if !no, !en, m.p < rules.nameConfidence { return true }
      if en, !no, m.p <= rules.norwegianUncertainty { return true }
    }
    return false
  }

  /// Inserts the English words the way the Norwegian ones stood: same punctuation around them, same capitalization.
  static func adapt(_ a: [EngineWord], _ b: [EngineWord]) -> [String] {
    guard let initial = a.first?.text, let isLast = a.last?.text else { return b.map(\.text) }
    let before = String(initial.prefix(while: { !($0.isLetter || $0.isNumber) }))
    let behind = String(isLast.reversed().prefix(while: { !($0.isLetter || $0.isNumber) }).reversed())
    var out: [String] = []
    for (i, m) in b.enumerated() {
      var word = m.text
      // Punctuation the multilingual model put at the edges gives way to what was already there.
      if i == 0 { word = String(word.drop(while: { !($0.isLetter || $0.isNumber) })) }
      if i == b.count - 1 {
        word = String(word.reversed().drop(while: { !($0.isLetter || $0.isNumber) }).reversed())
      }
      // “Shop Now” mid-sentence becomes “shop now” when the Norwegian model wrote it in lowercase.
      let template = core(a[min(i, a.count - 1)].text)
      let k = core(word)
      let heading = k.count > 1 && k.first!.isUppercase && k.dropFirst().allSatisfy { !$0.isUppercase }
      if heading, let f = template.first, f.isLowercase, let location = word.firstIndex(where: \.isLetter) {
        word.replaceSubrange(location...location, with: word[location].lowercased())
      } else if i == 0, let f = template.first, f.isUppercase, let location = word.firstIndex(where: \.isLetter), word[location].isLowercase {
        word.replaceSubrange(location...location, with: word[location].uppercased())
      }
      out.append(word)
    }
    if !out.isEmpty {
      out[0] = before + out[0]
      out[out.count - 1] += behind
    }
    return out
  }

  /// The same word in both, but the Norwegian model wrote it in ALL CAPS and the multilingual one did not:
  /// then it is not an abbreviation, and the multilingual model's spelling is used. The surrounding punctuation stays.
  static func withoutShouting(_ a: String, _ b: String) -> String? {
    let ka = core(a), kb = core(b)
    let letters = ka.filter(\.isLetter)
    guard letters.count >= 3, letters.allSatisfy(\.isUppercase), ka.lowercased() == kb.lowercased(),
      !kb.filter(\.isLetter).allSatisfy(\.isUppercase), let location = a.range(of: ka)
    else { return nil }
    return a.replacingCharacters(in: location, with: kb)
  }

  /// The longest time one merge may spend on spell-checker lookups.
  static let timeLimit: TimeInterval = 0.8

  /// Merges the two models' words. Returns the text and how many places were replaced.
  static func merge(
    norwegian a: [EngineWord], support b: [EngineWord], rules: Rules = Rules(),
    norwegianWord: (String) -> Bool = isNorwegian, isEnglishWord: (String) -> Bool = isEnglish, protectedWords: Set<String>? = nil
  ) -> (text: String, swapped: Int) {
    let untouched = a.map(\.text).joined(separator: " ")
    guard !a.isEmpty, !b.isEmpty else { return (untouched, 0) }
    let protect = protectedWords ?? ownWords
    let aKeys = a.map { key($0.text) }, bKeys = b.map { key($0.text) }
    let n = aKeys.count, m = bKeys.count

    // Longest common sequence of words: what the two agree on.
    var l = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
      for j in stride(from: m - 1, through: 0, by: -1) {
        l[i][j] = aKeys[i] == bKeys[j] ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
      }
    }

    var out: [String] = []
    var swapped = 0
    var i = 0, j = 0
    var blockA: [EngineWord] = [], blockB: [EngineWord] = []
    let start = Date()
    func flushBlock() {
      defer { blockA = []; blockB = [] }
      guard !blockA.isEmpty else { return }
      // Stray punctuation (“…”, “–”) at the edges does not belong to the words. It stays where it was.
      var coreA = blockA[...]
      var before: [String] = [], behind: [String] = []
      while let f = coreA.first, key(f.text).isEmpty { before.append(f.text); coreA = coreA.dropFirst() }
      while let l = coreA.last, key(l.text).isEmpty { behind.insert(l.text, at: 0); coreA = coreA.dropLast() }
      let coreB = blockB.filter { !key($0.text).isEmpty }
      let previous = out.last ?? ""
      let midSentence = !out.isEmpty && !(previous.last.map { ".!?:".contains($0) } ?? false)
      // The spell checker answers in milliseconds. If it hangs, the rest of the text is left untouched.
      let inTime = Date().timeIntervalSince(start) < timeLimit
      out.append(contentsOf: before)
      if inTime, shouldSwitch(Array(coreA), coreB, midSentence: midSentence, rules: rules, norwegian: norwegianWord, english: isEnglishWord, protectedWords: protect) {
        out.append(contentsOf: adapt(Array(coreA), coreB))
        swapped += 1
      } else {
        out.append(contentsOf: coreA.map(\.text))
      }
      out.append(contentsOf: behind)
    }
    while i < n || j < m {
      if i < n, j < m, aKeys[i] == bKeys[j] {
        flushBlock()
        if let calm = withoutShouting(a[i].text, b[j].text) {
          out.append(calm)
          swapped += 1
        } else {
          out.append(a[i].text)
        }
        i += 1
        j += 1
      } else if j < m, i == n || l[i][j + 1] >= l[i + 1][j] {
        blockB.append(b[j])
        j += 1
      } else {
        blockA.append(a[i])
        i += 1
      }
    }
    flushBlock()
    return (swapped > 0 ? out.joined(separator: " ") : untouched, swapped)
  }
}
