import AppKit
import ApplicationServices

// ============================================================
//  Learn words from your corrections. When you correct a word right after
//  a dictation («klavio» → «Klaviyo»), Fonem asks whether the word should
//  go into the dictionary. Nothing is added unless you say yes.
//
//  Fonem only looks at the field the text was pasted into, for half a
//  minute afterwards, and only in apps that expose their text.
//  Nothing is saved until you press «Legg til» (Add).
// ============================================================

enum WordLearning {
  struct Correction: Equatable {
    var heard: String      // what Fonem wrote
    var correct: String    // what you corrected it to
  }

  private static let separators = CharacterSet(charactersIn: ".,;:!?…()[]{}«»\"'“”‘’–—")

  private static func word(_ s: String) -> [String] {
    s.split(whereSeparator: { $0.isWhitespace }).map { String($0).trimmingCharacters(in: separators) }.filter { !$0.isEmpty }
  }

  /// Finds what now stands where the dictation was pasted, based on the text before and after it.
  static func span(field: String, before: String, after: String) -> String? {
    let f = String(before.suffix(40)), e = String(after.prefix(40))
    var start = field.startIndex
    if !f.isEmpty {
      guard let r = field.range(of: f, options: .backwards) else { return nil }
      start = r.upperBound
    }
    var end = field.endIndex
    if !e.isEmpty {
      guard let r = field.range(of: e, range: start..<field.endIndex) else { return nil }
      end = r.lowerBound
    }
    return String(field[start..<end])
  }

  /// Did you correct one word in what was pasted? Then it is a candidate for the dictionary.
  /// Anything else (rewording, new text, several changes, numbers, common short words) gives nil.
  static func findCorrection(pasted: String, current: String) -> Correction? {
    let l = word(pasted), x = word(current)
    guard l.count >= 1, !x.isEmpty, l != x else { return nil }
    var p = 0
    while p < l.count, p < x.count, l[p] == x[p] { p += 1 }
    guard p < l.count else { return nil }  // everything you pasted is still there: you have only kept typing

    for (oldOnes, added) in [(1, 1), (2, 1), (1, 2), (2, 2)] {
      guard p + oldOnes <= l.count, p + added <= x.count else { continue }
      let rest = Array(l[(p + oldOnes)...])
      let after = Array(x[(p + added)...])
      // The rest of the dictation must be untouched. What you typed afterwards is allowed.
      guard after.count >= rest.count, Array(after.prefix(rest.count)) == rest else { continue }
      // If the last word was the one corrected, we cannot tell the correction from new text when more follows it.
      if rest.isEmpty, after.count > 0 { continue }
      let heard = l[p..<(p + oldOnes)].joined(separator: " ")
      let correct = x[p..<(p + added)].joined(separator: " ")
      guard isAcceptable(heard: heard, correct: correct, atStart: p == 0 || isSentenceEnd(pasted, beforeWord: p)) else { return nil }
      return Correction(heard: heard, correct: correct)
    }
    return nil
  }

