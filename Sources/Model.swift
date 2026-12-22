import AppKit
import SwiftUI
import UniformTypeIdentifiers

// ============================================================
//  What the window shows, and what the window can do.
//
//  One model mirrors the app's state (settings, permissions,
//  history, numbers) and receives everything the user does in the window.
//  The views read from here and call the methods here; nothing in
//  the views talks directly to the store.
//
//  (The app is built without Xcode. Then the macro behind @State is not available,
//  so all state lives in ObservableObject classes.)
// ============================================================

struct ModelStatus: Equatable, Identifiable {
  var info: ModelInfo
  var installed: Bool
  var selected: Bool
  var id: String { info.id }
}

struct Notice: Equatable {
  var id = UUID()
  var text: String
  var failure = false
}

/// The numbers on Home and Insights, computed from the counters the app keeps.
struct KeyStats: Equatable {
  var word = 0
  var seconds = 0.0
  var total = 0
  var todayWords = 0
  var todayCount = 0
  var streak = 0
  var wordsPerMinute = 0.0
  var savedSeconds = 0.0
  var activeDays = 0

  init(_ s: Statistics = Statistics()) {
    for d in s.days.values {
      word += d.word
      seconds += d.seconds
      total += d.total
      if d.total > 0 { activeDays += 1 }
    }
    let calendar = Calendar.current
    var day = Date()
    if let today = s.days[Statistics.key(day)] {
      todayWords = today.word
      todayCount = today.total
    } else {
      // The day has not started: the streak is counted from yesterday.
      day = calendar.date(byAdding: .day, value: -1, to: day) ?? day
    }
    while s.days[Statistics.key(day)] != nil {
      streak += 1
      guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
      day = previous
    }
    wordsPerMinute = seconds >= 20 ? Double(word) / (seconds / 60) : 0
    // Time saved: the same typed on a keyboard at 40 words per minute.
    savedSeconds = max(0, Double(word) / 40 * 60 - seconds)
  }
}

/// The form for a word in the dictionary.
final class WordForm: ObservableObject {
  @Published var isPresented = false
  @Published var id = ""
  @Published var word = ""
  @Published var replaces = ""
  @Published var failure = ""
}

/// The form for a shortcut.
final class SnippetForm: ObservableObject {
  @Published var isPresented = false
  @Published var id = ""
  @Published var trigger = ""
  @Published var text = ""
  @Published var failure = ""
}

/// The level from the microphone while it is being tested. A separate class, so only the meter is redrawn.
final class LevelMeter: ObservableObject {
  @Published var level: Double = 0
  @Published var isOn = false
}

final class AppModel: ObservableObject {
  static let shared = AppModel()

  // MARK: Navigation and what applies only to the window

  @Published var page: String? = "hjem"
  @Published var selectedTab = "generelt"
  @Published var searchText = ""
  @Published var visibleCount = 60
  @Published var timeRange = "30d"
  @Published var styleCategory = "personlig"
  @Published var onboardingStep = 0
  /// During development: show the onboarding even if it is completed.
  @Published var forceOnboarding = false
  @Published var testText = ""
  @Published var testWorked = false
  @Published var isCapturingKey = false
  @Published var notice: Notice?
  @Published var rawShown: Set<String> = []
  @Published var player: String?
  @Published var busy: String?
  @Published var rowToDelete: HistoryEntry?
  @Published var meetings: [MeetingNote] = []
  @Published var activeMeeting: String?
  @Published var meetingSeconds = 0
  @Published var meetingEnding = false
  @Published var meetingHearsOthers = false
  @Published var meetingMicrophone = ""
  @Published var openMeeting: String?
  @Published var meetingToDelete: MeetingNote?
  @Published var summarizingID: String?
  @Published var confirmDeleteAll = false
  @Published var selectedBar: String?

  let wordForm = WordForm()
  let feedbackForm = FeedbackForm()
  let snippetForm = SnippetForm()
  let meter = LevelMeter()

  // MARK: The mirror of the app

