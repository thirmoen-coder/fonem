import AppKit
import Foundation

// ============================================================
//  Meeting notes: Fonem notices when a call starts (Zoom, Teams,
//  Meet, FaceTime, WhatsApp …), asks if you want to take notes, and writes
//  down what is said — your microphone as «Meg» (Me), the audio from the Mac
//  as «Andre» (Others). The audio is never saved, and the text stays on the machine.
// ============================================================

struct MeetingLine: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var t: Double = 0            // seconds from start
  var duration: Double = 0
  var speaker: String = "meg"     // «meg» or «andre»
  var text: String = ""

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case id = "id", t = "t", duration = "varighet", speaker = "hvem", text = "tekst" }
}

struct MeetingNote: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var started: Date = Date()
  var seconds: Double = 0
  var app: String = ""         // “Zoom”, “Chrome” … empty when you started it yourself
  var lines: [MeetingLine] = []
  var done: Bool = false
  var summary: String? = nil   // key points: lines picked by the language model on the Mac, quoted verbatim

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case id = "id", started = "startet", seconds = "sekunder", app = "app", lines = "linjer", done = "ferdig", summary = "sammendrag" }
}

// MARK: - Call watcher

/// Keeps track of which apps are using the microphone. Reads no audio.
final class CallWatcher: @unchecked Sendable {
  static let shared = CallWatcher()

  struct Call: Equatable {
    var app: String
    var browser: Bool
  }
  enum Event: Equatable { case noChange, started(Call), ended }

  /// Apps used for calls. Helper processes share the start of the bundle ID.
  private static let known: [(start: String, name: String, browser: Bool)] = [
    ("us.zoom.xos", "Zoom", false), ("com.microsoft.teams", "Teams", false), ("com.apple.FaceTime", "FaceTime", false),
    ("com.apple.avconferenced", "FaceTime", false), ("net.whatsapp.WhatsApp", "WhatsApp", false),
    ("com.tinyspeck.slackmacgap", "Slack", false),
    ("com.cisco.webexmeetingsapp", "Webex", false), ("Cisco-Systems.Spark", "Webex", false), ("com.skype.skype", "Skype", false),
    ("com.facebook.archon", "Messenger", false), ("ru.keepcoder.Telegram", "Telegram", false),
    ("org.whispersystems.signal-desktop", "Signal", false),
    ("com.google.Chrome", "Chrome", true), ("com.apple.Safari", "Safari", true), ("com.apple.WebKit.GPU", "Safari", true),
    ("company.thebrowser.Browser", "Arc", true), ("company.thebrowser.dia", "Dia", true), ("com.microsoft.edgemac", "Edge", true),
    ("org.mozilla.firefox", "Firefox", true), ("com.brave.Browser", "Brave", true), ("app.zen-browser.zen", "Zen", true),
    ("com.operasoftware.Opera", "Opera", true), ("com.vivaldi.Vivaldi", "Vivaldi", true),
  ]

  /// Finds the call in a list of audio processes. Dedicated call apps take precedence over browsers.
  ///
  /// A meeting in a browser tab is also recognised by the title of the browser's window while the
  /// browser has audio running. That also finds a call where the browser is not using the
  /// microphone, for example one you joined muted or with the microphone off. `titles` gives the window
  /// titles of a browser by its name; the titles are only matched here, never stored or logged.
  static func find(_ processes: [AudioProcesses.AudioProcess], ownPID: pid_t = getpid(),
                   titles: (String) -> [String] = { _ in [] }) -> Call? {
    var browser: Call?
    for p in processes where p.usesMicrophone && p.pid != ownPID {
      guard let k = known.first(where: { p.bundleID.hasPrefix($0.start) }) else { continue }
      if !k.browser { return Call(app: k.name, browser: false) }
      if browser == nil { browser = Call(app: k.name, browser: true) }
    }
    var asked = Set<String>()
    for k in known where k.browser && !asked.contains(k.name) {
      guard processes.contains(where: { $0.pid != ownPID && $0.bundleID.hasPrefix(k.start) && ($0.usesMicrophone || $0.isPlayingAudio) }) else { continue }
      asked.insert(k.name)
      if let service = titles(k.name).lazy.compactMap(service(inTitle:)).first { return Call(app: service, browser: true) }
    }
    return browser
  }

