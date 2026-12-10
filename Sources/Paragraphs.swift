import Foundation

// ============================================================
//  ParagraphSplitter: splits long dictations into paragraphs so the text
//  does not arrive as one block. The words are never touched. The only
//  thing that happens is that the space between two sentences becomes an
//  empty line. The order is always the order the speaker said it in.
// ============================================================

enum ParagraphSplitter {

  /// Short dictations stay as one paragraph.
  static let minSentences = 4
  static let minWords = 55

  // MARK: The whole text

  /// The lines that are long enough to split: not lists, not the line before a list.
  static func longLines(_ text: String) -> [String] {
    let lines = text.components(separatedBy: "\n")
    var out: [String] = []
    for (n, line) in lines.enumerated() where canSplit(lines, n) {
      let s = sentences(line)
      if s.count >= minSentences, s.reduce(0, { $0 + Cleanup.wordCount($1) }) >= minWords { out.append(line) }
    }
    return out
  }

  /// «1. Ringe Andreas», but not «3. desember skal vi møtes».
  static func isListLine(_ line: String) -> Bool {
    Cleanup.exists(line, #"^\s*(?:\d{1,2}[.)]\s(?!\s*(?:januar|februar|mars|april|mai|juni|juli|august|september|oktober|november|desember|juledag|plass|klasse|etasje|trinn|gang)(?![\p{L}]))|[-•]\s)"#)
  }

  private static func canSplit(_ lines: [String], _ n: Int) -> Bool {
    if isListLine(lines[n]) { return false }
    if n + 1 < lines.count, isListLine(lines[n + 1]) { return false }
    return !lines[n].trimmingCharacters(in: .whitespaces).isEmpty
  }

  /// Splits each long line into paragraphs. Line breaks the speaker asked for, and lists, are left untouched.
  /// `hints` is the language model's suggestion for where a new topic starts (per line), when it has been asked.
  static func divide(_ text: String, hints: [String: Set<Int>] = [:]) -> String {
    let lines = text.components(separatedBy: "\n")
    var out: [String] = []
    for (n, line) in lines.enumerated() {
      if !canSplit(lines, n) {
        out.append(line)
        continue
      }
      let s = sentences(line)
      let start = breaks(s, hints: hints[line])
      guard start.count > 1 else {
        out.append(line)
        continue
      }
      var paragraphs: [String] = []
      for (k, from) in start.enumerated() {
        let to = k + 1 < start.count ? start[k + 1] : s.count
        paragraphs.append(Script.joinSentences(s[from..<to]))
      }
      out.append(paragraphs.joined(separator: "\n\n"))
    }
    let new = out.joined(separator: "\n")
    // The safeguard: if anything other than whitespace has changed, the text is used as it was.
    return sameCharacters(text, new) ? new : text
  }

  /// True when two texts are equal once all whitespace is removed.
  static func sameCharacters(_ a: String, _ b: String) -> Bool {
    a.filter { !$0.isWhitespace } == b.filter { !$0.isWhitespace }
  }

  /// True when two texts have the same letters and digits in the same order (case-insensitive).
  static func sameWords(_ a: String, _ b: String) -> Bool {
    func clean(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
    return clean(a) == clean(b)
  }

  // MARK: Sentences

  static let abbreviations: Set<String> = [
    "f.eks.", "bl.a.", "dvs.", "ca.", "kl.", "nr.", "evt.", "inkl.", "ekskl.", "mrd.", "mill.", "tlf.", "pga.", "mht.", "ift.",
    "jf.", "o.l.", "m.m.", "mv.", "m.a.o.", "t.o.m.", "f.o.m.", "st.", "gt.", "vs.", "etc.", "e.g.", "i.e.", "mr.", "mrs.", "ms.",
    "sr.", "sra.", "dra.", "sig.", "mme.", "bzw.", "z.b.", "d.h.", "usw.", "inkl.", "np.", "ul.", "t.ex.", "o.a.", "bijv.", "esim.",
    "dr.", "prof.", "no.", "approx.", "inc.", "ltd.", "co.",
    "kr.", "maks.", "hr.", "fr.", "kap.", "pkt.", "p.m.", "a.m.", "u.s.", "o.s.v.",
  ]

  /// Splits one line into sentences. Abbreviations and initials do not split.
  static func sentences(_ line: String) -> [String] {
    let ns = line as NSString
    guard let re = try? NSRegularExpression(pattern: #"(?:[.!?…।۔؟։።]+|(?<=\p{Greek});)["»”)]*\s+(?=["«“„(¿¡]*[\p{Lu}\p{Lo}\d])|[。！？]+[」』”）]*\s*(?=\S)"#) else { return [line] }
    var out: [String] = []
    var pos = 0
    for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
      let to = m.range.location + m.range.length
      let soFar = ns.substring(with: NSRange(location: pos, length: to - pos)).trimmingCharacters(in: .whitespaces)
      let lastWord = (soFar.split(separator: " ").last.map(String.init) ?? "").lowercased()
      let bare = lastWord.trimmingCharacters(in: CharacterSet(charactersIn: "\"»”)(«“"))
      if abbreviations.contains(bare) { continue }
      // “J. K. Rowling”: a single letter followed by a period is an initial.
      if bare.count == 2, bare.hasSuffix("."), bare.first?.isLetter == true { continue }
      if !soFar.isEmpty { out.append(soFar) }
      pos = to
    }
    let rest = ns.substring(from: pos).trimmingCharacters(in: .whitespaces)
    if !rest.isEmpty { out.append(rest) }
    return out
  }

  // MARK: Where paragraphs start

  /// How a sentence that brings up something new starts.
  private static let newTopic = [
    "når det gjelder", "når det kommer til", "angående", "apropos", "i tillegg", "videre", "dessuten", "til slutt", "til sist",
    "avslutningsvis", "for det første", "for det andre", "for det tredje", "det andre", "det neste", "neste punkt", "neste ting",
    "en annen ting", "et annet punkt", "en ting til", "en siste ting", "så til", "over til", "ellers", "oppsummert", "kort sagt",
    "alt i alt", "uansett", "på den andre siden", "på den annen side", "samtidig", "først og fremst", "med tanke på", "så har vi",
    "så er det", "det andre jeg", "det siste", "og så",
    "regarding", "as for", "in addition", "additionally", "furthermore", "moreover", "next", "finally", "lastly", "secondly",
    "thirdly", "another thing", "one more thing", "moving on", "on the other hand", "anyway", "in summary", "to sum up",
    "overall", "first of all", "also",
  ]
  /// How a sentence that follows on from the previous one starts.
  private static let continuationWords = [
    "og", "men", "så", "derfor", "dermed", "fordi", "for", "altså", "likevel", "da", "i så fall", "det vil si", "dvs", "eller",
    "and", "but", "so", "because", "therefore", "then", "which", "or",
  ]
  private static let backReferences = [
    "det", "den", "dette", "disse", "de", "han", "hun", "dem", "der", "her", "slik", "sånn",
    "it", "this", "that", "these", "those", "they", "he", "she",
  ]
  private static let stopWords: Set<String> = [
    "jeg", "vi", "du", "dere", "de", "det", "den", "dette", "disse", "han", "hun", "som", "at", "og", "men", "eller", "for", "fordi",
    "med", "uten", "til", "fra", "på", "av", "om", "ved", "hos", "etter", "før", "over", "under", "mellom", "mot", "en", "et", "ei",
    "er", "var", "har", "hadde", "blir", "ble", "vil", "skal", "skulle", "kan", "kunne", "må", "måtte", "bør", "burde", "ikke",
    "også", "bare", "veldig", "litt", "mye", "mer", "mest", "noe", "noen", "alle", "alt", "hver", "når", "hvor", "hva", "hvem",
    "hvordan", "hvorfor", "her", "der", "nå", "da", "så", "slik", "sånn", "være", "vært", "gjøre", "gjør", "gjort", "få", "får",
    "fikk", "ha", "si", "sier", "sa", "tror", "synes", "mener", "kanskje", "egentlig", "faktisk", "altså", "sin", "sitt", "sine",
    "min", "mitt", "mine", "vår", "vårt", "våre", "din", "ditt", "dine", "seg", "oss", "meg", "deg", "dem", "the", "and", "but",
    "that", "this", "with", "from", "have", "has", "had", "will", "would", "should", "could", "there", "their", "they", "them",
    "what", "when", "where", "which", "about", "into", "than", "then", "also", "just", "very", "some", "more", "been", "were",
    "your", "yours", "ours", "like", "really", "think",
  ]

  private static func word(_ s: String) -> [String] {
    s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
  }

  private static func startsWithAny(_ sentence: String, _ phrases: [String]) -> Bool {
    let o = word(String(sentence.prefix(60)))
    for f in phrases {
      let fo = f.split(separator: " ").map(String.init)
      if o.count >= fo.count, Array(o.prefix(fo.count)) == fo { return true }
    }
    return false
  }

  /// The content words of a sentence, cut down to the stem, so «leveransen» and «leveranser» (the delivery, deliveries) count as the same word.
  private static func stems(_ s: String) -> Set<String> {
    var out = Set<String>()
    for o in word(s) where o.count >= 4 && !stopWords.contains(o) { out.insert(String(o.prefix(5))) }
    return out
  }

  /// How well it fits to start a new paragraph before sentence no. `i`.
  static func score(_ s: [String], before i: Int) -> Double {
    var p = 0.0
    if startsWithAny(s[i], newTopic) {
      p += 3.0
    } else if startsWithAny(s[i], continuationWords) {
      p -= 3.0
    } else if startsWithAny(s[i], backReferences) {
      p -= 1.2
    } else if word(s[i]).prefix(5).contains(where: { $0 == "også" || $0 == "also" }) {
      // «Nettsiden trenger også …» (The website also needs …): the speaker adds a new item.
      p += 1.5
    }
    // If the sentences before and after share few words, the speaker has probably changed topic.
    let before = s[max(0, i - 2)..<i].reduce(into: Set<String>()) { $0.formUnion(stems($1)) }
    let behind = s[i..<min(s.count, i + 2)].reduce(into: Set<String>()) { $0.formUnion(stems($1)) }
    if !before.isEmpty, !behind.isEmpty {
      let similarity = Double(before.intersection(behind).count) / Double(min(before.count, behind.count))
      p += max(-1.5, min(1.2, (0.35 - similarity) * 4))
    }
    // A question belongs with the answer or elaboration that follows.
    if s[i - 1].hasSuffix("?") { p -= 0.8 }
    return p
  }

  /// What a paragraph “costs”: around 55 words is best, very short and very long are worst.
  private static func cost(word w: Int, sentences k: Int) -> Double {
    var c = pow(Double(w - 55) / 38, 2)
    if w > 95 { c += Double(w - 95) / 12 }
    if w < 28 { c += 0.8 }
    if k == 1, w < 22 { c += 2.5 }
    return c
  }

  /// The indices of the sentences that start a paragraph (always with 0 first).
  static func breaks(_ s: [String], hints: Set<Int>? = nil) -> [Int] {
    let n = s.count
    let total = s.map { Cleanup.wordCount($0) }
    guard n >= minSentences, total.reduce(0, +) >= minWords else { return [0] }
    var sum = [0]
    for a in total { sum.append(sum.last! + a) }
    // The language model's suggestions weigh heavily, but the rules still decide the size of the paragraphs.
    let p = (0..<n).map { i -> Double in
      guard i > 0 else { return 0 }
      guard let hints else { return score(s, before: i) }
      return score(s, before: i) + (hints.contains(i) ? 3.5 : -1.0)
    }

    // best[j]: best sum for the first j sentences. from[j]: where the last paragraph starts.
    var best = [Double](repeating: -.infinity, count: n + 1)
    var from = [Int](repeating: 0, count: n + 1)
    best[0] = 0
    for j in 1...n {
      for i in 0..<j {
        let value = best[i] + p[i] - cost(word: sum[j] - sum[i], sentences: j - i)
        if value > best[j] {
          best[j] = value
          from[j] = i
        }
      }
    }
    var start: [Int] = []
    var j = n
    while j > 0 {
      start.append(from[j])
      j = from[j]
    }
    return start.reversed()
  }

  // MARK: Email

  /// The greeting and the sign-off in an email get a line of their own. The words are the same.
  static func email(_ text: String) -> String {
    var t = text
    let greeting = #"^((?:(?i:hei hei|heisann|hei|hallo|god morgen|god dag|god kveld|kjære|hi|hello|hey|dear|good morning))(?:\s+[\p{Lu}][\p{L}\-]+){0,3}\s*[,!])[ \t]+(?=\S)"#
    if let re = try? NSRegularExpression(pattern: greeting),
      let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length))
    {
      let ns = t as NSString
      let head = ns.substring(with: m.range(at: 1))
      let rest = ns.substring(from: m.range.location + m.range.length)
      if Cleanup.wordCount(rest) >= 4, let initial = rest.first {
        t = head + "\n\n" + String(initial).uppercased() + rest.dropFirst()
      }
    }
    let end = #"(?:(?<=[.!?])[ \t]+|\n+)((?i:med vennlig hilsen|vennlig hilsen|beste hilsen|mvh|hilsen|best regards|kind regards|regards|sincerely))[,.]?(?:[ \t]+([\p{Lu}][\p{L}\-]+(?:[ \t]+[\p{Lu}][\p{L}\-]+){0,2}))?\.?\s*$"#
    if let re = try? NSRegularExpression(pattern: end),
      let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length))
    {
      let ns = t as NSString
      let bodyText = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
      let phrase = ns.substring(with: m.range(at: 1))
      let name = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
      if !bodyText.isEmpty {
        t = bodyText + "\n\n" + phrase + (name.isEmpty ? "" : "\n" + name)
      }
    }
    return sameWords(text, t) ? t : text
  }
}
