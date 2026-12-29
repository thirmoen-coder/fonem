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
    /// What it is called on the card: «Google Meet», «Zoom» … or the browser when the service is unknown.
    var app: String
    var browser: Bool
    /// The program it runs in: «Edge» for a Google Meet in Edge.
    var source: String

    init(app: String, browser: Bool, source: String? = nil) {
      self.app = app
      self.browser = browser
      self.source = source ?? app
    }
    /// The service is known, so this is a meeting and not just any page using the microphone.
    var isNamed: Bool { app != source }
  }
  /// `started` also when a new call takes over, or an unknown page turns out to be a meeting.
  /// `quiet`: nothing but sound from the browser for a long time. The meeting may be over.
  /// `forgotten`: the same, when nobody is taking notes.
  enum Event: Equatable { case noChange, started(Call), quiet, forgotten, ended }

  /// Apps used for calls. Helper processes share the start of the bundle ID.
  private static let known: [(start: String, name: String, browser: Bool)] = [
    ("us.zoom.xos", "Zoom", false), ("com.microsoft.teams", "Teams", false), ("com.apple.FaceTime", "FaceTime", false),
    ("com.apple.avconferenced", "FaceTime", false), ("net.whatsapp.WhatsApp", "WhatsApp", false),
    ("com.tinyspeck.slackmacgap", "Slack", false),
    ("com.cisco.webexmeetingsapp", "Webex", false), ("Cisco-Systems.Spark", "Webex", false), ("com.skype.skype", "Skype", false),
    ("com.hnc.Discord", "Discord", false), ("com.webex.meetingmanager", "Webex", false), ("com.logmein.GoToMeeting", "GoTo", false),
    ("com.facebook.archon", "Messenger", false), ("ru.keepcoder.Telegram", "Telegram", false),
    ("org.whispersystems.signal-desktop", "Signal", false),
    ("com.google.Chrome", "Chrome", true), ("com.apple.Safari", "Safari", true), ("com.apple.WebKit.GPU", "Safari", true),
    ("company.thebrowser.Browser", "Arc", true), ("company.thebrowser.dia", "Dia", true), ("com.microsoft.edgemac", "Edge", true),
    ("org.mozilla.firefox", "Firefox", true), ("com.brave.Browser", "Brave", true), ("app.zen-browser.zen", "Zen", true),
    ("com.operasoftware.Opera", "Opera", true), ("com.vivaldi.Vivaldi", "Vivaldi", true),
    ("org.chromium.Chromium", "Chromium", true), ("com.openai.atlas", "Atlas", true), ("ai.perplexity.comet", "Comet", true),
    ("com.kagi.kagimacOS", "Orion", true), ("org.mozilla.nightly", "Firefox", true),
  ]

  static func isCallApp(_ bundleID: String) -> Bool { known.contains { bundleID.hasPrefix($0.start) } }

  /// Finds the call in a list of audio processes. Dedicated call apps take precedence over browsers,
  /// and a browser using the microphone over one that only plays sound.
  ///
  /// A meeting in a browser tab is also recognised by the title of the browser's window while the
  /// browser has audio running. That also finds a call where the browser is not using the
  /// microphone, for example one you joined muted or with the microphone off. `titles` gives the window
  /// titles of a browser by its name; the titles are only matched here, never stored or logged.
  /// `announced` is the program of the call known already: a voice channel left open must not hide a new meeting.
  static func find(_ processes: [AudioProcesses.AudioProcess], ownPID: pid_t = getpid(),
                   announced: String? = nil, titles: (String) -> [String] = { _ in [] }) -> Call? {
    var native: [Call] = []
    var recording: [String] = [], playing: [String] = []
    for p in processes where p.pid != ownPID && (p.usesMicrophone || p.isPlayingAudio) {
      guard let k = known.first(where: { p.bundleID.hasPrefix($0.start) }) else { continue }
      if !k.browser {
        if p.usesMicrophone { native.append(Call(app: k.name, browser: false)) }
      } else if p.usesMicrophone {
        if !recording.contains(k.name) { recording.append(k.name) }
      } else if !playing.contains(k.name) { playing.append(k.name) }
    }
    if let first = native.first, first.source != announced, !recording.contains(announced ?? "") { return first }
    for name in recording {
      if let service = titles(name).lazy.compactMap({ service(inTitle: $0, usesMicrophone: true) }).first { return Call(app: service, browser: true, source: name) }
    }
    if let first = native.first { return first }
    if let b = recording.first(where: { $0 == announced }) ?? recording.first { return Call(app: b, browser: true) }
    for name in playing {
      if let service = titles(name).lazy.compactMap({ service(inTitle: $0) }).first { return Call(app: service, browser: true, source: name) }
    }
    return nil
  }

  /// The meeting service a browser window's title belongs to (the title is that of the tab in front).
  /// With the microphone in use, a title that merely names the service is enough.
  static func service(inTitle title: String, usesMicrophone: Bool = false) -> String? {
    func has(_ pattern: String) -> Bool { title.range(of: pattern, options: .regularExpression) != nil }
    // Google Meet: «Meet – abc-defg-hij» (or the meeting's name) while you are in or about to join a call.
    // There may be a number or a symbol in front.
    if has(#"^[^\p{L}]*Meet\s*[-–—]\s*\S"#) { return "Google Meet" }
    if has(#"\bZoom Meeting\b"#) { return "Zoom" }
    guard usesMicrophone else { return nil }
    if has(#"\bGoogle Meet\b"#) { return "Google Meet" }
    if has(#"\bMicrosoft Teams\b"#) { return "Teams" }
    if has(#"\bWebex\b"#) { return "Webex" }
    if has(#"\bWhereby\b"#) { return "Whereby" }
    return nil
  }

  /// Is this browser busy with audio (playing or recording)? A call in it is then not over,
  /// so muting yourself for a while does not end it. Sound in another browser has nothing to do with it.
  static func browserBusy(_ processes: [AudioProcesses.AudioProcess], source: String, ownPID: pid_t = getpid()) -> Bool {
    processes.contains { p in
      p.pid != ownPID && (p.usesMicrophone || p.isPlayingAudio) && known.contains { $0.browser && $0.name == source && p.bundleID.hasPrefix($0.start) }
    }
  }

  /// Does the program the call runs in still use the microphone?
  static func holdsMicrophone(_ processes: [AudioProcesses.AudioProcess], source: String, ownPID: pid_t = getpid()) -> Bool {
    processes.contains { p in p.pid != ownPID && p.usesMicrophone && known.contains { $0.name == source && p.bundleID.hasPrefix($0.start) } }
  }

  /// The call programs using audio at all now, by name.
  static func busy(_ processes: [AudioProcesses.AudioProcess], ownPID: pid_t = getpid()) -> Set<String> {
    Set(processes.compactMap { p in
      p.pid != ownPID && (p.usesMicrophone || p.isPlayingAudio) ? known.first { p.bundleID.hasPrefix($0.start) }?.name : nil
    })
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
      _ = AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &windows)
      var list = Array((windows as? [AXUIElement] ?? []).prefix(20))
      // The list only has windows on the current desktop. A meeting in full screen has its own.
      for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        var one: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, name as CFString, &one) == .success, let one, CFGetTypeID(one) == AXUIElementGetTypeID() { list.append(one as! AXUIElement) }
      }
      for w in list {
        var title: CFTypeRef?
        if AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &title) == .success, let t = title as? String { out.append(t) }
      }
    }
    return out
  }

  private var candidate: Call?
  private var store = 0
  private var gone = 0
  private var weak = 0
  private var notified: Call?
  private let lock = NSLock()
  private var clockFormatter: DispatchSourceTimer?

  /// The call in progress now (after it has been announced).
  var active: Call? { lock.lock(); defer { lock.unlock() }; return notified }

  var onCall: ((Call) -> Void)?
  var onEnd: ((String) -> Void)?
  var onQuiet: (() -> Void)?
  var onForgotten: (() -> Void)?
  /// Every round: the call programs using audio now.
  var onRound: ((Set<String>) -> Void)?
  /// Only sound from the browser for a long time, and still so.
  var isQuiet: Bool { lock.lock(); defer { lock.unlock() }; return notified != nil && weak >= Self.quietRounds }

  /// Rounds of two seconds.
  static let quietRounds = 150        // 5 minutes
  static let forgetRounds = 60        // 2 minutes

  /// One round with what was found now. A call must last a little before it is announced
  /// (longer in browsers, where the microphone is also used for other things), and be gone a little before it is over.
  /// `browserBusy` and `holdsMicrophone` are about the program the announced call runs in; `noteRunning` is about Fonem.
  func round(_ found: Call?, browserBusy: Bool = false, holdsMicrophone: Bool = false, noteRunning: Bool = false) -> Event {
    lock.lock(); defer { lock.unlock() }
    if let n = notified {
      if let found, found.source == n.source {
        gone = 0
        weak = 0
        candidate = nil
        store = 0
        // The title may be readable first when the meeting's tab comes to the front.
        guard !n.isNamed, found.isNamed else { return .noChange }
        notified = found
        return noteRunning ? .noChange : .started(found)
      }
      if found == nil {
        candidate = nil
        store = 0
      }
      // A real meeting goes before an unknown page or a voice channel that was open already.
      let better = !noteRunning && !n.isNamed && (found?.isNamed == true || (n.browser && found?.browser == false))
      if holdsMicrophone && !better {
        gone = 0
        weak = 0
        return .noChange
      }
      // Another program has started a call, and this one has let go of the microphone. But a voice message
      // in the middle of a meeting you are only listening to must not end the note.
      if let found, !(noteRunning && n.browser && browserBusy), count(found) {
        let new = candidate ?? found
        notified = new
        candidate = nil
        store = 0
        gone = 0
        weak = 0
        return .started(new)
      }
      // A browser call is not over while the browser still has audio running: you may just be muted,
      // or have the meeting's tab in the background. It ends 8 seconds after the browser goes quiet.
      if n.browser && browserBusy {
        gone = 0
        weak += 1
        if noteRunning { return weak % Self.quietRounds == 0 ? .quiet : .noChange }
        // Nobody is taking notes, and it may just as well be a video. Forget it, so the next meeting is noticed.
        guard weak >= Self.forgetRounds else { return .noChange }
        notified = nil
        candidate = nil
        store = 0
        weak = 0
        return .forgotten
      } else {
        gone += 1
        guard gone >= 4 else { return .noChange }
      }
      notified = nil
      candidate = nil
      store = 0
      gone = 0
      weak = 0
      return .ended
    }
    guard let found else {
      candidate = nil
      store = 0
      return .noChange
    }
    guard count(found) else { return .noChange }
    notified = candidate
    gone = 0
    weak = 0
    return .started(candidate ?? found)
  }

  /// With the lock held. The same program counts as the same call: the name may come and go with the tab in front.
  private func count(_ found: Call) -> Bool {
    if let c = candidate, c.source == found.source {
      store += 1
      if found.isNamed { candidate = found }
    } else {
      candidate = found
      store = 1
    }
    return store >= (found.browser && candidate?.isNamed != true ? 4 : 2)
  }

  func start() {
    guard clockFormatter == nil else { return }
    let k = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "app.fonem.samtalevakt", qos: .utility))
    k.schedule(deadline: .now() + 3, repeating: 2.0, leeway: .milliseconds(300))
    k.setEventHandler { [weak self] in
      guard let self else { return }
      let processes = AudioProcesses.all()
      let source = self.active?.source ?? ""
      let found = Self.find(processes, announced: source, titles: Self.windowTitles(browser:))
      let event = self.round(
        found, browserBusy: Self.browserBusy(processes, source: source), holdsMicrophone: Self.holdsMicrophone(processes, source: source),
        noteRunning: MeetingRecorder.shared.isRecording)
      let busy = Self.busy(processes)
      DispatchQueue.main.async { self.onRound?(busy) }
      switch event {
      case .noChange: break
      case .started(let s):
        callLog.notice("Call found: \(s.app, privacy: .public) in \(s.source, privacy: .public)")
        DispatchQueue.main.async { self.onCall?(s) }
      case .quiet: DispatchQueue.main.async { self.onQuiet?() }
      case .forgotten: DispatchQueue.main.async { self.onForgotten?() }
      case .ended:
        callLog.notice("Call over: \(source, privacy: .public)")
        DispatchQueue.main.async { self.onEnd?(source) }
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
  private let systemQueue = DispatchQueue(label: "app.fonem.mote.systemlyd", qos: .userInitiated)
  private let lock = NSLock()
  private var me = SpeakerStream("meg")
  private var others = SpeakerStream("andre")
  private var clockFormatter: DispatchSourceTimer?
  private var chain: Task<Void, Never>?
  private var settings = Settings()
  private var heardSystemAudio = false
  private var warnedSystemAudio = false

  private var _id: String?
  private var _started: Date?
  private var _finishing = false
  private var _fromCall = false
  /// The microphone in use (only on the queue), and another one that has been wanted for a while.
  private var inUse: String?
  private var next: (uid: String?, rounds: Int)?
  /// A call that turned up after you started the note yourself.
  private var adopted: (at: Date, named: Bool)?
  private var _microphoneName = ""
  /// The microphone «Meg» is heard through.
  var microphoneName: String { lock.lock(); defer { lock.unlock() }; return _microphoneName }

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
    adopted = nil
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
        self.microphone.avoidWireless = true
        self.next = nil
        self.inUse = self.wantedMicrophone(current: nil)
        if self.microphone.testAudio != nil || MicChoice.candidates().isEmpty {
          try self.microphone.start(deviceUID: "")
        } else if let uid = self.inUse {
          try self.microphone.start(deviceUID: uid)
        } else {
          // You are not using a microphone in the call, and only your headphones have one. Fonem writes down
          // the others, and comes along when you turn the microphone on.
          callLog.notice("Meeting note without a microphone for now: only the headphones have one")
        }
        self.updateMicrophoneName()
      } catch {
        self.discard(note.id)
        DispatchQueue.main.async {
          Dictation.shared.showCard(Card(kind: .failure, heading: t("Fikk ikke startet mikrofonen"), text: error.localizedDescription, seconds: 7))
          self.onChanged?()
        }
        return
      }
      self.startSystemAudio(note: note.id)
      let k = DispatchSource.makeTimerSource(queue: self.ko)
      k.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(100))
      k.setEventHandler { [weak self] in self?.tick() }
      self.clockFormatter = k
      k.resume()
    }
    onChanged?()
    return true
  }

  /// The first time, macOS asks for permission and holds this back until you have answered. That may take
  /// a while, or never happen, so it has its own queue: the microphone and the Stop button work in the meantime.
  private func startSystemAudio(note: String) {
    func stillOn() -> Bool { activeID == note && !finishing }
    systemQueue.async {
      guard stillOn() else { return }
      do {
        try self.system.start()
        if !stillOn() { self.system.halt() }
      } catch {
        callLog.error("Meeting note without audio from the Mac: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  // MARK: The microphone (on the queue)

  private func wantedMicrophone(current: String?) -> String? {
    guard microphone.testAudio == nil else { return nil }
    return CallMicrophone.choose(CallMicrophone.situation(chosen: Store.settings.value.microphone, current: current))
  }

  /// You switch microphone in the meeting, take the headphones off or plug something in: Fonem comes along.
  private func followMicrophone(note: String) {
    guard microphone.testAudio == nil else { return }
    defer { updateMicrophoneName() }
    let wanted = wantedMicrophone(current: inUse)
    guard wanted != inUse else {
      next = nil
      return
    }
    // Devices come and go for a moment in the middle of a switch.
    guard let n = next, n.uid == wanted, n.rounds >= 1 else {
      next = (wanted, (next?.uid == wanted ? next?.rounds ?? 0 : 0) + 1)
      return
    }
    next = nil
    append(me, microphone.halt(), note: note)
    _ = microphone.drain()
    inUse = nil
    guard let wanted else { return }
    do {
      try microphone.start(deviceUID: wanted)
      inUse = wanted
    } catch {
      // Tried again in the next rounds.
      callLog.error("The microphone could not be switched: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func updateMicrophoneName() {
    let name = microphone.testAudio == nil && microphone.recording ? microphone.microphoneName : ""
    lock.lock()
    let changed = name != _microphoneName
    _microphoneName = name
    lock.unlock()
    if changed { callLog.notice("Meeting note listens to: \(name.isEmpty ? "no microphone" : name, privacy: .public)") }
  }

  /// For tests: as if the microphone in use had just been left for another one in the meeting.
  func testSwitchMicrophone() { ko.async { self.inUse = "test" } }

  /// The call was noticed right after you started the note yourself: it belongs to that call, and stops with it.
  func adopt(_ call: CallWatcher.Call) {
    lock.lock()
    let id = _id
    let ours = id != nil && !_finishing && !_fromCall && (_started.map { Date().timeIntervalSince($0) } ?? .infinity) < 180
    if ours {
      _fromCall = true
      adopted = (Date(), Store.meetings.value.first { $0.id == id }?.app.isEmpty == true)
    }
    lock.unlock()
    guard ours, let id else { return }
    Store.meetings.commit(keepingDraft: true) { list in
      if let n = list.firstIndex(where: { $0.id == id }), list[n].app.isEmpty { list[n].app = call.app }
    }
    onChanged?()
  }

  /// The call is over. Should the note stop too? Not when it was only a voice message
  /// just after you started a note for a meeting in the room.
  func endsWithCall() -> Bool {
    lock.lock()
    let id = _id
    guard _fromCall, id != nil, !_finishing else { lock.unlock(); return false }
    guard let a = adopted, Date().timeIntervalSince(a.at) < 60 else { lock.unlock(); return true }
    _fromCall = false
    adopted = nil
    lock.unlock()
    if a.named {
      Store.meetings.commit(keepingDraft: true) { list in
        if let n = list.firstIndex(where: { $0.id == id }) { list[n].app = "" }
      }
    }
    onChanged?()
    return false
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
    followMicrophone(note: id)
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
    watcher.onCall = { s in
      let r = MeetingRecorder.shared
      if r.isRecording, !r.finishing {
        if !r.fromCall { return r.adopt(s) }
        // You went from one meeting to another.
        if r.endsWithCall() { r.halt() } else { return r.adopt(s) }
      }
      // While the note from the previous meeting is being finished, the question waits.
      offer(s)
    }
    watcher.onEnd = { source in
      answers.clear(source)
      withdraw()
      // A note that was started from a call stops when the call is over.
      if MeetingRecorder.shared.endsWithCall() { MeetingRecorder.shared.halt() }
    }
    watcher.onForgotten = { withdraw() }
    watcher.onRound = { answers.observe($0) }
    watcher.onQuiet = { askIfOver(nil) }
    watcher.start()
  }

  /// What you have answered already: closed the question, or stopped the note yourself. It counts until the call is over,
  /// or the program has been silent for a while: then the next meeting is a new one.
  struct Answers {
    private var all: [String: (at: Date, named: Bool, silent: Int)] = [:]
    mutating func add(_ s: CallWatcher.Call, now: Date = Date()) { all[s.source] = (now, s.isNamed, 0) }
    mutating func clear(_ source: String) { all[source] = nil }
    /// Once every two seconds, with the programs using audio.
    mutating func observe(_ busy: Set<String>) {
      for (source, a) in all {
        let silent = busy.contains(source) ? 0 : a.silent + 1
        all[source] = silent >= 5 ? nil : (a.at, a.named, silent)
      }
    }
    func has(_ s: CallWatcher.Call, now: Date = Date()) -> Bool {
      guard let a = all[s.source] else { return false }
      // «No» to an unknown page is not «no» to a meeting in the same browser later on.
      return now.timeIntervalSince(a.at) < (s.isNamed && !a.named ? 120 : 45 * 60)
    }
  }
  private static var answers = Answers()

  /// «No thanks»: the question must not come back for this call.
  static func decline() {
    if let s = CallWatcher.shared.active ?? pending?.call { answers.add(s) }
    withdraw()
  }

  static var startHelp: String {
    let shortcut = Hotkey.meetingShortcut(Store.settings.value)
    return t("Start møtenotat") + (shortcut.isEmpty ? "" : "  " + shortcut)
  }

  /// A repeated Stream Deck press must never toggle or restart the recording.
  static func startFromBackground() {
    guard !MeetingRecorder.shared.isRecording, !MeetingRecorder.shared.finishing else { return }
    let call = CallWatcher.shared.active
    if MeetingRecorder.shared.start(app: call?.app ?? "", fromCall: call != nil) {
      Dictation.shared.showCard(Card(heading: t("Møtenotatet er i gang"), text: t("Stopp det fra menylinja eller under Møter i Fonem."), seconds: 4))
    }
  }

  /// You stop the note yourself.
  static func stop() {
    if MeetingRecorder.shared.fromCall, let s = CallWatcher.shared.active { answers.add(s) }
    MeetingRecorder.shared.halt()
  }

  /// Nothing but sound from the browser for five minutes. Waits for its turn, and goes away if you come back to the meeting.
  /// `shown`: the card, once it has been shown. Comes again after five more minutes.
  private static func askIfOver(_ shown: String?) {
    let mine = shown != nil && Overlay.shared.model.card?.id == shown
    let r = MeetingRecorder.shared
    guard r.isRecording, !r.finishing, r.fromCall, CallWatcher.shared.isQuiet else {
      if mine { Dictation.shared.showCard(nil) }
      return
    }
    var id = shown
    if shown == nil, Dictation.shared.phase == .idle, Overlay.shared.model.card == nil {
      let card = Card(kind: .call, heading: t("Er møtet ferdig?"), text: t("Fonem tar fortsatt møtenotat."), button: t("Stopp"), handling: "stopp-mote", seconds: 60)
      id = card.id
      Dictation.shared.showCard(card)
    } else if shown != nil, !mine {
      return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { askIfOver(id) }
  }

  /// How long the question stays, unless you answer it or the call ends.
  static let offerSeconds = 120.0
  private static var pending: (call: CallWatcher.Call, until: Date, card: String)?
  private static var offerTimer: DispatchSourceTimer?

  /// Asks whether to take notes. A dictation or another card may be in the way or take its place;
  /// then the question comes back afterwards. Before, it was asked once and could disappear unseen.
  private static func offer(_ s: CallWatcher.Call) {
    guard Store.settings.value.detectCalls, !answers.has(s) else { return }
    // Already asking: the name has become known.
    if pending?.call.source == s.source { return ask() }
    withdraw()
    pending = (s, Date().addingTimeInterval(offerSeconds), "")
    offerTimer?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 1.5, repeating: 1.5, leeway: .milliseconds(200))
    timer.setEventHandler { ask() }
    offerTimer = timer
    timer.resume()
    ask()
  }

  private static func ask() {
    guard let p = pending, let active = CallWatcher.shared.active, active.source == p.call.source,
      Store.settings.value.detectCalls, !MeetingRecorder.shared.isRecording || MeetingRecorder.shared.finishing, Date() < p.until
    else { return withdraw() }
    if MeetingRecorder.shared.finishing { return }
    guard Dictation.shared.phase == .idle, Overlay.shared.model.card == nil || Overlay.shared.model.card?.id == p.card else { return }
    // Already there, unless the name of the service has become known since.
    if Overlay.shared.model.card?.id == p.card, active.app == p.call.app { return }
    let title = active.browser && !active.isNamed ? t("Samtale i \(active.app)?") : t("Samtale i \(active.app)")
    let card = Card(kind: .call, heading: title, text: t("Vil du ta møtenotat? Alt blir på Macen."), button: t("Start"), handling: "start-mote", seconds: max(3, p.until.timeIntervalSinceNow))
    if p.card.isEmpty { callLog.notice("Asks about meeting notes: \(active.app, privacy: .public)") }
    pending = (active, p.until, card.id)
    Dictation.shared.showCard(card)
  }

  /// The question is answered, or no longer makes sense.
  static func withdraw() {
    let card = pending?.card
    pending = nil
    offerTimer?.cancel()
    offerTimer = nil
    if let card, Overlay.shared.model.card?.id == card { Dictation.shared.showCard(nil) }
  }

  /// The buttons in the cards that concern meetings. True when the action was taken.
  static func perform(_ handling: String, reveal: ((String) -> Void)?) -> Bool {
    switch handling {
    case "stopp-mote": stop()
    case "start-mote":
      withdraw()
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

  /// What the note in progress hears, for the line under the clock.
  static func listening(others: Bool, microphone: String) -> String {
    guard !microphone.isEmpty else { return others ? t(" · hører de andre") : t(" · venter på lyd") }
    return (others ? t(" · hører deg og de andre") : t(" · hører mikrofonen din")) + " · " + microphone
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
