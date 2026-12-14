import Foundation

// ============================================================
//  Paths, settings and simple JSON storage.
//  Everything lives in ~/Library/Application Support/Fonem/ — nothing
//  leaves the machine.
// ============================================================

enum App {
  static let name = "Fonem"
  static let bundleID = "app.fonem.Fonem"
  static var version: String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
  }
}

enum Paths {
  static let support: URL = {
    // During development FONEM_DATA can point to a separate folder, so real data is not touched.
    if let s = ProcessInfo.processInfo.environment["FONEM_DATA"], !s.isEmpty {
      let u = URL(fileURLWithPath: s, isDirectory: true)
      try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
      return u
    }
    // If the app was called «Tale» on this Mac before, the data follows it here (see Migration.swift).
    Migration.onLaunch()
    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let u = root.appendingPathComponent(App.name, isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  static let models: URL = {
    let u = support.appendingPathComponent("Modeller", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  static func file(_ name: String) -> URL { support.appendingPathComponent(name) }

  /// The resource folder in the app bundle. During development FONEM_RESSURSER can point elsewhere.
  static let resources: URL = {
    if let s = ProcessInfo.processInfo.environment["FONEM_RESSURSER"], !s.isEmpty {
      return URL(fileURLWithPath: s, isDirectory: true)
    }
    return Bundle.main.resourceURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  }()

  static var vadModel: URL { resources.appendingPathComponent("ggml-silero-v6.2.0.bin") }
}

/// Writes to stderr (visible in Console and in test runs).
func log(_ s: @autoclosure () -> String) {
  FileHandle.standardError.write(("[Fonem] " + s() + "\n").data(using: .utf8)!)
}

// MARK: - Settings

/// Where on the screen the pill sits.
enum PillPosition: String, Codable, CaseIterable {
  case bottom = "nede", top = "oppe", left = "venstre", right = "hoyre"

  var name: String {
    switch self {
    case .bottom: return t("Nederst")
    case .top: return t("Øverst")
    case .left: return t("Venstre kant")
    case .right: return t("Høyre kant")
    }
  }
  var isSide: Bool { self == .left || self == .right }
}

/// How the text is cleaned up after transcription.
enum CleanupLevel: String, Codable, CaseIterable {
  case off = "av"      // exactly what the model heard
  case light = "lett"    // rules: filler words, spacing, voice commands
  case smart = "smart"   // rules + the on-device language model (self-corrections, lists)
}

/// The tone of the text, per type of app.
enum WritingStyle: String, Codable, CaseIterable {
  case formal = "formell"      // Capital first letter and full punctuation.
  case casual = "uformell"     // Capital first letter, lighter punctuation (no final period in short messages).
  case veryCasual = "veldig-uformell"  // lowercase, almost no punctuation
}

/// Which key is held down to dictate.
enum HotkeyChoice: String, Codable, CaseIterable {
  case fn = "fn"
  case rightOption = "hoyre-option"
  case rightCommand = "hoyre-kommando"
  case controlOption = "kontroll-option"
  case custom = "egendefinert"
}

struct Settings: Codable, Equatable {
  /// The settings a new installation starts with: speech language and speech model follow the Mac's language.
  /// Norwegian, Swedish and Danish have dedicated local models.
  static func forNewInstall() -> Settings {
    var i = Settings()
    let environment = ProcessInfo.processInfo.environment
    // Test runs with their own data start in Norwegian, so they give the same answers on every machine (FONEM_SPRAK=en asks for English).
    let language = environment["FONEM_SPRAK"] == "en" ? "en" : environment["FONEM_SPRAK"] == "nb" || environment["FONEM_DATA"] != nil ? "no" : SpeechLanguage.systemLanguage
    i.language = language
    i.model = SpeechLanguage.recommendedModel(language)
    return i
  }

  var hotkey: HotkeyChoice = .fn
  /// Custom combination: key code (-1 = modifiers only) and modifier flags.
  var customKeyCode: Int = -1
  var customModifiers: UInt64 = 0
  var customDisplay: String = ""

  var language: String = "no"                 // “auto” or one of the codes in SpeechLanguage.all (no, nn, en, de …)
  var model: String = "nb-large-q5"
  var preferredMultilingualModel: String?
  // Keep explicit choices for Danish and Swedish independent of each other
  // and of the model used for automatic recognition.
  var nordicModelChoices: [String: String]?

  mutating func selectSpeechModel(_ id: String) {
    guard !SpeechLanguage.needsOtherModel(language, id) else { return }
    model = id
    if SpeechLanguage.specialists[language] != nil {
      var choices = nordicModelChoices ?? [:]
      choices[language] = id
      nordicModelChoices = choices
    } else if SpeechLanguage.multilingual(id) { preferredMultilingualModel = id }
  }

  mutating func selectLanguage(_ code: String, isInstalled: (ModelInfo) -> Bool = ModelCatalog.isInstalled) {
    let code = SpeechLanguage.normalized(code)
    if SpeechLanguage.multilingual(model), SpeechLanguage.specialists[language] == nil {
      preferredMultilingualModel = model
    }
    let current = SpeechLanguage.isNorwegian(code) ? model : preferredMultilingualModel ?? model
    if let id = SpeechLanguage.specialists[code], let specialist = ModelCatalog.find(id) {
      if let choice = nordicModelChoices?[code], !SpeechLanguage.needsOtherModel(code, choice),
        let saved = ModelCatalog.find(choice), isInstalled(saved) {
        model = choice
      } else if isInstalled(specialist) {
        model = id
      } else if let candidate = ModelCatalog.find(current), SpeechLanguage.multilingual(current),
        isInstalled(candidate) || (current == preferredMultilingualModel && current == "large-v3-q5") {
        model = current
      } else {
        // Keep existing installations usable offline while offering the new
        // model in Settings. A fresh installation starts with the specialist.
        model = ModelCatalog.all.first { SpeechLanguage.multilingual($0.id) && isInstalled($0) }?.id ?? id
      }
    } else {
      model = SpeechLanguage.model(for: code, after: language, current: current, isInstalled: isInstalled)
    }
    language = code
  }

  var cleanup: CleanupLevel = .smart
  var voiceCommands: Bool = true          // «ny linje», «nytt avsnitt» (new line, new paragraph)
  var removeFillerWords: Bool = true
  var paragraphs: Bool = true                 // split long dictations into paragraphs (the words never change)
  var detectCalls: Bool = true          // offer meeting notes when a call starts
  var blockEmoji: Bool = true              // fn as hotkey: stop the press before macOS opens the emoji picker

  var stylePersonal: WritingStyle = .casual
  var styleWork: WritingStyle = .casual
  var styleEmail: WritingStyle = .formal
  var styleOther: WritingStyle = .formal

  var sounds: Bool = true
  var volume: Double = 0.6
  var muteMedia: Bool = false
  var microphone: String = ""                // device UID, empty = system default
  var alwaysShowPill: Bool = true
  var pillPlacement: PillPosition = .bottom       // where on the screen the pill sits
  var launchAtLogin: Bool = false
  var saveHistory: Bool = true
  var spaceAfter: Bool = true          // add a space after pasted text
  var releaseModelAfterMin: Int = 20      // 0 = always keep in memory
  var backdrop: String = "dis"
  var onboardingDone: Bool = false
  var commandMode: Bool = false          // experimental: hold hotkey + ⌃ and say what to do
  var pressEnter: Bool = false             // experimental: «trykk enter» (press enter) at the end sends the message
  var saveAudio: Bool = true                // keep the recording for 14 days (for “try again”)
  var notepad: Bool = true              // ⌥ S brings up a floating note
  var polish: Bool = false                // experimental: ⌥ 1 fixes typos and punctuation in selected text
  var learnWords: Bool = true                 // suggest words for the dictionary when you correct a dictation
  var fixEnglishWords: Bool = true             // a multilingual model listens alongside and fixes English words in Norwegian speech
  var checkUpdates: Bool = true                 // ask GitHub once a day whether there is a newer version
  var appLanguage: String = "system"          // interface language: system, nb or en (takes effect from next launch)

  init() {}

  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    let s = Settings()
    func read<T: Decodable>(_ k: CodingKeys, _ std: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? std }
    hotkey = try read(.hotkey, s.hotkey)
    customKeyCode = try read(.customKeyCode, s.customKeyCode)
    customModifiers = try read(.customModifiers, s.customModifiers)
    customDisplay = try read(.customDisplay, s.customDisplay)
    language = SpeechLanguage.normalized(try read(.language, s.language))
    // Keep decoding independent of ModelCatalog.all (localized via Store.settings itself).
    let saved = try read(.model, s.model)
    if let prior = try c.decodeIfPresent(String.self, forKey: .preferredMultilingualModel), SpeechLanguage.multilingual(prior) {
      preferredMultilingualModel = prior
    }
    let choices = try c.decodeIfPresent([String: String].self, forKey: .nordicModelChoices)
    nordicModelChoices = choices?.filter { SpeechLanguage.specialists[$0.key] != nil &&
      !SpeechLanguage.needsOtherModel($0.key, $0.value) }
    let candidate = SpeechLanguage.needsOtherModel(language, saved) ? nordicModelChoices?[language] ?? preferredMultilingualModel ?? saved : saved
    model = SpeechLanguage.compatibleModel(candidate, for: language)
    cleanup = try read(.cleanup, s.cleanup)
    voiceCommands = try read(.voiceCommands, s.voiceCommands)
    removeFillerWords = try read(.removeFillerWords, s.removeFillerWords)
    paragraphs = try read(.paragraphs, s.paragraphs)
    detectCalls = try read(.detectCalls, s.detectCalls)
    blockEmoji = try read(.blockEmoji, s.blockEmoji)
    stylePersonal = try read(.stylePersonal, s.stylePersonal)
    styleWork = try read(.styleWork, s.styleWork)
    styleEmail = try read(.styleEmail, s.styleEmail)
    styleOther = try read(.styleOther, s.styleOther)
    sounds = try read(.sounds, s.sounds)
    volume = try read(.volume, s.volume)
    muteMedia = try read(.muteMedia, s.muteMedia)
    microphone = try read(.microphone, s.microphone)
    alwaysShowPill = try read(.alwaysShowPill, s.alwaysShowPill)
    pillPlacement = try read(.pillPlacement, s.pillPlacement)
    launchAtLogin = try read(.launchAtLogin, s.launchAtLogin)
    saveHistory = try read(.saveHistory, s.saveHistory)
    spaceAfter = try read(.spaceAfter, s.spaceAfter)
    releaseModelAfterMin = try read(.releaseModelAfterMin, s.releaseModelAfterMin)
    backdrop = try read(.backdrop, s.backdrop)
    onboardingDone = try read(.onboardingDone, s.onboardingDone)
    commandMode = try read(.commandMode, s.commandMode)
    pressEnter = try read(.pressEnter, s.pressEnter)
    saveAudio = try read(.saveAudio, s.saveAudio)
    notepad = try read(.notepad, s.notepad)
    polish = try read(.polish, s.polish)
    learnWords = try read(.learnWords, s.learnWords)
    fixEnglishWords = try read(.fixEnglishWords, s.fixEnglishWords)
    checkUpdates = try read(.checkUpdates, s.checkUpdates)
    appLanguage = try read(.appLanguage, s.appLanguage)
  }

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case hotkey = "hurtigtast", customKeyCode = "egenTastekode", customModifiers = "egneModifikatorer", customDisplay = "egenVisning", language = "sprak", model = "modell", preferredMultilingualModel = "flersprakligModell", nordicModelChoices = "nordiskeModeller", cleanup = "rydding", voiceCommands = "talekommandoer", removeFillerWords = "fjernFyllord", paragraphs = "avsnitt", detectCalls = "oppdagSamtaler", blockEmoji = "sperrEmoji", stylePersonal = "stilPersonlig", styleWork = "stilJobb", styleEmail = "stilEpost", styleOther = "stilAnnet", sounds = "lyder", volume = "lydstyrke", muteMedia = "dempMedier", microphone = "mikrofon", alwaysShowPill = "visPilleAlltid", pillPlacement = "pilleplass", launchAtLogin = "startVedInnlogging", saveHistory = "lagreHistorikk", spaceAfter = "mellomromEtter", releaseModelAfterMin = "frigjorModellEtterMin", backdrop = "bakgrunn", onboardingDone = "innforingFerdig", commandMode = "kommandomodus", pressEnter = "trykkEnter", saveAudio = "lagreLyd", notepad = "notatblokk", polish = "finpuss", learnWords = "laerOrd", fixEnglishWords = "engelskeOrd", checkUpdates = "sjekkOppdateringer", appLanguage = "appsprak" }
}

// MARK: - JSON store

/// The lock covers the whole read/modify/write transaction. Values in this store
/// have value semantics. Never call into the UI while holding the lock.
final class FileStore<T: Codable> {
  private let url: URL
  private let lock = NSLock()
  private var storedValue: T
  private var unreadable = false
  private var dirty = false
  private var alertScheduled = false

  init(_ fileName: String, standard: T) {
    url = Paths.file(fileName)
    storedValue = standard
    do {
      storedValue = try read()
    } catch CocoaError.fileReadNoSuchFile {
      // Only a missing file is a new installation.
    } catch {
      unreadable = true
      report(error)
    }
  }

  private func read() throws -> T {
    let data = try Data(contentsOf: url)
    do {
      return try JSONDecoder.storage.decode(T.self, from: data)
    } catch let error as DecodingError {
      // Only a single malformed preference in an otherwise valid settings
      // object may be recovered. Never relax decoding of history or notes.
      guard T.self == Settings.self,
        var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { throw error }
      let context: DecodingError.Context
      switch error {
      case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx), .dataCorrupted(let ctx): context = ctx
      default: throw error
      }
      guard let key = context.codingPath.first?.stringValue,
        fields.removeValue(forKey: key) != nil else { throw error }
      // A damaged privacy preference must never silently turn on collection.
      if ["lagreHistorikk", "lagreLyd", "oppdagSamtaler", "laerOrd", "sjekkOppdateringer"].contains(key) {
        fields[key] = false
      }
      let recovered = try JSONDecoder.storage.decode(T.self, from: JSONSerialization.data(withJSONObject: fields))
      let backup = url.appendingPathExtension("bak")
      if (try? Data(contentsOf: backup)) != data {
        let target = FileManager.default.fileExists(atPath: backup.path)
          ? url.appendingPathExtension(UUID().uuidString + ".bak") : backup
        try data.write(to: target, options: .withoutOverwriting)
      }
      log("Recovered one invalid setting. Original preserved in a backup.")
      return recovered
    }
  }

  var value: T { lock.withLock { storedValue } }
  var hasUnsavedChanges: Bool { lock.withLock { dirty } }

  /// A failed read always blocks writes, even if the user has dismissed the alert.
  @discardableResult
  func ready() -> Bool {
    lock.withLock { recoverRead() }
  }

  private func recoverRead() -> Bool {
    guard unreadable else { return true }
    do {
      storedValue = try read()
      unreadable = false
      return true
    } catch {
      report(error)
      return false
    }
  }

  /// Edits either commit to disk or leave the last value intact. For live speech
  /// and notes only, keep a marked, retryable draft if the device cannot write.
  @discardableResult
  func commit(keepingDraft: Bool = false, _ change: (inout T) -> Void) -> Bool {
    lock.withLock { transaction(keepingDraft, change) }
  }

  @discardableResult
  func modify(_ change: (inout T) -> Void) -> T {
    lock.withLock {
      _ = transaction(false, change)
      return storedValue
    }
  }

  private func transaction(_ keepingDraft: Bool, _ change: (inout T) -> Void) -> Bool {
    guard recoverRead() else { return false }
    var next = storedValue
    change(&next)
    do {
      try JSONEncoder.storage.encode(next).write(to: url, options: .atomic)
      storedValue = next
      dirty = false
      return true
    } catch {
      if keepingDraft { storedValue = next; dirty = true }
      report(error)
      return false
    }
  }

  func flush() -> Bool {
    lock.withLock { !dirty || transaction(true, { _ in }) }
  }

  private func report(_ error: Error) {
    let reading = unreadable
    let name = url.lastPathComponent
    log("Storage error for \(name): \(error.localizedDescription)")
    guard !alertScheduled else { return }
    alertScheduled = true
    let pending = dirty
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      let stillRelevant = self.lock.withLock {
        self.alertScheduled = false
        return reading ? self.unreadable : !pending || self.dirty
      }
      guard stillRelevant else { return }
      StorageFeedback.present?(name, reading, pending) {
        self.ready() && self.flush()
      }
    }
  }
}

