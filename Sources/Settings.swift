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
  /// Norwegian Mac: Norwegian and the National Library's model. Otherwise the Mac's language and the multilingual model.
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
    func read<T: Decodable>(_ k: CodingKeys, _ std: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? std }
    hotkey = read(.hotkey, s.hotkey)
    customKeyCode = read(.customKeyCode, s.customKeyCode)
    customModifiers = read(.customModifiers, s.customModifiers)
    customDisplay = read(.customDisplay, s.customDisplay)
    language = read(.language, s.language)
    model = read(.model, s.model)
    cleanup = read(.cleanup, s.cleanup)
    voiceCommands = read(.voiceCommands, s.voiceCommands)
    removeFillerWords = read(.removeFillerWords, s.removeFillerWords)
    paragraphs = read(.paragraphs, s.paragraphs)
    detectCalls = read(.detectCalls, s.detectCalls)
    blockEmoji = read(.blockEmoji, s.blockEmoji)
    stylePersonal = read(.stylePersonal, s.stylePersonal)
    styleWork = read(.styleWork, s.styleWork)
    styleEmail = read(.styleEmail, s.styleEmail)
    styleOther = read(.styleOther, s.styleOther)
    sounds = read(.sounds, s.sounds)
    volume = read(.volume, s.volume)
    muteMedia = read(.muteMedia, s.muteMedia)
    microphone = read(.microphone, s.microphone)
    alwaysShowPill = read(.alwaysShowPill, s.alwaysShowPill)
    pillPlacement = read(.pillPlacement, s.pillPlacement)
    launchAtLogin = read(.launchAtLogin, s.launchAtLogin)
    saveHistory = read(.saveHistory, s.saveHistory)
    spaceAfter = read(.spaceAfter, s.spaceAfter)
    releaseModelAfterMin = read(.releaseModelAfterMin, s.releaseModelAfterMin)
    backdrop = read(.backdrop, s.backdrop)
    onboardingDone = read(.onboardingDone, s.onboardingDone)
    commandMode = read(.commandMode, s.commandMode)
    pressEnter = read(.pressEnter, s.pressEnter)
    saveAudio = read(.saveAudio, s.saveAudio)
    notepad = read(.notepad, s.notepad)
    polish = read(.polish, s.polish)
    learnWords = read(.learnWords, s.learnWords)
    fixEnglishWords = read(.fixEnglishWords, s.fixEnglishWords)
    checkUpdates = read(.checkUpdates, s.checkUpdates)
    appLanguage = read(.appLanguage, s.appLanguage)
  }

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case hotkey = "hurtigtast", customKeyCode = "egenTastekode", customModifiers = "egneModifikatorer", customDisplay = "egenVisning", language = "sprak", model = "modell", cleanup = "rydding", voiceCommands = "talekommandoer", removeFillerWords = "fjernFyllord", paragraphs = "avsnitt", detectCalls = "oppdagSamtaler", blockEmoji = "sperrEmoji", stylePersonal = "stilPersonlig", styleWork = "stilJobb", styleEmail = "stilEpost", styleOther = "stilAnnet", sounds = "lyder", volume = "lydstyrke", muteMedia = "dempMedier", microphone = "mikrofon", alwaysShowPill = "visPilleAlltid", pillPlacement = "pilleplass", launchAtLogin = "startVedInnlogging", saveHistory = "lagreHistorikk", spaceAfter = "mellomromEtter", releaseModelAfterMin = "frigjorModellEtterMin", backdrop = "bakgrunn", onboardingDone = "innforingFerdig", commandMode = "kommandomodus", pressEnter = "trykkEnter", saveAudio = "lagreLyd", notepad = "notatblokk", polish = "finpuss", learnWords = "laerOrd", fixEnglishWords = "engelskeOrd", checkUpdates = "sjekkOppdateringer", appLanguage = "appsprak" }
}

// MARK: - JSON store

/// Reads and writes one Codable value to a file. Writing is atomic, so a
/// crash in the middle of saving never leaves half a file.
final class FileStore<T: Codable> {
  private let url: URL
  private let lock = NSLock()
  private var storedValue: T

  init(_ fileName: String, standard: T) {
    url = Paths.file(fileName)
    if let data = try? Data(contentsOf: url), let v = try? JSONDecoder.storage.decode(T.self, from: data) {
      storedValue = v
    } else {
      storedValue = standard
    }
  }

  var value: T {
    lock.lock(); defer { lock.unlock() }
    return storedValue
  }

  /// Changes the value and saves. Returns the new value.
  @discardableResult
  func modify(_ f: (inout T) -> Void) -> T {
    lock.lock()
    f(&storedValue)
    let new = storedValue
    lock.unlock()
    save(new)
    return new
  }

  private func save(_ v: T) {
    do {
      let data = try JSONEncoder.storage.encode(v)
      try data.write(to: url, options: .atomic)
    } catch {
      log("Could not save \(url.lastPathComponent): \(error.localizedDescription)")
    }
  }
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
    days = (try? c.decodeIfPresent([String: Day].self, forKey: .days)) ?? [:]
    apps = (try? c.decodeIfPresent([String: Int].self, forKey: .apps)) ?? [:]
    categories = (try? c.decodeIfPresent([String: Int].self, forKey: .categories)) ?? [:]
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