  @Published var i = Store.settings.value
  @Published var hotkey = "fn"
  @Published var phase: Dictation.Phase = .idle
  @Published var microphone = "ikke-spurt"
  @Published var accessibility = false
  /// The user has asked for Accessibility in this session without it taking effect. Then «Rett opp» (Fix) is shown.
  @Published var accessAttempted = false
  @Published var isListening = false
  /// Other copies of Fonem on this Mac. macOS can list each of them under Accessibility, and the switch
  /// that is turned on may belong to another copy than the one running.
  @Published var otherCopies: [String] = []
  @Published var models: [ModelStatus] = []
  @Published var microphones: [AudioDevice] = []
  @Published var defaultMicrophone = ""
  @Published var languageModelReady = false
  @Published var languageModelStatus = ""
  @Published var competitors: [String] = []
  @Published var fnUsage: Int?
  @Published var pillHidden = false
  @Published var downloading: String?
  @Published var downloadProgress: Double = 0
  @Published var usingBackup = false
  @Published var downloadError: String?
  @Published var statistics = Statistics()
  @Published var numbers = KeyStats()
  @Published var rows: [HistoryEntry] = []
  @Published var rowCount = 0
  @Published var dictionary: [DictionaryEntry] = []
  @Published var snippets: [Snippet] = []

  /// Only for screenshots during development, and only with test data (FONEM_DATA): the name in the greeting.
  /// Then the permissions are also shown as granted, and the greeting is always «God morgen» (Good morning).
  static let demoName: String? = {
    let environment = ProcessInfo.processInfo.environment
    return environment["FONEM_DATA"] != nil ? environment["FONEM_DEMONAVN"] : nil
  }()

  let firstName = AppModel.demoName ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
  let version = App.version

  private var noticeTimer: DispatchWorkItem?
  private var playTimer: DispatchWorkItem?
  private var volumeTimer: DispatchWorkItem?

  private init() { refresh() }

  /// Sets a value only when it is new, so the window is not redrawn for no reason.
  private func new<T: Equatable>(_ path: ReferenceWritableKeyPath<AppModel, T>, _ value: T) {
    if self[keyPath: path] != value { self[keyPath: path] = value }
  }

  // MARK: Refresh