  /// Is the word at position `n` the first in a sentence?
  private static func isSentenceEnd(_ text: String, beforeWord n: Int) -> Bool {
    let raw = text.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.trimmingCharacters(in: separators).isEmpty }
    guard n > 0, n - 1 < raw.count, let isLast = raw[n - 1].last else { return true }
    return ".!?:…".contains(isLast)
  }

  private static func isAcceptable(heard: String, correct: String, atStart: Bool) -> Bool {
    guard heard != correct, correct.count >= 2, correct.count <= 60, heard.count <= 60 else { return false }
    guard correct.contains(where: { $0.isLetter }), heard.contains(where: { $0.isLetter }) else { return false }
    if correct.contains(where: { $0.isNumber }) || heard.contains(where: { $0.isNumber }) { return false }
    let a = heard.lowercased().filter { $0.isLetter }, b = correct.lowercased().filter { $0.isLetter }
    if a == b {
      // Only upper/lower case (or hyphens and spaces) changed: «vacova» → «Vacova», «va cova» → «Vacova».
      // A capital letter at the start of a sentence is not a proper noun.
      if heard.lowercased() == correct.lowercased(), atStart { return false }
      return heard.lowercased() != correct.lowercased() || correct.contains(where: { $0.isUppercase })
    }
    // Common short words are fixed by grammar, not by the dictionary («og» → «å»).
    if Paster.smallWords.contains(heard.lowercased()) || Paster.smallWords.contains(correct.lowercased()) { return false }
    // It must resemble what was heard. A completely different word is a rewording.
    let longest = max(a.count, b.count)
    guard longest >= 3 else { return false }
    return Double(Polish.distance(a, b)) / Double(longest) <= 0.5
  }

  /// What happens in the dictionary. If what Fonem wrote is a real word, only the new word is added
  /// (so the speech model recognizes it). If it is not a word, it is also corrected to the new one from now on.
  static func alsoReplaces(_ r: Correction, validator: (String) -> Bool = Polish.isValidWord) -> Bool {
    let parts = r.heard.split(separator: " ").map(String.init)
    return parts.count > 1 || !parts.allSatisfy(validator)
  }

  /// Is the word (with this mishearing) already in the dictionary?
  static func isKnown(_ r: Correction, i dictionary: [DictionaryEntry], validator: (String) -> Bool = Polish.isValidWord) -> Bool {
    guard let o = dictionary.first(where: { $0.word.lowercased() == r.correct.lowercased() }) else { return false }
    if o.word != r.correct { return false }
    let variants = o.replaces.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    return variants.contains(r.heard.lowercased()) || !alsoReplaces(r, validator: validator)
  }

  @discardableResult
  static func append(_ r: Correction, i list: inout [DictionaryEntry], replace: Bool) -> DictionaryEntry {
    if let n = list.firstIndex(where: { $0.word.lowercased() == r.correct.lowercased() }) {
      list[n].word = r.correct
      var variants = list[n].replaces.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      if replace, !variants.contains(where: { $0.lowercased() == r.heard.lowercased() }), r.heard.lowercased() != r.correct.lowercased() {
        variants.append(r.heard)
        list[n].replaces = variants.joined(separator: ", ")
      }
      return list[n]
    }
    let new = DictionaryEntry(word: r.correct, replaces: replace && r.heard.lowercased() != r.correct.lowercased() ? r.heard : "")
    list.insert(new, at: 0)
    return new
  }

  // MARK: The watch after a paste

  private static var watcher = 0
  private(set) static var suggestion: Correction?
  private static let ko = DispatchQueue(label: "app.fonem.ordlaering", qos: .utility)

  /// Called right after a dictation is pasted. Follows the field for half a minute.
  static func follow(pasted: String, focus: FocusInfo) {
    halt()
    guard Store.settings.value.learnWords, let before = focus.before, !focus.isSecureField, focus.isKnownTextField == true else { return }
    let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    guard word(text).count >= 1, text.count <= 4000 else { return }
    watcher += 1
    let thisOne = watcher
    let after = focus.after ?? ""
    var previous: String?
    var round = 0
    func next() {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
        guard thisOne == watcher, round < 15 else { return }
        round += 1
        guard Dictation.shared.phase == .idle else { return }  // a new dictation has started: this one is done
        let note = focus.notepad
        let noteText = note ? Notepad.shared.text : nil
        if note, !Notepad.shared.isShown { return }
        ko.async {
          let field = noteText ?? fieldValue(bundleID: focus.bundleID)
          DispatchQueue.main.async {
            guard thisOne == watcher, let field else { return }  // the field is gone or another app is in front
            defer { previous = field }
            // Only once the text has been still for two seconds are you done correcting.
            guard field == previous, let current = span(field: field, before: before, after: after),
              let r = findCorrection(pasted: text, current: current), !isKnown(r, i: Store.dictionary.value)
            else { next(); return }
            suggest(r)
          }
        }
      }
    }
    next()
  }

  static func halt() {
    watcher += 1
  }

  private static func suggest(_ r: Correction) {
    suggestion = r
    let replace = alsoReplaces(r)
    Dictation.shared.showCard(
      Card(
        kind: .hint, heading: t("Legg «\(r.correct)» til i ordboka?"),
        text: replace ? t("Da blir «\(r.heard)» til «\(r.correct)» heretter.") : t("Da kjenner Fonem igjen ordet neste gang."),
        button: t("Legg til"), handling: "laer-ord", seconds: 9))
  }

  /// The button in the card.
  static func accept() {
    guard let r = suggestion else { return }
    suggestion = nil
    let replace = alsoReplaces(r)
    guard Store.dictionary.commit({ append(r, i: &$0, replace: replace) }) else { return }
    AppModel.shared.refresh()
    Dictation.shared.showCard(Card(heading: t("«\(r.correct)» ligger i ordboka"), seconds: 2.4))
  }

  /// The text in the focused field, if the app in front is still the one the dictation went to.
  private static func fieldValue(bundleID: String) -> String? {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundleID else { return nil }
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(axApp, 0.25)
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    let field = v as! AXUIElement
    AXUIElementSetMessagingTimeout(field, 0.25)
    var subrole: CFTypeRef?
    if AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole) == .success, (subrole as? String) == (kAXSecureTextFieldSubrole as String) { return nil }
    var total: CFTypeRef?
    if AXUIElementCopyAttributeValue(field, kAXNumberOfCharactersAttribute as CFString, &total) == .success, let n = total as? Int, n > 30_000 { return nil }
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &value) == .success, let s = value as? String, s.count <= 30_000 else { return nil }
    return s
  }
}
