import Foundation

// ============================================================
//  Key points from a meeting note. The language model on the Mac reads
//  one line at a time and answers with only ONE WORD: decided,
//  fact, task or other. Fonem shows the lines that were
//  marked, verbatim. So the model never writes a single
//  sentence itself, and nothing can be made up or twisted.
//  The transcript is never touched.
// ============================================================

enum MeetingSummary {
  static let minWords = 30
  static let minUtterances = 5
  static let maxPoints = 7
  static let maxPointsLong = 10   // meetings with more than 80 lines
  static let maxFollowUps = 5
  static let maxQueried = 500         // so an hour-long meeting does not keep the Mac busy for minutes
  static let minCandidateWords = 5

  enum UtteranceTag: String { case decided = "bestemt", facts = "fakta", task = "oppgave", other = "annet" }

  struct Utterance: Equatable {
    var speaker: String
    var t: Double
    var text: String
    var name: String { speaker == "meg" ? "Meg" : "Andre" }
  }

  /// The transcript split into sentences, with who said them and when. Short answers («Ja, bra.») attach to the following sentence.
  static func utterances(_ lines: [MeetingLine]) -> [Utterance] {
    var out: [Utterance] = []
    for l in lines {
      var sentences: [String] = []
      var current = ""
      let chars = Array(l.text)
      for (i, c) in chars.enumerated() {
        current.append(c)
        let end = ".!?…".contains(c) && (i + 1 == chars.count || chars[i + 1].isWhitespace)
        // «kl. 14» and «ca. 40» are not the end of a sentence.
        let abbreviationDot = c == "." && i + 2 < chars.count && (chars[i + 2].isNumber || chars[i + 2].isLowercase)
        if end, !abbreviationDot {
          sentences.append(current.trimmingCharacters(in: .whitespaces))
          current = ""
        }
      }
      if !current.trimmingCharacters(in: .whitespaces).isEmpty { sentences.append(current.trimmingCharacters(in: .whitespaces)) }
      var pending = ""
      for (n, s) in sentences.enumerated() where !s.isEmpty {
        let combined = pending.isEmpty ? s : pending + " " + s
        if Cleanup.wordCount(combined) < 4, n + 1 < sentences.count {
          pending = combined
        } else {
          out.append(Utterance(speaker: l.speaker, t: l.t, text: combined))
          pending = ""
        }
      }
    }
    return out
  }

  /// Lines worth asking the model about. Questions and short answers are never key points.
  static func candidate(_ r: Utterance) -> Bool {
    let t = r.text.trimmingCharacters(in: .whitespaces)
    let word = Cleanup.wordCount(t)
    return !t.hasSuffix("?") && word >= minCandidateWords && word <= 120
  }

  /// The label in the answer. Answers without one of the four words are discarded.
  static func parse(_ response: String) -> UtteranceTag? {
    let s = response.uppercased()
    let word: [(String, UtteranceTag)] = [
      ("BESTEMT", .decided), ("DECIDED", .decided), ("FAKTA", .facts), ("FACT", .facts), ("OPPGAVE", .task), ("TASK", .task), ("ANNET", .other), ("OTHER", .other),
    ]
    var best: (placement: String.Index, marker: UtteranceTag)? = nil
    for (o, m) in word {
      if let r = s.range(of: o), best == nil || r.lowerBound < best!.placement { best = (r.lowerBound, m) }
    }
    return best?.marker
  }

  private static func matches(_ pattern: String, _ text: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }
  private static let presentTense = "(sender|ringer|sjekker|bestiller|ordner|fikser|lager|skriver|booker|oppdaterer|følger opp|purrer|spør|hører med|tar kontakt|kontakter|undersøker|gir beskjed|melder fra)"  // lang: ok
  private static let infinitiveVerbs = "(sende|ringe|sjekke|bestille|ordne|fikse|lage|skrive|booke|oppdatere|følge opp|purre|spørre|høre med|ta kontakt|kontakte|undersøke|gi beskjed|melde fra)"  // lang: ok
  private static let englishVerbs = "(send|call|check|order|fix|write|book|update|follow up|ask|email)"  // lang: ok

