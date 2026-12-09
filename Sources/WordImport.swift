import Foundation

// ============================================================
//  The dictionary in and out as CSV. One line per word: the word first, then
//  the mishearings it should correct, separated by comma, semicolon or
//  tab:
//      Klaviyo, klavio, klavijo
//      Triple Whale
// ============================================================

enum WordImport {
  static let maxRows = 1000
  static let maxBytes = 3 * 1024 * 1024

  struct Row: Equatable {
    var word: String
    var replaces: [String]
  }

  /// Reads the lines. Empty lines, the header line and words that are too long are skipped.
  static func read(_ text: String) -> [Row] {
    var out: [Row] = []
    var store = Set<String>()
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    for (n, line) in lines.enumerated() {
      guard out.count < maxRows else { break }
      var field = divide(line).map { $0.trimmingCharacters(in: .whitespaces) }
      if n == 0, let f = field.first { field[0] = f.replacingOccurrences(of: "\u{FEFF}", with: "") }
      guard let word = field.first, !word.isEmpty, word.count <= 60 else { continue }
      if n == 0, ["ord", "word", "words", "term", "phrase", "uttrykk"].contains(word.lowercased()) { continue }
      guard store.insert(word.lowercased()).inserted else { continue }
      var failure: [String] = []
      for f in field.dropFirst() where !f.isEmpty && f.count <= 60 && f.lowercased() != word.lowercased() {
        if !failure.contains(where: { $0.lowercased() == f.lowercased() }) { failure.append(f) }
      }
      out.append(Row(word: word, replaces: failure))
    }
    return out
  }

  /// Splits one line into fields. Quoted fields can contain separators, and «""» is a quote mark.
  static func divide(_ line: String) -> [String] {
    var field: [String] = []
    var current = ""
    var inQuote = false
    var chars = Array(line)[...]
    while let t = chars.first {
      chars = chars.dropFirst()
      if inQuote {
        if t == "\"" {
          if chars.first == "\"" {
            current.append("\"")
            chars = chars.dropFirst()
          } else {
            inQuote = false
          }
        } else {
          current.append(t)
        }
      } else if t == "\"", current.trimmingCharacters(in: .whitespaces).isEmpty {
        current = ""
        inQuote = true
      } else if t == "," || t == ";" || t == "\t" {
        field.append(current)
        current = ""
      } else {
        current.append(t)
      }
    }
    field.append(current)
    return field
  }

  /// Adds the rows to the dictionary. Words that already exist keep what they have and get the new mishearings added.
  @discardableResult
  static func merge(_ list: inout [DictionaryEntry], _ rows: [Row]) -> (added: Int, extended: Int) {
    var added = 0, extended = 0
    for r in rows.reversed() {
      if let n = list.firstIndex(where: { $0.word.lowercased() == r.word.lowercased() }) {
        var existing = list[n].replaces.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let countBefore = existing.count
        for f in r.replaces where !existing.contains(where: { $0.lowercased() == f.lowercased() }) { existing.append(f) }
        if existing.count != countBefore {
          list[n].replaces = existing.joined(separator: ", ")
          extended += 1
        }
      } else {
        list.insert(DictionaryEntry(word: r.word, replaces: r.replaces.joined(separator: ", ")), at: 0)
        added += 1
      }
    }
    return (added, extended)
  }

  /// The whole dictionary as CSV, in the same form it is read.
  static func write(_ list: [DictionaryEntry]) -> String {
    func field(_ s: String) -> String {
      s.contains(where: { ",;\t\"\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
    return list.map { o in
      ([o.word] + o.replaces.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }).map(field).joined(separator: ",")
    }.joined(separator: "\n") + "\n"
  }
}