  /// The meeting service a browser window's title belongs to (the title is that of the tab in front).
  static func service(inTitle title: String) -> String? {
    let s = title.trimmingCharacters(in: .whitespacesAndNewlines)
    // Google Meet: «Meet – abc-defg-hij» (or the meeting's name) while you are in or about to join a call.
    if s.range(of: #"^Meet\s*[-–—]\s*\S"#, options: .regularExpression) != nil { return "Google Meet" }
    if s.range(of: #"\bZoom Meeting\b"#, options: .regularExpression) != nil { return "Zoom" }
    return nil
  }

  /// Is any browser busy with audio (playing or recording)? A browser call is then not over,
  /// so muting yourself for a while does not end it.
  static func browserBusy(_ processes: [AudioProcesses.AudioProcess], ownPID: pid_t = getpid()) -> Bool {
    processes.contains { p in
      p.pid != ownPID && (p.usesMicrophone || p.isPlayingAudio) && known.contains { $0.browser && p.bundleID.hasPrefix($0.start) }
    }
  }

  /// The window titles of a running browser, read with Accessibility. Empty without that permission.
  static func windowTitles(browser name: String) -> [String] {
    guard AXIsProcessTrusted() else { return [] }
    let starts = known.filter { $0.name == name }.map(\.start)
    var out: [String] = []
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
      guard let id = app.bundleIdentifier, starts.contains(where: { id.hasPrefix($0) }) else { continue }
      let el = AXUIElementCreateApplication(app.processIdentifier)
      AXUIElementSetMessagingTimeout(el, 0.5)
      var windows: CFTypeRef?
      guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &windows) == .success,
            let list = windows as? [AXUIElement] else { continue }
      for w in list.prefix(20) {
        var title: CFTypeRef?
        if AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &title) == .success, let t = title as? String { out.append(t) }
      }
    }
    return out
  }

  private var candidate: Call?
  private var store = 0
  private var gone = 0
  private var notified: Call?
  private let lock = NSLock()
  private var clockFormatter: DispatchSourceTimer?

  /// The call in progress now (after it has been announced).
  var active: Call? { lock.lock(); defer { lock.unlock() }; return notified }

  var onCall: ((Call) -> Void)?
  var onEnd: (() -> Void)?

  /// One round with what was found now. A call must last a little before it is announced
  /// (longer in browsers, where the microphone is also used for other things), and be gone a little before it is over.
  func round(_ found: Call?, browserBusy: Bool = false) -> Event {
    lock.lock(); defer { lock.unlock() }
    if let n = notified {
      if found != nil {
        gone = 0
        return .noChange
      }
      // A browser call is not over while the browser still has audio running: you may just be muted,
      // or have the meeting's tab in the background. It ends 8 seconds after the browser goes quiet.
      if n.browser && browserBusy {
        gone = 0
        return .noChange
      }
      gone += 1
      guard gone >= 4 else { return .noChange }
      notified = nil
      candidate = nil
      store = 0
      return .ended
    }
    guard let found else {
      candidate = nil
      store = 0
      return .noChange
    }
    if found == candidate { store += 1 } else {
      candidate = found
      store = 1
    }
    guard store >= (found.browser ? 4 : 2) else { return .noChange }
    notified = found
    gone = 0
    return .started(found)
  }

  func start() {
    guard clockFormatter == nil else { return }
    let k = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "app.fonem.samtalevakt", qos: .utility))
    k.schedule(deadline: .now() + 3, repeating: 2.0, leeway: .milliseconds(300))
    k.setEventHandler { [weak self] in
      guard let self else { return }
      let processes = AudioProcesses.all()
      let found = Self.find(processes, titles: Self.windowTitles(browser:))
      switch self.round(found, browserBusy: Self.browserBusy(processes)) {
      case .noChange: break
      case .started(let s): DispatchQueue.main.async { self.onCall?(s) }
      case .ended: DispatchQueue.main.async { self.onEnd?() }
      }
    }
    clockFormatter = k
    k.resume()
  }

  func halt() {
    clockFormatter?.cancel()
    clockFormatter = nil
  }
}

// MARK: - Recording and text