  /// Fetches everything again from the app.
  func refresh() {
    refreshStatus()
    let s = Store.statistics.value
    if s != statistics {
      statistics = s
      numbers = KeyStats(s)
    } else if numbers.todayWords > 0, s.days[Statistics.key(Date())] == nil {
      numbers = KeyStats(s)  // The day has rolled over since last time.
    }
    let all = Store.history.value
    new(\.rowCount, all.count)
    if #available(macOS 26.0, *), rows != all, GlassState.shared.window != nil {
      GlassState.shared.reconcile(all)
      rawShown.formIntersection(Set(all.map(\.id)).union(GlassState.shared.drafts.map(\.id)))
    }
    new(\.rows, all)
    new(\.dictionary, Store.dictionary.value)
    new(\.snippets, Store.snippets.value)
  }

  /// What can change outside the app: permissions, microphones, other apps.
  func refreshStatus() {
    let input = Store.settings.value
    new(\.i, input)
    new(\.hotkey, Hotkey.shortcutLabel(input))
    new(\.phase, Dictation.shared.phase)
    new(\.meetings, Store.meetings.value)
    new(\.summarizingID, Meetings.summarizingID)
    new(\.activeMeeting, MeetingRecorder.shared.activeID)
    new(\.meetingSeconds, Int(MeetingRecorder.shared.seconds))
    new(\.meetingEnding, MeetingRecorder.shared.finishing)
    new(\.meetingHearsOthers, MeetingRecorder.shared.hearsOthers)
    new(\.meetingMicrophone, MeetingRecorder.shared.microphoneName)
    let isDemo = AppModel.demoName != nil
    new(\.microphone, isDemo ? "gitt" : Permissions.microphone)
    new(\.accessibility, isDemo || Permissions.hasAccessibility)
    new(\.isListening, isDemo || Dictation.shared.hotkeyRunning)
    new(\.otherCopies, isDemo || accessibility ? [] : Permissions.otherCopies)
    new(\.models, ModelCatalog.all.map { ModelStatus(info: $0, installed: ModelCatalog.isInstalled($0), selected: $0.id == input.model) })
    new(\.microphones, AudioDevices.inputs())
    new(\.defaultMicrophone, AudioDevices.defaultInput()?.name ?? "")
    new(\.languageModelReady, LanguageModel.isAvailable)
    new(\.languageModelStatus, LanguageModel.status)
    new(\.competitors, Permissions.competitors)
    new(\.fnUsage, Permissions.fnUsage)
    new(\.pillHidden, Overlay.shared.isPillHidden)
    let n = ModelDownloader.shared
    new(\.downloading, n.active)
    new(\.usingBackup, n.usingBackup)
    new(\.downloadProgress, n.active == nil ? 0 : n.progress)
    new(\.downloadError, n.failure)
    if phase != .idle, meter.isOn { stopMicTest() }
  }

  func phaseChanged() {
    new(\.phase, Dictation.shared.phase)
    if phase != .idle, meter.isOn { stopMicTest() }
  }

  /// A dictation is finished and saved.
  func rowAdded(_ row: HistoryEntry) {
    if !i.onboardingDone { testWorked = true }
    refresh()
  }

  // MARK: Derived

  var selectedModel: ModelStatus? { models.first { $0.selected } }
  var modelReady: Bool { models.contains { $0.selected && $0.installed } }
  var missingMicrophone: Bool { microphone != "gitt" }
  /// The emoji picker can pop up: the block is off, or macOS did not accept the choice.
  var fnWarning: Bool { i.hotkey == .fn && fnUsage != 0 }
  /// Fonem itself has turned off the emoji picker on fn in macOS.
  var fnBlocked: Bool { i.hotkey == .fn && i.blockEmoji && fnUsage == 0 && FnKeyGuard.setByApp }

  /// What the sidebar says at the bottom: is the app ready, is it listening, is something missing?
  var status: (tone: Color, text: String, keyStroke: Bool) {
    switch phase {
    case .recording, .handsFree: return (Palette.audioRecording, t("Lytter …"), false)
    case .processing: return (Palette.audioRecording, t("Skriver …"), false)
    case .idle: break
    }
    if missingMicrophone || !accessibility { return (Palette.warning, t("Mangler tillatelser"), false) }
    if !modelReady { return (Palette.warning, t("Mangler talemodell"), false) }
    if !isListening { return (Palette.warning, t("Hurtigtasten lytter ikke"), false) }
    return (Palette.success, t("Klar. Hold"), true)
  }

  var matches: [HistoryEntry] {
    let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return rows }
    return rows.filter { $0.text.lowercased().contains(q) || $0.app.lowercased().contains(q) }
  }

  var wordMatches: [DictionaryEntry] {
    let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return dictionary }
    return dictionary.filter { $0.word.lowercased().contains(q) || $0.replaces.lowercased().contains(q) }
  }

  // MARK: Messages

  func si(_ text: String, failure: Bool = false) {
    noticeTimer?.cancel()
    let b = Notice(text: text, failure: failure)
    withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) { notice = b }
    let dismiss = DispatchWorkItem { [weak self] in
      guard let self, self.notice?.id == b.id else { return }
      withAnimation(.easeOut(duration: 0.22)) { self.notice = nil }
    }
    noticeTimer = dismiss
    DispatchQueue.main.asyncAfter(deadline: .now() + (failure ? 5.2 : 2.2), execute: dismiss)
  }

  // MARK: Settings

  func store(_ changeObserver: (inout Settings) -> Void) {
    guard Store.settings.ready() else { return }
    let old = Store.settings.value
    var changed = old
    changeObserver(&changed)
    guard changed != old else { return }
    guard Store.settings.commit({ $0 = changed }) else { i = old; return }
    AppCore.settingsChanged(from: old, to: changed)
  }

  /// A binding straight to one field in the settings.
  func field<T>(_ path: WritableKeyPath<Settings, T>) -> Binding<T> {
    Binding(get: { self.i[keyPath: path] }, set: { new in self.store { $0[keyPath: path] = new } })
  }

  /// The volume is saved only once the slider has been still for a moment.
  var volume: Binding<Double> {
    Binding(
      get: { self.i.volume },
      set: { new in
        self.i.volume = new
        self.volumeTimer?.cancel()
        let save = DispatchWorkItem { self.store { $0.volume = new } }
        self.volumeTimer = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: save)
      })
  }

  func goTo(_ new: String) {
    if page != new {
      if #available(macOS 26.0, *), GlassState.shared.working || GlassState.shared.editing != nil { return }
      searchText = ""
      visibleCount = 60
      page = new
    }
  }

  // MARK: History

  func copy(_ r: HistoryEntry) {
    Paster.copy(r.text)
    si(t("Kopiert"))
  }

  func toggleRaw(_ id: String) {
    if rawShown.contains(id) { rawShown.remove(id) } else { rawShown.insert(id) }
  }

  func play(_ r: HistoryEntry) {
    playTimer?.cancel()
    if player == r.id {
      player = nil
      Dictation.shared.stopPlayback()
      return
    }
    guard Dictation.shared.playRecording(r.id) else {
      si(t("Opptaket finnes ikke lenger."), failure: true)
      Store.history.modify { list in
        if let n = list.firstIndex(where: { $0.id == r.id }) { list[n].hasAudio = false }
      }
      refresh()
      return
    }
    player = r.id
    let done = DispatchWorkItem { [weak self] in
      if self?.player == r.id { self?.player = nil }
    }
    playTimer = done
    DispatchQueue.main.asyncAfter(deadline: .now() + max(1, r.seconds) + 0.4, execute: done)
  }

  func retry(_ r: HistoryEntry) {
    guard busy == nil else { return }
    busy = r.id
    Dictation.shared.retry(r.id) { [weak self] row in
      DispatchQueue.main.async {
        guard let self else { return }
        self.busy = nil
        self.refresh()
        if row != nil {
          self.si(t("Transkribert på nytt"))
        } else {
          self.si(t("Opptaket finnes ikke lenger, eller det var ingen tale i det."), failure: true)
        }
      }
    }
  }

  // MARK: Meetings

  func startMeeting() {
    let call = CallWatcher.shared.active
    _ = MeetingRecorder.shared.start(app: call?.app ?? "", fromCall: call != nil)
    refreshStatus()
  }

  func stopMeeting() {
    // Start and Stop are the same button in the toolbar: a double-click must not stop what it just started.
    guard MeetingRecorder.shared.seconds > 1 else { return }
    Meetings.stop()
    refreshStatus()
  }

  func summarize(_ n: MeetingNote) {
    guard LanguageModel.isAvailable else {
      si(t("Språkmodellen på Macen er ikke klar"), failure: true)
      return
    }
    Meetings.summarize(n) { [weak self] ok in
      if !ok { self?.si(t("Fant ingen hovedpunkter"), failure: true) }
    }
    refreshStatus()
  }

  func copy(_ n: MeetingNote) {
    Paster.copy(Meetings.asText(n))
    si(t("Kopiert"))
  }

  func delete(_ n: MeetingNote) {
    guard Store.meetings.commit({ $0.removeAll { $0.id == n.id } }) else { return }
    if openMeeting == n.id { openMeeting = nil }
    refreshStatus()
  }

  func delete(_ r: HistoryEntry) {
    if player == r.id {
      Dictation.shared.stopPlayback()
      player = nil
    }
    guard Store.history.commit({ $0.removeAll { $0.id == r.id } }) else { return }
    Dictation.shared.forgetLast(r.id)
    if !RecordingStore.delete(r.id) { si(t("Kunne ikke fjerne alle opptakene."), failure: true) }
    refresh()
  }

  func deleteHistory(includingStats: Bool) {
    Dictation.shared.stopPlayback()
    player = nil
    guard Store.history.commit({ $0.removeAll() }) else { return }
    Dictation.shared.forgetLast()
    let removed = RecordingStore.deleteAll()
    let reset = !includingStats || Store.statistics.commit { $0 = Statistics() }
    refresh()
    guard removed else { si(t("Kunne ikke fjerne alle opptakene."), failure: true); return }
    guard reset else { return }
    si(t("Historikken er slettet"))
  }

  // MARK: Dictionary

  func editWord(_ o: DictionaryEntry? = nil) {
    let s = wordForm
    s.id = o?.id ?? ""
    s.word = o?.word ?? ""
    s.replaces = o?.replaces ?? ""
    s.failure = ""
    s.isPresented = true
  }

  func saveWord() {
    let s = wordForm
    let word = s.word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty else { s.failure = t("Skriv ordet først."); return }
    guard word.count <= 60 else { s.failure = t("Ordet må ha mellom 1 og 60 tegn."); return }
    let replaces = s.replaces.trimmingCharacters(in: .whitespacesAndNewlines)
    let id = s.id
    var duplicate = false
    guard Store.dictionary.commit({ list in
      if !id.isEmpty, list.contains(where: { $0.id != id && $0.word.lowercased() == word.lowercased() }) {
        duplicate = true
        return
      }
      if let n = list.firstIndex(where: { $0.id == id }) {
        list[n].word = word
        list[n].replaces = replaces
      } else if let n = list.firstIndex(where: { $0.word.lowercased() == word.lowercased() }) {
        list[n].word = word
        if !replaces.isEmpty { list[n].replaces = replaces }
      } else {
        list.insert(DictionaryEntry(word: word, replaces: replaces), at: 0)
      }
    }) else { return }
    guard !duplicate else { s.failure = t("Ordet finnes allerede i ordboka."); return }
    s.isPresented = false
    refresh()
  }

  /// Imports words from a CSV file: the word first on the line, the mishearings after.
  func importWords() {
    let panel = NSOpenPanel()
    panel.title = t("Importer ord")
    panel.message = t("Velg en CSV- eller tekstfil. Én linje per ord: ordet først, så feilhøringene, skilt med komma.")
    panel.prompt = t("Importer")
    panel.allowedContentTypes = [.commaSeparatedText, .plainText, .tabSeparatedText]
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard let data = try? Data(contentsOf: url), data.count <= WordImport.maxBytes else {
      si(t("Fila kunne ikke leses, eller den er over 3 MB"), failure: true)
      return
    }
    guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: .isoLatin1) else {
      si(t("Fila er ikke en tekstfil"), failure: true)
      return
    }
    let rows = WordImport.read(text)
    guard !rows.isEmpty else {
      si(t("Fant ingen ord i fila"), failure: true)
      return
    }
    var result = (added: 0, extended: 0)
    guard Store.dictionary.commit({ result = WordImport.merge(&$0, rows) }) else { return }
    refresh()
    if result.added == 0, result.extended == 0 {
      si(t("Alle ordene i fila fantes fra før"))
    } else {
      var parts: [String] = []
      if result.added > 0 { parts.append(t("\(result.added) nye ord")) }
      if result.extended > 0 { parts.append(t("\(result.extended) fikk flere feilhøringer")) }
      si(t("Importert: \(parts.joined(separator: ", "))"))
    }
  }

  func exportWords() {
    let panel = NSSavePanel()
    panel.title = t("Eksporter ordboka")
    panel.nameFieldStringValue = t("Fonem-ordbok.csv")
    panel.allowedContentTypes = [.commaSeparatedText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try WordImport.write(Store.dictionary.value).write(to: url, atomically: true, encoding: .utf8)
      si(t("Ordboka er lagret som CSV"))
    } catch {
      si(t("Kunne ikke lagre fila"), failure: true)
    }
  }

  func deleteWord(_ o: DictionaryEntry) {
    guard Store.dictionary.commit({ $0.removeAll { $0.id == o.id } }) else { return }
    refresh()
    si(t("Fjernet «\(o.word)»"))
  }

  // MARK: Shortcuts

  func editSnippet(_ v: Snippet? = nil) {
    let s = snippetForm
    s.id = v?.id ?? ""
    s.trigger = v?.trigger ?? ""
    s.text = v?.text ?? ""
    s.failure = ""
    s.isPresented = true
  }

  func saveSnippet() {
    let s = snippetForm
    let trigger = s.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
    let content = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trigger.isEmpty, !content.isEmpty else { s.failure = t("Fyll ut begge feltene."); return }
    guard trigger.count <= 60 else { s.failure = t("Det du sier, må ha mellom 1 og 60 tegn."); return }
    guard content.count <= 4000 else { s.failure = t("Teksten må ha mellom 1 og 4000 tegn."); return }
    let id = s.id
    var exists = false
    guard Store.snippets.commit({ list in
      if list.contains(where: { $0.id != id && $0.trigger.lowercased() == trigger.lowercased() }) {
        exists = true
        return
      }
      if let n = list.firstIndex(where: { $0.id == id }) {
        list[n].trigger = trigger
        list[n].text = content
      } else {
        list.insert(Snippet(trigger: trigger, text: content), at: 0)
      }
    }) else { return }
    if exists {
      s.failure = t("Du har alt en snarvei for «\(trigger)».")
      return
    }
    s.isPresented = false
    refresh()
  }

  func deleteSnippet(_ v: Snippet) {
    guard Store.snippets.commit({ $0.removeAll { $0.id == v.id } }) else { return }
    refresh()
    si(t("Fjernet «\(v.trigger)»"))
  }

  // MARK: Permissions and system

  func requestMicrophone() {
    Permissions.requestMicrophone { _ in AppCore.stateChanged() }
  }

  func requestAccessibility() {
    Permissions.requestAccessibility()
    accessAttempted = true
  }

  /// The switch is on, but macOS ties it to an older version of the app: remove the entry and ask again.
  func fixAccessibility() {
    Permissions.resetAccessibility()
    accessAttempted = true
  }

  /// The user has asked to quit another dictation app that listens on the same key.
  func shutDown(app name: String) {
    for app in NSWorkspace.shared.runningApplications where app.localizedName == name && app.bundleIdentifier != Bundle.main.bundleIdentifier {
      app.terminate()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { AppCore.stateChanged() }
  }

  func showPill() {
    Overlay.shared.showAgain()
    refreshStatus()
  }

  func revealFolder() { NSWorkspace.shared.open(Paths.support) }

  // MARK: Models

  func download(_ id: String) {
    ModelDownloader.shared.start(id)
    refreshStatus()
  }

  func cancelDownload() {
    ModelDownloader.shared.cancel()
    refreshStatus()
  }

  func deleteModel(_ id: String) {
    guard let m = ModelCatalog.find(id) else { return }
    guard Store.settings.value.model != id else {
      si(t("Velg en annen modell før du sletter denne."), failure: true)
      return
    }
    do {
      try FileManager.default.removeItem(at: ModelCatalog.path(m))
      store {
        if $0.preferredMultilingualModel == id { $0.preferredMultilingualModel = nil }
        $0.nordicModelChoices = $0.nordicModelChoices?.filter { $0.value != id }
      }
    } catch { si(error.localizedDescription, failure: true) }
    refreshStatus()
  }

  // MARK: Spoken language

  func chooseSpokenLanguage(_ code: String) { changeSpokenLanguage(code) }

  func chooseSpeechModel(_ id: String) {
    guard !SpeechLanguage.needsOtherModel(Store.settings.value.language, id) else {
      si(t("Velg norsk som talespråk før du bruker en norsk modell."), failure: true)
      return
    }
    store { $0.selectSpeechModel(id) }
  }

  /// Selects the spoken language in the settings. The model follows when the one in use does not know the language.
  func changeSpokenLanguage(_ code: String) {
    store { $0.selectLanguage(code) }
  }

  // MARK: App language

  /// The language the app should use after the next launch: “nb” or “en”.
  var wantedAppLanguage: String {
    i.appLanguage == "nb" || i.appLanguage == "en" ? i.appLanguage : (Localization.systemIsNorwegian ? "nb" : "en")
  }

  /// Quits and reopens the app, so a new language takes effect.
  func restart() { AppCore.relaunch() }

  // MARK: Hotkey

  func captureKey() {
    guard accessibility else {
      si(t("Slå på Tilgjengelighet for Fonem først."), failure: true)
      return
    }
    Dictation.shared.hotkey.startCapture()
    isCapturingKey = Dictation.shared.hotkeyRunning
  }

  func cancelCapture() {
    guard isCapturingKey else { return }
    isCapturingKey = false
    Dictation.shared.hotkey.stopCapture()
  }

  /// The hotkey listener has captured a combination (or the capture was cancelled).
  func captured(_ h: Hotkey.Event) {
    isCapturingKey = false
    if case .captured(let code, let flags, let choice, let shortcutLabel) = h {
      store {
        $0.hotkey = choice
        $0.customKeyCode = code
        $0.customModifiers = flags
        $0.customDisplay = shortcutLabel
      }
    }
  }

  // MARK: Microphone test

  func toggleMicTest() {
    if meter.isOn {
      stopMicTest()
      return
    }
    guard !missingMicrophone else {
      si(t("Fonem har ikke tilgang til mikrofonen."), failure: true)
      return
    }
    meter.level = 0
    meter.isOn = true
    Dictation.shared.startMicTest()
  }

  func stopMicTest() {
    guard meter.isOn else { return }
    meter.isOn = false
    meter.level = 0
    Dictation.shared.stopMicTest()
  }

  func testLevel(_ n: Float) {
    guard meter.isOn else { return }
    // Falls slowly, so the level is easy to see.
    meter.level = max(Double(n), meter.level * 0.86)
  }

  func playTestSound() { SoundEffects.shared.play(.start) }

  // MARK: Onboarding

  func onboardingDone() {
    testText = ""
    testWorked = false
    onboardingStep = 0
    page = "hjem"
    store { $0.onboardingDone = true }
  }

  func showOnboarding() {
    onboardingStep = 0
    testWorked = false
    testText = ""
    store { $0.onboardingDone = false }
  }

  /// The window is closing: what lives only while it is open is stopped.
  func windowClosed() {
    cancelCapture()
    stopMicTest()
    if player != nil {
      Dictation.shared.stopPlayback()
      player = nil
    }
  }
}

