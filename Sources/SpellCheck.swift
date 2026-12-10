import AppKit

/// What the macOS spell checker on this Mac can answer.
///
/// macOS downloads word lists for the languages the Mac is set up with. A Mac in English lists Norwegian
/// as available without having the words, and asked about a language like that the spell checker says that
/// every word is correct. So the list is tried first, with something that is not a word in any language.
enum SpellCheck {
  private static let lock = NSLock()
  private static var found: Set<String> = []

  static func hasWordList(_ language: String) -> Bool {
    lock.lock()
    let known = found.contains(language)
    lock.unlock()
    if known { return true }
    // Only a yes is remembered: macOS can fetch the list while Fonem is running.
    guard !accepts("qzxwvk", language) else { return false }
    lock.lock()
    found.insert(language)
    lock.unlock()
    return true
  }

  static func accepts(_ word: String, _ language: String) -> Bool {
    NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
  }

  /// The languages a word is looked up in when you dictate in `spoken`, or nothing when this Mac cannot
  /// tell words from non-words in that language. Then every word has to count as a real one.
  static func languages(spoken: String, hasList: (String) -> Bool = hasWordList) -> [String] {
    let own = SpeechLanguage.isNorwegian(spoken) || spoken == SpeechLanguage.auto ? ["nb", "nn"] : [spoken]
    guard own.contains(where: hasList) else { return [] }
    return (["nb", "nn", "en"] + own.filter { !["nb", "nn", "en"].contains($0) }).filter(hasList)
  }
}