final class MeetingRecorder: @unchecked Sendable {
  static let shared = MeetingRecorder()
  static let maxSeconds = 2.0 * 3600
  private static let debugLogging = ProcessInfo.processInfo.environment["FONEM_FEILSOK"] != nil

  private final class SpeakerStream {
    let speaker: String
    var buffer: [Float] = []
    var offset = 0        // samples already sent on
    var lastText = ""
    // Used only while transcribing, one chunk at a time: the end of the previous chunk, and the line it became.
    var lastRaw = ""
    var lastLanguage: String?
    var lastAudio: [Float] = []
    var lastEnd = 0
    var lastLine = ""
    var started = false        // has delivered audio, and the timeline is aligned with the clock
    init(_ speaker: String) { self.speaker = speaker }
  }

  /// The microphone for the meeting. A separate recorder, so you can dictate at the same time.
  let microphone = Recorder()
  private let system = SystemAudioRecorder()
  private let ko = DispatchQueue(label: "app.fonem.mote", qos: .userInitiated)
  private let lock = NSLock()
  private var me = SpeakerStream("meg")
  private var others = SpeakerStream("andre")
  private var clockFormatter: DispatchSourceTimer?
  private var chain: Task<Void, Never>?
  private var settings = Settings()
  private var hasSystemAudio = false
  private var heardSystemAudio = false
  private var warnedSystemAudio = false

  private var _id: String?
  private var _started: Date?
  private var _finishing = false
  private var _fromCall = false

  var activeID: String? { lock.lock(); defer { lock.unlock() }; return _id }
  var isRecording: Bool { activeID != nil }
  var finishing: Bool { lock.lock(); defer { lock.unlock() }; return _finishing }
  var fromCall: Bool { lock.lock(); defer { lock.unlock() }; return _fromCall }
  var seconds: Double { lock.lock(); defer { lock.unlock() }; return _started.map { Date().timeIntervalSince($0) } ?? 0 }
  /// True when audio from the Mac (the others in the call) is coming in.
  var hearsOthers: Bool { lock.lock(); defer { lock.unlock() }; return heardSystemAudio }

  /// For tests: how far each audio stream has come, in seconds from start.
  var received: (me: Double, others: Double) {
    let r = Double(SpeechEngine.rate)
    return (Double(me.offset + me.buffer.count) / r, Double(others.offset + others.buffer.count) / r)
  }

  /// Called on the main thread when the note has a new line or the recording has changed state.
  var onChanged: (() -> Void)?

  // MARK: Start