// MARK: - Colors and numbers

enum Palette {
  static let accent = Color(red: 0.96, green: 0.52, blue: 0.24)
  static let success = Color(red: 0.42, green: 0.86, blue: 0.56)
  static let warning = Color(red: 1, green: 0.72, blue: 0.3)
  static let audioRecording = Color(red: 1, green: 0.42, blue: 0.36)
}

enum Formatting {
  private static let numberFormatter: NumberFormatter = {
    let f = NumberFormatter()
    f.locale = Localization.locale
    f.numberStyle = .decimal
    f.maximumFractionDigits = 0
    return f
  }()

  static func numbers(_ n: Int) -> String { numberFormatter.string(from: NSNumber(value: n)) ?? "\(n)" }
  static func numbers(_ n: Double) -> String { numbers(Int(n.rounded())) }

  /// «2 t 14 min», «38 min», «45 s».
  static func duration(_ seconds: Double) -> String {
    if seconds < 60 { return t("\(Int(seconds.rounded())) s") }
    let min = Int((seconds / 60).rounded())
    if min < 60 { return t("\(min) min") }
    let timer = min / 60
    let rest = min % 60
    return rest > 0 ? t("\(timer) t \(rest) min") : t("\(timer) t")
  }

  static func size(_ mb: Int) -> String {
    if mb >= 1000 {
      let f = NumberFormatter()
      f.locale = Localization.locale
      f.maximumFractionDigits = 1
      return (f.string(from: NSNumber(value: Double(mb) / 1000)) ?? "\(mb / 1000)") + " GB"
    }
    return numbers(mb) + " MB"
  }