/// Installed only by the interactive app. Command-line tools never show dialogs.
enum StorageFeedback {
  static var present: ((String, Bool, Bool, @escaping () -> Bool) -> Void)?
}

extension JSONEncoder {
  static let storage: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    e.dateEncodingStrategy = .iso8601
    return e
  }()
}

extension JSONDecoder {
  static let storage: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }()
}

enum Store {
  static let settings = FileStore<Settings>("innstillinger.json", standard: Settings.forNewInstall())
  static let dictionary = FileStore<[DictionaryEntry]>("ordbok.json", standard: [])
  static let snippets = FileStore<[Snippet]>("snarveier.json", standard: [])
  static let history = FileStore<[HistoryEntry]>("historikk.json", standard: [])
  static let statistics = FileStore<Statistics>("statistikk.json", standard: Statistics())
  static let meetings = FileStore<[MeetingNote]>("moter.json", standard: [])
}

// MARK: - Data types

/// A word the app should recognize. With `replaces` set, mishearings are corrected
/// («klavio» → «Klaviyo»); without it the word only helps the model spell correctly.
struct DictionaryEntry: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var word: String
  var replaces: String = ""     // comma-separated list of mishearings
  var created: Date = Date()

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case id = "id", word = "ord", replaces = "erstatter", created = "opprettet" }
}