  /// The speaker promises to do something: «jeg sender tilbudet», «så ringer jeg lageret», «jeg skal sjekke det», “I'll send it”.
  static func isPromise(_ text: String) -> Bool {
    matches("\\bjeg\\s+(\\w+\\s+){0,2}" + presentTense + "\\b(?!\\s+ikke)", text) || matches("\\b" + presentTense + "\\s+jeg\\b(?!\\s+ikke)", text)
      || matches("\\bjeg\\s+(skal|kan|må)\\s+(\\w+\\s+){0,2}" + infinitiveVerbs + "\\b", text) || matches("\\bskal\\s+jeg\\s+(\\w+\\s+){0,2}" + infinitiveVerbs + "\\b", text)  // lang: ok
      || matches("\\bI\\s*(['’]ll| will| can)\\s+(\\w+\\s+)?" + englishVerbs + "\\b", text)  // lang: ok
  }

  /// The speaker only says what the meeting is about: «jeg ville gå gjennom leveransen».
  static func isPreamble(_ text: String) -> Bool {
    matches("\\b(jeg|vi)\\s+(ville|lurte|tenkte\\s+vi)\\b", text) || matches("\\b(I|we)\\s+(wanted|was wondering|thought we)\\b", text)  // lang: ok
  }

  /// Fixed rules on top of the model's label, for the mistakes it makes most often.
  static func adjust(_ m: UtteranceTag, _ r: Utterance) -> UtteranceTag {
    if !candidate(r) { return .other }
    // The model often misses promises, so they are recognized by their words, whatever the label.
    if isPromise(r.text) { return .task }
    if isPreamble(r.text) { return .other }
    return m
  }

  /// Even sampling when there are more than there is room for.
  static func thinOut(_ positions: [Int], maximum: Int) -> [Int] {
    guard positions.count > maximum, maximum > 0 else { return maximum > 0 ? positions : [] }
    return (0..<maximum).map { positions[$0 * positions.count / maximum] }
  }

  static func wordCount(_ n: MeetingNote) -> Int { n.lines.reduce(0) { $0 + Cleanup.wordCount($1.text) } }

  static func canSummarize(_ n: MeetingNote) -> Bool { wordCount(n) >= minWords && utterances(n.lines).count >= minUtterances }

  static func line(_ r: Utterance) -> String { "- \(r.name) [\(Meetings.timestamp(r.t))]: \(r.text)" }

  /// Picks the key points. nil when the meeting is too short, when the language model does not answer, or when nothing stands out.
  static func lag(_ n: MeetingNote, language: String, model: ((_ utterance: String, _ previous: String?) async -> String?)? = nil) async -> String? {
    let all = utterances(n.lines)
    guard wordCount(n) >= minWords, all.count >= minUtterances else { return nil }
    let english = SpeechLanguage.usesEnglishInstructions(language)
    // Identical lines (some people repeat themselves) are asked about and shown once.
    var store: Set<String> = []
    let questions = thinOut(all.indices.filter { candidate(all[$0]) && store.insert(all[$0].text.lowercased()).inserted }, maximum: maxQueried)

    var decided: [Int] = [], facts: [Int] = [], tasks: [Int] = []
    var responded = false
    for i in questions {
      let previous = i > 0 ? all[i - 1].text : nil
      let response: String?
      if let model { response = await model(all[i].text, previous) } else { response = await LanguageModel.classifyUtterance(all[i].text, previous: previous, english: english) }
      guard let response else { continue }
      responded = true
      guard let m = parse(response) else { continue }
      switch adjust(m, all[i]) {
      case .decided: decided.append(i)
      case .facts: facts.append(i)
      case .task: tasks.append(i)
      case .other: break
      }
    }
    guard responded, !(decided.isEmpty && facts.isEmpty && tasks.isEmpty) else { return nil }

    // What was decided takes precedence over plain facts when space is tight.
    let maximum = all.count > 80 ? maxPointsLong : maxPoints
    var important = thinOut(decided, maximum: maximum)
    important += thinOut(facts, maximum: maximum - important.count)
    let v = important.sorted()
    let g = thinOut(tasks, maximum: maxFollowUps)
    var out = v.map { line(all[$0]) }
    if !g.isEmpty { out += ["Oppfølging:"] + g.map { line(all[$0]) } }  // lang: ok
    return out.isEmpty ? nil : out.joined(separator: "\n")
  }
}