  static func capitalizeFirst(_ s: String) -> String {
    guard let initial = s.first else { return s }
    // “macOS” and “iPhone” are written as they are.
    if let word = s.split(separator: " ").first, word.dropFirst().contains(where: \.isUppercase) { return s }
    return initial.uppercased() + s.dropFirst()
  }

  private static func format(_ template: String) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Localization.locale
    f.setLocalizedDateFormatFromTemplate(template)
    return f
  }

  static let clockFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Localization.locale
    if Localization.isNorwegian {
      f.dateFormat = "HH:mm"
    } else {
      f.dateStyle = .none
      f.timeStyle = .short
    }
    return f
  }()
  static let dayLong = format("EEEEdMMMM")
  static let dayLongYear = format("EEEEdMMMMy")
  static let dayShort = format("dMMM")

  static func dayName(_ d: Date) -> String {
    let k = Calendar.current
    if k.isDateInToday(d) { return t("I dag") }
    if k.isDateInYesterday(d) { return t("I går") }
    let sameYear = k.component(.year, from: d) == k.component(.year, from: Date())
    return capitalizeFirst((sameYear ? dayLong : dayLongYear).string(from: d))
  }

  /// The app name in history and statistics. Fonem's own surfaces are saved with a Norwegian name and shown in the app's language.
  static func appName(_ saved: String) -> String {
    switch saved {
    case "Notatblokk": return t("Notatblokk")
    case "Kommando": return t("Kommando")
    default: return saved
    }
  }

  static func greeting(_ name: String) -> String {
    let time = AppModel.demoName != nil ? 8 : Calendar.current.component(.hour, from: Date())
    let h = time < 5 ? t("God natt") : time < 10 ? t("God morgen") : time < 18 ? t("Hei") : t("God kveld")
    return name.isEmpty ? h : "\(h), \(name)"
  }
}