  /// Starts a meeting note. Called on the main thread.
  @discardableResult
  func start(app: String, fromCall: Bool = false) -> Bool {
    guard !AppCore.quitting, !isRecording else { return false }
    let i = Store.settings.value
    guard Permissions.hasMicrophone || microphone.testAudio != nil else {
      Dictation.shared.showCard(Card(kind: .failure, heading: t("Fonem har ikke tilgang til mikrofonen"), text: t("Slå den på i Systeminnstillinger."), button: t("Åpne"), handling: "apne-mikrofon", seconds: 7))
      return false
    }
    guard let m = ModelCatalog.find(i.model), ModelCatalog.isInstalled(m) else {
      Dictation.shared.showCard(Card(kind: .failure, heading: t("Talemodellen er ikke lastet ned"), text: t("Hent den i Fonem før du tar møtenotat."), button: t("Åpne Fonem"), handling: "apne-modell", seconds: 7))
      return false
    }
    let note = MeetingNote(app: app)
    guard Store.meetings.commit({ $0.insert(note, at: 0) }) else { return false }
    lock.lock()
    _id = note.id
    _started = Date()
    _finishing = false
    _fromCall = fromCall
    heardSystemAudio = false
    warnedSystemAudio = false
    settings = i
    me = SpeakerStream("meg")
    others = SpeakerStream("andre")
    chain = nil
    lock.unlock()
    SpeechEngine.shared.warmUp(i.model, support: LanguageBlend.support(for: i))

    ko.async { [weak self] in
      guard let self else { return }
      do {
        self.microphone.replaceSilent = false
        try self.microphone.start(deviceUID: i.microphone)
      } catch {
        self.discard(note.id)
        DispatchQueue.main.async {
          Dictation.shared.showCard(Card(kind: .failure, heading: t("Fikk ikke startet mikrofonen"), text: error.localizedDescription, seconds: 7))
          self.onChanged?()
        }
        return
      }
      do {
        try self.system.start()
        self.hasSystemAudio = true
      } catch {
        self.hasSystemAudio = false
        log("Meeting note without audio from the Mac: \(error.localizedDescription)")
      }
      let k = DispatchSource.makeTimerSource(queue: self.ko)
      k.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(100))
      k.setEventHandler { [weak self] in self?.tick() }
      self.clockFormatter = k
      k.resume()
    }
    onChanged?()
    return true
  }

  private func discard(_ id: String) {
    Store.meetings.modify { $0.removeAll { $0.id == id } }
    lock.lock()
    _id = nil
    _started = nil
    _finishing = false
    lock.unlock()
  }

  // MARK: While the meeting runs (on the queue)

  private func collect(note: String) {
    append(me, microphone.drain(), note: note)
    let s = system.drain()
    if !heardSystemAudio, s.contains(where: { $0 != 0 }) {
      lock.lock()
      heardSystemAudio = true
      lock.unlock()
    }
    append(others, s, note: note)
  }

  /// Adds new audio to a stream. If the stream has been still for a while (the audio device delivered nothing),
  /// the timeline is moved forward, so the timestamps still follow the clock.
  private func append(_ s: SpeakerStream, _ new: [Float], note: String) {
    let expected = Int(seconds * Double(SpeechEngine.rate))
    let gap = expected - (s.offset + s.buffer.count + new.count)
    if !s.started {
      // The microphone and the audio from the Mac start at slightly different times: the first delivery sets the clock.
      guard !new.isEmpty else { return }
      s.started = true
      s.offset = max(0, expected - new.count)
      if Self.debugLogging { log("meeting: \(s.speaker) first audio, clock \(expected / 160) cs, got \(new.count / 160) cs") }
    } else if gap > SpeechEngine.rate / 2 {
      if !s.buffer.isEmpty { send(s, to: s.buffer.count, note: note) }
      s.offset += gap
    }
    s.buffer.append(contentsOf: new)
  }

  private func tick() {
    guard let id = activeID, !finishing else { return }
    collect(note: id)
    for s in [others, me] {
      let n = s.buffer.count
      if let cut = Dictation.cutPoint(total: n, cutIndex: 0, longest: Stitcher.chunkSeconds, slice: { Array(s.buffer[max(0, $0)..<n]) }) {
        send(s, to: min(max(cut, 1), n), note: id)
      }
    }
    let elapsed = seconds
    // If only silence comes from the Mac while another app is playing audio, the permission is missing.
    if !warnedSystemAudio, elapsed > 20, !hearsOthers, AudioProcesses.all().contains(where: { $0.isPlayingAudio && $0.pid != getpid() }) {
      warnedSystemAudio = true
      DispatchQueue.main.async {
        Dictation.shared.showCard(Card(kind: .hint, heading: t("Fonem hører bare mikrofonen din"), text: t("Gi tilgang til systemlyd for å få med de andre i samtalen."), button: t("Åpne"), handling: "apne-systemlyd", seconds: 9))
      }
    }
    if elapsed >= Self.maxSeconds {
      DispatchQueue.main.async { self.halt() }
    }
  }

  /// Sends the first `to` samples in a stream to transcription.
  private func send(_ s: SpeakerStream, to: Int, note: String) {
    var audio = Array(s.buffer[..<to])
    let start = s.offset
    s.buffer.removeFirst(to)
    s.offset += to
    guard AudioLevel.hasAudio(audio) else { return }
    // The timestamp should show when it was said, not when the chunk began: the leading silence is removed.
    let blockSize = SpeechEngine.rate / 50
    var initial = 0
    while initial + blockSize <= audio.count, AudioLevel.rms(audio[initial..<(initial + blockSize)]) <= 0.012 { initial += blockSize }
    let cut = max(0, initial - SpeechEngine.rate * 3 / 10)
    if cut > 0 { audio.removeFirst(cut) }
    let t0 = Double(start + cut) / Double(SpeechEngine.rate)
    if Self.debugLogging { log("meeting: \(s.speaker) sending \(to / 160) cs from \(start / 160) cs, leading silence \(initial / 160) cs") }
    let previous = chain
    let i = settings
    chain = Task.detached(priority: .utility) { [weak self] in
      await previous?.value
      await self?.process(audio, stream: s, t0: t0, note: note, i)
    }
  }

  private func reset() {
    lock.lock()
    _id = nil
    _started = nil
    _finishing = false
    _fromCall = false
    lock.unlock()
  }

  private func isLast(_ s: SpeakerStream) -> String { lock.lock(); defer { lock.unlock() }; return s.lastText }
  private func setLastText(_ s: SpeakerStream, _ t: String) { lock.lock(); s.lastText = t; lock.unlock() }

  private func process(_ audio: [Float], stream s: SpeakerStream, t0: Double, note: String, _ i: Settings) async {
    // A sentence that was cut in two is heard again from a little earlier, and finished in the line it began in (see Stitching.swift).
    // Only when the speaker simply kept talking.
    let start = Int(t0 * Double(SpeechEngine.rate))
    let kept = start - s.lastEnd < SpeechEngine.rate * 3 / 2 && Stitcher.canJoin(s.lastRaw)
    let lead = kept ? Stitcher.lead(s.lastAudio, own: audio.count) : []
    let lastRaw = s.lastRaw
    s.lastAudio = []
    s.lastRaw = ""
    let dictionary = Store.dictionary.value
    var heard: String?
    var spokenClosing: String?
    func transcribe(_ audio: [Float], lead: Int, previous: String) async -> Transcription? {
      try? await SpeechEngine.shared.transcribeAsync(
        audio, model: i.model, language: i.language, prompt: Prompt.build(dictionary: dictionary, previous: previous, language: i.language), support: LanguageBlend.support(for: i), lead: lead, previousLanguage: s.lastLanguage, canCancel: false)
    }
    var raw: String?
    var finished: String?
    if !lead.isEmpty {
      let seconds = Double(lead.count) / Double(SpeechEngine.rate)
      guard let t = await transcribe(lead + audio, lead: lead.count, previous: Stitcher.withoutTail(lastRaw, seconds: seconds)), t.hasSpeech else { return }
      heard = t.language
      if t.skippedLead {
        raw = t.text
      } else if let joined = Stitcher.join(lastRaw, Cleanup.withoutInventedEnd(t.text), seconds: seconds) {
        let (first, rest) = Stitcher.divide(joined, after: lastRaw)
        finished = first
        raw = rest
      }
    }
    if raw == nil {
      guard let t = await transcribe(audio, lead: 0, previous: isLast(s)), t.hasSpeech else { return }
      heard = t.language
      raw = t.text
      spokenClosing = t.spokenClosing
    }
    // A meeting note is a record of what was said: only light cleanup, never rewriting.
    var o = CleanupConfig(i, category: .other)
    o.language = SpeechLanguage.forRules(i.language, heard: heard)
    o.spokenClosing = spokenClosing
    if o.level == .smart { o.level = .light }
    o.snippets = []
    o.paragraphs = false
    o.style = .formal
    o.voiceCommands = false
    let text = Cleanup.finish(await Cleanup.cleanChunk(raw ?? "", o), o)
    let finishedText: String? = if let finished { Cleanup.finish(await Cleanup.cleanChunk(finished, o), o) } else { nil }
    let end = t0 + Double(audio.count) / Double(SpeechEngine.rate)
    s.lastLanguage = heard
    s.lastAudio = audio
    s.lastEnd = start + audio.count
    s.lastRaw = text.isEmpty ? finished ?? "" : raw ?? ""
    let earlier = s.lastLine
    let line = MeetingLine(t: t0, duration: end - t0, speaker: s.speaker, text: text)
    if !text.isEmpty {
      s.lastLine = line.id
      setLastText(s, text)
    }
    guard !text.isEmpty || finishedText?.isEmpty == false else { return }
    Store.meetings.commit(keepingDraft: true) { list in
      guard let n = list.firstIndex(where: { $0.id == note }) else { return }
      if let finishedText, !finishedText.isEmpty, let k = list[n].lines.firstIndex(where: { $0.id == earlier }) {
        list[n].lines[k].text = finishedText
        if text.isEmpty { list[n].lines[k].duration = max(list[n].lines[k].duration, end - list[n].lines[k].t) }
      }
      if !text.isEmpty { list[n].lines.append(line) }
      list[n].lines.sort { $0.t < $1.t }
      list[n].lines = Self.removingEcho(list[n].lines)
      list[n].seconds = max(list[n].seconds, end)
    }
    DispatchQueue.main.async { self.onChanged?() }
  }

  /// Without headphones the microphone also picks up the others. Then the same thing comes twice:
  /// a «meg» line that consists almost only of words from an «andre» line at the same time is removed.
  static func removingEcho(_ lines: [MeetingLine]) -> [MeetingLine] {
    func word(_ s: String) -> [String] {
      s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init).filter { $0.count >= 3 }
    }
    return lines.filter { l in
      guard l.speaker == "meg" else { return true }
      let myWords = word(l.text)
      guard myWords.count >= 4 else { return true }
      var theirs = Set<String>()
      for a in lines where a.speaker == "andre" && a.t < l.t + l.duration + 4 && a.t + a.duration > l.t - 4 {
        theirs.formUnion(word(a.text))
      }
      guard !theirs.isEmpty else { return true }
      let overlap = myWords.filter { theirs.contains($0) }.count
      return Double(overlap) / Double(myWords.count) < 0.7
    }
  }

  // MARK: Stop

  /// Stops the recording and finishes the text. Called on the main thread.
  func halt(done: ((MeetingNote?) -> Void)? = nil) {
    lock.lock()
    guard let id = _id, !_finishing else {
      lock.unlock()
      done?(nil)
      return
    }
    _finishing = true
    lock.unlock()
    onChanged?()

    ko.async { [weak self] in
      guard let self else { return }
      self.clockFormatter?.cancel()
      self.clockFormatter = nil
      Thread.sleep(forTimeInterval: self.microphone.tail)
      self.append(self.me, self.microphone.halt(), note: id)
      let s = self.system.drain()
      if s.contains(where: { $0 != 0 }) {
        self.lock.lock()
        self.heardSystemAudio = true
        self.lock.unlock()
      }
      self.append(self.others, s, note: id)
      self.system.halt()
      let duration = self.seconds
      for s in [self.others, self.me] where s.buffer.count >= SpeechEngine.rate / 2 {
        self.send(s, to: s.buffer.count, note: id)
      }
      let isLast = self.chain
      Task.detached { [weak self] in
        await isLast?.value
        guard let self else { return }
        var note: MeetingNote?
        let saved = Store.meetings.commit(keepingDraft: true) { list in
          guard let n = list.firstIndex(where: { $0.id == id }) else { return }
          list[n].done = true
          list[n].seconds = duration
          if list[n].lines.isEmpty { list.remove(at: n) } else { note = list[n] }
        }
        let finishedNote = note
        await MainActor.run {
          self.reset()
          self.onChanged?()
          guard saved else { done?(nil); return }
          done?(finishedNote)
          guard !AppCore.quitting else { return }
          if finishedNote != nil {
            Dictation.shared.showCard(Card(heading: t("Møtenotatet er lagret"), text: t("Du finner det under Møter i Fonem."), button: t("Åpne"), handling: "apne-moter", seconds: 7))
          } else {
            Dictation.shared.showCard(Card(kind: .hint, heading: t("Ingen tale i møtet"), text: t("Notatet ble ikke lagret."), seconds: 4))
          }
          if let n = finishedNote { Meetings.summarize(n) }
        }
      }
    }
  }
}