/// Say the trigger, get the text.
struct Snippet: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var trigger: String
  var text: String
  var created: Date = Date()

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case id = "id", trigger = "utloser", text = "tekst", created = "opprettet" }
}

struct HistoryEntry: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var timestamp: Date = Date()
  var text: String = ""     // what was pasted
  var raw: String = ""       // what the model heard
  var app: String = ""       // the app it was pasted into
  var seconds: Double = 0   // how long the speech lasted
  var word: Int = 0
  var processingMs: Int = 0
  var hasAudio: Bool = false   // the recording is still on disk
  var category: String = ""

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case id = "id", timestamp = "tid", text = "tekst", raw = "raa", app = "app", seconds = "sekunder", word = "ord", processingMs = "behandlingMs", hasAudio = "harLyd", category = "kategori" }
}

/// Counters that live on even if the history is deleted or turned off.
struct Statistics: Codable, Equatable {
  struct Day: Codable, Equatable {
    var word: Int = 0
    var seconds: Double = 0
    var total: Int = 0
  
    /// The names on disk. They never change, so saved data from older versions can be read.
    enum CodingKeys: String, CodingKey { case word = "ord", seconds = "sekunder", total = "antall" }
}
  var days: [String: Day] = [:]     // “2026-12-07” → count
  var apps: [String: Int] = [:]     // app name → words
  var categories: [String: Int] = [:]

  init() {}
  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    days = try c.decodeIfPresent([String: Day].self, forKey: .days) ?? [:]
    apps = try c.decodeIfPresent([String: Int].self, forKey: .apps) ?? [:]
    categories = try c.decodeIfPresent([String: Int].self, forKey: .categories) ?? [:]
  }

  static func key(_ d: Date) -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
  }

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case days = "dager", apps = "apper", categories = "kategorier" }
}