// MARK: - The link to the rest of the app

enum Meetings {
  /// Starts the call watcher and connects it to the cards.
  static func connect() {
    let watcher = CallWatcher.shared
    watcher.onCall = { s in offer(s, attempt: 0) }
    watcher.onEnd = {
      // A note that was started from a call stops when the call is over.
      if MeetingRecorder.shared.isRecording, MeetingRecorder.shared.fromCall { MeetingRecorder.shared.halt() }
    }
    watcher.start()
  }

  private static func offer(_ s: CallWatcher.Call, attempt: Int) {
    guard Store.settings.value.detectCalls, !MeetingRecorder.shared.isRecording, CallWatcher.shared.active == s else { return }
    // In the middle of a dictation, the question waits until it is finished.
    if Dictation.shared.phase != .idle, attempt < 10 {
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { offer(s, attempt: attempt + 1) }
      return
    }
    let callTitle = s.browser ? t("Samtale i \(s.app)?") : t("Samtale i \(s.app)")
    Dictation.shared.showCard(Card(heading: callTitle, text: t("Vil du ta møtenotat? Alt blir på Macen."), button: t("Start"), handling: "start-mote", seconds: 30))
  }

  /// The buttons in the cards that concern meetings. True when the action was taken.
  static func perform(_ handling: String, reveal: ((String) -> Void)?) -> Bool {
    switch handling {
    case "start-mote":
      if MeetingRecorder.shared.start(app: CallWatcher.shared.active?.app ?? "", fromCall: CallWatcher.shared.active != nil) {
        Dictation.shared.showCard(Card(heading: t("Møtenotatet er i gang"), text: t("Stopp det fra menylinja eller under Møter i Fonem."), button: t("Åpne"), handling: "apne-moter", seconds: 5))
      }
    case "apne-moter": reveal?("moter")
    case "apne-systemlyd":
      if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(u) }
    default: return false
    }
    return true
  }

  /// Which note a summary is being written for right now.
  private(set) static var summarizingID: String?
  static var onSummary: (() -> Void)?

  /// Finds the key points in the background and saves them on the note. The transcript is not touched.
  static func summarize(_ n: MeetingNote, done: ((Bool) -> Void)? = nil) {
    guard summarizingID == nil, LanguageModel.isAvailable, MeetingSummary.canSummarize(n) else {
      done?(false)
      return
    }
    summarizingID = n.id
    onSummary?()
    let language = Store.settings.value.language
    Task.detached(priority: .utility) {
      let s = await MeetingSummary.lag(n, language: language)
      var saved = false
      if let s, !s.isEmpty {
        saved = Store.meetings.commit(keepingDraft: true) { list in
          if let i = list.firstIndex(where: { $0.id == n.id }) { list[i].summary = s }
        }
      }
      let success = saved
      await MainActor.run {
        summarizingID = nil
        onSummary?()
        done?(success)
      }
    }
  }

  static func timestamp(_ seconds: Double) -> String {
    let s = Int(seconds.rounded(.down))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
  }

  static func duration(_ seconds: Double) -> String {
    let min = Int((seconds / 60).rounded())
    if seconds < 60 { return t("under ett minutt") }
    return min >= 60 ? t("\(min / 60) t \(min % 60) min") : t("\(min) min")
  }

  static func heading(_ n: MeetingNote) -> String {
    let f = DateFormatter()
    if Localization.isNorwegian {
      f.locale = Locale(identifier: "nb_NO")
      f.dateFormat = "d. MMMM 'kl.' HH.mm"  // lang: ok
    } else {
      f.locale = Localization.locale
      f.setLocalizedDateFormatFromTemplate("dMMMMjmm")
    }
    return (n.app.isEmpty ? t("Møte") : n.app) + " · " + f.string(from: n.started)
  }

  /// The key points are saved with Norwegian labels («- Meg [00:12]: …», «Oppfølging:»). Here they get the app's language.
  static func summaryForDisplay(_ s: String) -> String {
    guard !Localization.isNorwegian else { return s }
    return s.components(separatedBy: "\n").map { l -> String in
      if l == "Oppfølging:" { return t("Oppfølging") + ":" }
      if l.hasPrefix("- Meg [") { return "- " + t("Meg") + l.dropFirst(5) }
      if l.hasPrefix("- Andre [") { return "- " + t("Andre") + l.dropFirst(7) }
      return l
    }.joined(separator: "\n")
  }

  /// The whole note as text, for copying.
  static func asText(_ n: MeetingNote) -> String {
    var out = heading(n) + "\n"
    if let s = n.summary, !s.isEmpty { out += "\n" + t("Hovedpunkter") + "\n" + summaryForDisplay(s) + "\n\n" + t("Utskrift") }
    for l in n.lines {
      out += "\n[\(timestamp(l.t))] \(l.speaker == "meg" ? t("Meg") : t("Andre")): \(l.text)"
    }
    return out
  }
}
