import AVFoundation
import AppKit

// ============================================================
//  Dictation from key press to pasted text.
//
//    hold the hotkey              → speak → release → the text is pasted
//    double-press / + space       → hands-free: press again to paste
//    esc                          → cancel (can be undone)
//
//  While you speak, finished chunks are sent to the speech model at
//  your pauses. When you release, only the last chunk is left —
//  which is why long dictations also come quickly.
// ============================================================

/// The message shown above the pill.
struct Card: Equatable {
  enum Kind { case info, failure, hint, update, call }
  var id = UUID().uuidString
  var kind: Kind = .info
  var heading: String
  var text: String = ""
  var button: String? = nil
  var handling: String? = nil     // what the button does (interpreted in Dictation.perform)
  var seconds: Double = 5
}

final class Dictation {
  static let shared = Dictation()

  enum Phase: String { case idle = "hvile", recording = "tar-opp", handsFree = "handsfri", processing = "behandler" }

  private(set) var phase: Phase = .idle
  private(set) var commandMode = false
  let recorder = Recorder()
  let hotkey = Hotkey()

  /// The phase changed (the overlay, menu bar and window follow along).
  var onChanged: (() -> Void)?
  /// A dictation is finished and saved.
  var onFinish: ((HistoryEntry) -> Void)?
  /// Show a message above the pill.
  var onCard: ((Card?) -> Void)?
  /// Events from «velg egen hurtigtast» (choose your own hotkey).
  var onCapture: ((Hotkey.Event) -> Void)?
  /// Open the main window (on a specific page).
  var onOpen: ((String) -> Void)?
  /// For tests: the text is delivered here instead of being pasted (the clipboard is not touched).
  var testOutput: ((String) -> Void)?
  /// For tests: how many times another key came while the hotkey was held.
  private(set) var interruptedCount = 0

  /// For tests: text is only pasted when this answers yes (otherwise pasting is skipped).
  var pasteOnlyWhen: (() -> Bool)?

  /// For tests: a key event injected directly, as if it came from the hotkey.
  func testEvent(_ h: Hotkey.Event) { receive(h) }

  /// For tests: the keyboard listener is off, so the test never reacts to what the user actually presses.
  var listeningDisabled = false {
    didSet { if listeningDisabled { hotkey.halt() } }
  }

  private var session: Session?
  /// Dictations that have been spoken, but are still being written while the next one is recorded. The oldest first.
  private var finishing: [Session] = []
  private let audioQueue = DispatchQueue(label: "app.fonem.lyd", qos: .userInitiated)
  private var ticker: Timer?
  private var tapWait: DispatchWorkItem?
  private var slowNotice: DispatchWorkItem?
  private var cancelled: (audio: [Float], handsFree: Bool)?
  private var lastText = ""
  private var lastID: String?
  private var pruneTimer: Timer?

  func forgetLast(_ id: String? = nil) {
    guard id == nil || id == lastID else { return }
    lastText = ""
    lastID = nil
    onChanged?()
  }

  var hasWork: Bool { phase != .idle || !finishing.isEmpty }

  func finishForQuit() {
    if phase == .recording || phase == .handsFree { halt() }
  }
  private var bluetoothWarnedAt: Date?
  private var accessWatcher: Timer?
  private var failedStarts = 0

  /// The app may open itself again for the sake of Accessibility, but never in a loop, and never during tests.
  static func mayRelaunchForAccess(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
    guard ProcessInfo.processInfo.environment["FONEM_DATA"] == nil else { return false }
    let key = "tilgangOmstart"
    if let last = defaults.object(forKey: key) as? Date, now.timeIntervalSince(last) < 600 { return false }
    defaults.set(now, forKey: key)
    return true
  }

  static let rate = SpeechEngine.rate
  private static let maxSeconds = 20.0 * 60
  private static let warningSeconds = 19.0 * 60

  private init() {
    hotkey.onEvent = { [weak self] h in self?.receive(h) }
  }

  // MARK: Startup

  func start() {
    let i = Store.settings.value
    applySettings(i)
    if let initial = Store.history.value.first { lastText = initial.text; lastID = initial.id }
    if !listeningDisabled { hotkey.start() }
    // Accessibility can be granted (or revoked) while the app is running.
    accessWatcher = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      guard let self, !self.listeningDisabled else { return }
      if AXIsProcessTrusted() {
        if !self.hotkey.isRunning {
          if self.hotkey.start() {
            self.failedStarts = 0
            AppCore.stateChanged()
          } else {
            self.failedStarts += 1
            // macOS says yes, but the listener cannot start: some Macs only let it start after the app is opened
            // again once access has been given. Fonem does that itself, at most once every ten minutes.
            if self.failedStarts >= 2, Self.mayRelaunchForAccess() {
              log("Accessibility is on, but the hotkey cannot listen: opening Fonem again.")
              AppCore.relaunch(quietly: !MainWindow.shared.isShown)
            }
          }
        }
      } else if self.hotkey.isRunning {
        self.hotkey.halt()
        // Without the listener, no release event ever arrives: end a recording that is being held.
        if self.phase == .recording, self.session?.handsFree == false { self.halt() }
      }
    }
    if Permissions.hasMicrophone, let m = ModelCatalog.find(i.model), ModelCatalog.isInstalled(m) {
      let support = LanguageBlend.support(for: i)
      SpeechEngine.shared.warmUp(i.model, support: support)
      if support != nil { LanguageBlend.warmUp() }
    }
    if i.cleanup == .smart { LanguageModel.warmUp() }
    RecordingStore.pruneOld()
    pruneTimer?.invalidate()
    pruneTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in RecordingStore.pruneOld() }
  }

  func applySettings(_ i: Settings) {
    hotkey.store(i)
    FnKeyGuard.apply(i)
    SoundEffects.shared.isOn = i.sounds
    SoundEffects.shared.strength = Float(i.volume)
    SpeechEngine.shared.setUnloadDelay(afterMinutes: i.releaseModelAfterMin)
  }

  var hotkeyRunning: Bool { hotkey.isRunning }

  // MARK: Events from the keyboard

  private func receive(_ h: Hotkey.Event) {
    guard !AppCore.quitting else { return }
    let i = Store.settings.value
    switch h {
    case .down(let command):
      switch phase {
      case .idle:
        start(handsFree: false, command: command && i.commandMode)
      case .recording:
        // A second press right after a short press: hands-free.
        if tapWait != nil, let session {
          tapWait?.cancel()
          tapWait = nil
          lockHandsFree(session)
        }
      case .handsFree:
        guard let session else { return }
        if Date().timeIntervalSince(session.handsFreeSince ?? session.started) < 0.5 { cancel(silent: true) } else { halt() }
      case .processing:
        // You have more to say before the last text is written. Every word counts from the moment the key is pressed.
        // (The second press of a double press that ended a hands-free dictation is not a new one.)
        if let o = session, o.handsFree, Date().timeIntervalSince(o.processingStart ?? .distantPast) < 0.5 { break }
        guard setAside() else { break }
        start(handsFree: false, command: command && i.commandMode)
        resumeIfNotStarted()
      }

    case .up:
      guard phase == .recording, let session, !session.handsFree, tapWait == nil else { return }
      if Date().timeIntervalSince(session.started) < 0.5 {
        // A short press. Wait half a second for another press before rejecting it.
        let pending = DispatchWorkItem { [weak self] in
          guard let self, self.session === session, self.tapWait != nil else { return }
          self.tapWait = nil
          self.cancel(silent: true)
          let keyStroke = Hotkey.shortcutLabel(Store.settings.value)
          self.showCard(Card(kind: .hint, heading: t("Hold inne \(keyStroke) mens du snakker"), text: t("Dobbelttrykk for å diktere uten å holde."), seconds: 3.5))
        }
        tapWait = pending
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: pending)
      } else {
        halt()
      }

    case .command:
      guard phase == .recording, let session, !session.handsFree else { return }
      if i.commandMode, Date().timeIntervalSince(session.started) < 1.2 {
        session.command = true
        commandMode = true
        onChanged?()
      } else if Date().timeIntervalSince(session.started) < 1.0 {
        cancel(silent: true)
      }

    case .interrupted:
      interruptedCount += 1
      // Another key right after the hotkey: it was an ordinary shortcut, not dictation.
      guard phase == .recording, let session, !session.handsFree, Date().timeIntervalSince(session.started) < 1.0 else { return }
      cancel(silent: true)

    case .handsFree:
      guard phase == .recording, let session, !session.handsFree else { return }
      tapWait?.cancel()
      tapWait = nil
      lockHandsFree(session)

    case .esc:
      if phase != .idle { cancel(silent: false) }

    case .startMeeting:
      guard !Permissions.isScreenLocked else { return }
      Meetings.startFromBackground()

    case .pasteLast:
      pasteLastDictation()

    case .copyLast:
      guard !lastText.isEmpty else { return }
      Paster.copy(lastText)
      showCard(Card(heading: t("Kopiert"), text: t("Siste diktering ligger på utklippstavla."), seconds: 2.2))

    case .notepad:
      Notepad.shared.toggle()

    case .polish:
      polish()

    case .captured, .captureCancelled:
      onCapture?(h)
    }
  }

  /// Click on the pill: start hands-free, or paste when it is already running.
  func toggleHandsFree() {
    switch phase {
    case .idle: start(handsFree: true, command: false)
    case .handsFree, .recording: halt()
    case .processing:
      guard setAside() else { break }
      start(handsFree: true, command: false)
      resumeIfNotStarted()
    }
  }

  /// What the pill shows. The microphone needs a moment to wake up, and the pill says it is recording only when it really is:
  /// what you say before that is lost.
  var visiblePhase: Phase {
    guard phase == .recording || phase == .handsFree, session?.microphoneReady == nil else { return phase }
    return finishing.isEmpty ? .idle : .processing
  }

  /// Lets the dictation that is being written finish in the background, so a new one can start.
  /// Not possible while a command or a polish is at work: they change the selected text.
  private func setAside() -> Bool {
    guard phase == .processing, let o = session, !commandMode else { return false }
    slowNotice?.cancel()
    slowNotice = nil
    finishing.append(o)
    session = nil
    phase = .idle
    return true
  }

  /// The new dictation could not start (no microphone, for example): back to the one that is being written.
  private func resumeIfNotStarted() {
    if session == nil { returnToIdle() }
  }

  /// Is somebody still waiting for this text?
  private func isWanted(_ o: Session) -> Bool {
    !o.isCancelled && (session === o || finishing.contains { $0 === o })
  }

  /// This dictation is over. If another one is already being recorded, it is left alone.
  private func done(_ o: Session) {
    finishing.removeAll { $0 === o }
    if session === o { returnToIdle() }
  }

  func cancelFromPill() {
    if phase != .idle { cancel(silent: false) }
  }

  // MARK: Start

  private func start(handsFree: Bool, command: Bool) {
    guard !AppCore.quitting else { return }
    // On a locked screen nothing is recorded and nothing is pasted.
    if recorder.testAudio == nil, Permissions.isScreenLocked { return }
    let i = Store.settings.value
    guard Permissions.hasMicrophone || recorder.testAudio != nil else {
      if Permissions.microphone == "ikke-spurt" {
        Permissions.requestMicrophone { _ in }
      } else {
        SoundEffects.shared.play(.failure)
        showCard(Card(kind: .failure, heading: t("Fonem har ikke tilgang til mikrofonen"), text: t("Slå den på i Systeminnstillinger."), button: t("Åpne"), handling: "apne-mikrofon", seconds: 7))
      }
      return
    }
    guard let m = ModelCatalog.find(i.model), ModelCatalog.isInstalled(m) else {
      SoundEffects.shared.play(.failure)
      showCard(Card(kind: .failure, heading: t("Talemodellen er ikke lastet ned"), text: t("Hent den i Fonem før du dikterer."), button: t("Åpne Fonem"), handling: "apne-modell", seconds: 7))
      return
    }

    onCard?(nil)
    cancelled = nil
    stopMicTest()
    let new = Session(settings: i)
    new.handsFree = handsFree
    new.command = command
    new.after = finishing.last
    if handsFree { new.handsFreeSince = Date() }
    session = new
    commandMode = command
    phase = handsFree ? .handsFree : .recording
    hotkey.setSessionActive(true)
    onChanged?()

    SpeechEngine.shared.warmUp(i.model, support: LanguageBlend.support(for: i))
    DispatchQueue.global(qos: .userInitiated).async {
      let f = Paster.focus()
      new.setFocus(f)
    }

    let microphone = i.microphone
    audioQueue.async { [weak self] in
      guard let self else { return }
      do {
        let choice = CallMicrophone.forDictation(microphone)
        self.recorder.avoidWireless = choice.inCall
        try self.recorder.start(deviceUID: choice.uid)
        DispatchQueue.main.async {
          new.microphoneUID = choice.uid
          self.microphoneStarted(new)
        }
      } catch {
        DispatchQueue.main.async {
          guard self.session === new else { return }
          self.done(new)
          SoundEffects.shared.play(.failure)
          self.showCard(Card(kind: .failure, heading: t("Fikk ikke startet mikrofonen"), text: error.localizedDescription, button: t("Innstillinger"), handling: "apne-innstillinger", seconds: 7))
        }
      }
    }

    ticker?.invalidate()
    ticker = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
    if let ticker { RunLoop.main.add(ticker, forMode: .common) }
  }

  private func microphoneStarted(_ o: Session) {
    // (If the dictation was cancelled in the meantime, whoever cancelled it has already queued the stop.)
    guard session === o, phase == .recording || phase == .handsFree else { return }
    o.microphoneReady = Date()
    onChanged?()
    // The start sound only plays once recording has actually begun, and not for quick shortcuts like fn + arrow.
    let wait = max(0, 0.16 - Date().timeIntervalSince(o.started))
    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
      guard let self, self.session === o, self.phase == .recording || self.phase == .handsFree, self.tapWait == nil else { return }
      SoundEffects.shared.play(o.handsFree ? .locked : .start)
      o.startSoundPlayed = true
      if o.settings.muteMedia {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
          guard self.session === o, self.phase == .recording || self.phase == .handsFree else { return }
          SystemAudio.mute()
        }
      }
    }
    // Wireless headphones switch to phone quality when the microphone is in use.
    let selected = o.microphoneUID
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let unit = selected.isEmpty ? AudioDevices.defaultInput() : AudioDevices.inputs().first { $0.uid == selected }
      guard let unit, unit.isBluetooth else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
        guard let self, self.session === o, self.phase == .recording || self.phase == .handsFree else { return }
        if let lastTime = self.bluetoothWarnedAt, Date().timeIntervalSince(lastTime) < 6 * 3600 { return }
        self.bluetoothWarnedAt = Date()
        self.showCard(Card(kind: .hint, heading: t("Trådløs mikrofon gir dårligere lyd"), text: t("Den innebygde mikrofonen treffer bedre. Bytt i Innstillinger."), seconds: 5))
      }
    }
  }

  private func lockHandsFree(_ o: Session) {
    o.handsFree = true
    o.handsFreeSince = Date()
    phase = .handsFree
    if o.startSoundPlayed || o.microphoneReady != nil { SoundEffects.shared.play(.locked) }
    o.startSoundPlayed = true
    onChanged?()
  }

  // MARK: While recording

  private func tick() {
    guard let o = session, phase == .recording || phase == .handsFree else { return }
    o.highestLevel = max(o.highestLevel, recorder.audioLevel)
    let n = recorder.total
    let secs = Double(n) / Double(Self.rate)

    if secs >= Self.maxSeconds {
      showCard(Card(heading: t("20 minutter er grensen"), text: t("Teksten limes inn nå. Start en ny diktering for å fortsette."), seconds: 6))
      halt()
      return
    }
    if secs >= Self.warningSeconds, !o.notified {
      o.notified = true
      SoundEffects.shared.play(.warning)
      showCard(Card(kind: .hint, heading: t("Ett minutt igjen"), text: t("En diktering kan vare i 20 minutter."), seconds: 6))
    }

    // Send a finished chunk on when you pause.
    if let cut = Self.cutPoint(total: n, cutIndex: o.cutIndex, longest: Stitcher.chunkSeconds, slice: { self.recorder.slice(from: $0, to: n) }) {
      enqueueChunk(o, audio: recorder.slice(from: o.cutIndex, to: cut), to: cut)
    }
  }

  /// Where a finished chunk can be cut while recording is running, or nil when it is too early.
  /// After 15 seconds it is cut at the first pause, and no later than `longest` seconds
  /// where it is quietest. `slice` gives the audio from a position up to `total`.
  static func cutPoint(total n: Int, cutIndex: Int, longest: Int = 28, slice: (Int) -> [Float]) -> Int? {
    let new = n - cutIndex
    guard new >= 15 * rate else { return nil }
    let tail = slice(n - rate * 6 / 10)
    if AudioLevel.rms(tail[...]) < 0.006 { return n - rate * 3 / 10 }
    guard new >= longest * rate else { return nil }
    let win = slice(n - 4 * rate)
    return n - 4 * rate + quietestPoint(win)
  }

  /// The point in the audio where it is quietest (in 0.2-second windows).
  static func quietestPoint(_ audio: [Float]) -> Int {
    let win = rate / 5
    guard audio.count > win * 2 else { return audio.count }
    var best = audio.count - win
    var lowest = Float.greatestFiniteMagnitude
    var i = 0
    while i + win <= audio.count {
      let r = AudioLevel.rms(audio[i..<(i + win)])
      if r < lowest {
        lowest = r
        best = i + win / 2
      }
      i += win / 2
    }
    return best
  }

  private func enqueueChunk(_ o: Session, audio: [Float], to: Int) {
    o.cutIndex = to
    guard !audio.isEmpty else { return }
    let previous = o.chain
    o.chain = Task.detached(priority: .userInitiated) {
      await previous?.value
      await Self.processChunk(o, audio)
    }
  }

  /// Transcribes one chunk and joins it to what has been said so far. The chunk also hears the end of the previous one,
  /// so a sentence that was cut in two is written by a pass that heard all of it (see Stitching.swift).
  static func processChunk(_ o: Session, _ audio: [Float]) async {
    if o.isCancelled { return }
    let i = o.settings
    let support = LanguageBlend.support(for: i)
    func transcribe(_ audio: [Float], lead: Int, previous: String) async throws -> Transcription {
      try await SpeechEngine.shared.transcribeAsync(
        audio, model: i.model, language: i.language, prompt: Prompt.build(dictionary: o.dictionary, previous: previous, language: i.language), support: support, lead: lead, previousLanguage: o.language, canCancel: !o.isRetry, complete: true)
    }
    do {
      let pending = o.pending
      let lead = !Stitcher.canJoin(pending) ? [] : Stitcher.lead(o.previousAudio, own: audio.count)
      o.previousAudio = audio
      let seconds = Double(lead.count) / Double(rate)
      var joined: String?
      var independent: Transcription?
      if !lead.isEmpty {
        let t = try await transcribe(lead + audio, lead: lead.count, previous: Stitcher.withoutTail(o.rawSoFar, seconds: seconds))
        if o.isCancelled || t.isSilent { o.previousAudio = []; return }
        if t.skippedLead { independent = t }
        else if t.hasSpeech { joined = Stitcher.join(pending, Cleanup.withoutInventedEnd(t.text), seconds: seconds) }
        if joined != nil { o.heard(t.language) }
        if joined == nil && independent == nil {
          log("Chunk not joined: transcribed on its own")
          // The texts themselves only in a test run, never in the log.
          if ProcessInfo.processInfo.environment["FONEM_FEILSOK"] != nil, CommandLine.arguments.contains("--test-flyt") { print("  A: \(pending.suffix(220))\n  B: \(t.text.prefix(220))") }
        }
      }
      if joined == nil {
        let t: Transcription
        if let independent { t = independent }
        else { t = try await transcribe(audio, lead: 0, previous: o.rawSoFar) }
        if o.isCancelled || !t.hasSpeech { o.previousAudio = []; return }
        // Noise after the last word is often heard as a subtitle («Takk for at du så på»).
        if !pending.isEmpty, Cleanup.isHallucination(Cleanup.normalize(t.text)) { return }
        if i.language == SpeechLanguage.auto, !pending.isEmpty, t.language != o.language {
          // Finish in the old language before adopting the new one (German “um” is not a filler).
          await finishChunks(o)
          if o.isCancelled { return }
        }
        o.heard(t.language)
        o.spokenClosing = t.spokenClosing
        joined = Self.joinChunks([o.pending, t.text])
      }
      // Whole sentences nothing more will happen to are cleaned up right away.
      let (done, rest) = Stitcher.settled(joined ?? pending, keep: Stitcher.reach(Stitcher.overlapSeconds) + 10)
      o.pending = rest
      await settle(o, done)
    } catch {
      log("Transcription failed: \(error.localizedDescription)")
      o.setError(error)
    }
  }

  /// The last words are in: clean up what is left.
  static func finishChunks(_ o: Session) async {
    let rest = o.pending
    o.pending = ""
    if !o.isCancelled { await settle(o, rest) }
  }

  private static func settle(_ o: Session, _ raw: String) async {
    guard !raw.isEmpty else { return }
    let cleaned = o.command ? Cleanup.normalize(raw) : await Cleanup.cleanChunk(raw, o.chunkConfig(so: o.rawSoFar + " " + raw))
    o.append(raw: raw, cleaned: cleaned)
  }

  // MARK: Stop and paste

  private func halt() {
    guard let o = session, phase == .recording || phase == .handsFree else { return }
    tapWait?.cancel()
    tapWait = nil
    ticker?.invalidate()
    ticker = nil
    o.highestLevel = max(o.highestLevel, recorder.audioLevel)
    phase = .processing
    o.processingStart = Date()
    onChanged?()
    SystemAudio.restore()

    audioQueue.async { [weak self] in
      guard let self else { return }
      // The microphone delivers audio in chunks of around 0.1 s. Wait until the chunk with the last
      // syllable has arrived, or the end of the last word gets clipped.
      Thread.sleep(forTimeInterval: self.recorder.tail)
      let audio = self.recorder.halt()
      DispatchQueue.main.async {
        // The stop sound plays after the microphone is off, so it does not end up in the recording.
        if o.startSoundPlayed, self.session === o, !o.isCancelled { SoundEffects.shared.play(.halt) }
        self.recordingFinished(o, audio)
      }
    }
  }

  private func recordingFinished(_ o: Session, _ audio: [Float]) {
    guard isWanted(o) else { return }
    o.audio = audio
    let secs = Double(audio.count) / Double(Self.rate)
    // Under half a second is not a dictation.
    if secs < 0.5 {
      done(o)
      // But if you held the key for longer, the microphone has let you down, and you should know.
      if let began = o.microphoneReady, let end = o.processingStart, end.timeIntervalSince(began) > 1.2 { showHeardNothing() }
      return
    }
    if audio.count > o.cutIndex {
      enqueueChunk(o, audio: Array(audio[o.cutIndex...]), to: audio.count)
    }
    let slowWork = DispatchWorkItem { [weak self] in
      guard let self, self.session === o, self.phase == .processing else { return }
      self.showCard(Card(kind: .hint, heading: t("Tar litt lenger tid enn vanlig"), text: t("Teksten kommer straks."), seconds: 6))
    }
    slowNotice = slowWork
    DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: slowWork)

    let chain = o.chain
    let before = o.after?.writing
    o.after = nil
    o.writing = Task.detached(priority: .userInitiated) {
      await chain?.value
      await Self.finishChunks(o)
      // Long dictations: ask the language model where a new topic starts (it only answers with numbers).
      var hints: [String: Set<Int>] = [:]
      let pressure = DictationPerformance.underPressure
      let elapsed = Date().timeIntervalSince(o.processingStart ?? Date())
      if !o.command, !o.isCancelled, o.settings.paragraphs, o.settings.cleanup == .smart,
        DictationPerformance.shouldSuggestParagraphs(pressure: pressure, elapsed: elapsed) {
        let atStart = Paster.focus(includeField: false)
        var config = CleanupConfig(o.settings, category: atStart.category)
        if AppCategories.isSingleLine(atStart.bundleID) { config.paragraphs = false }
        hints = await Cleanup.paragraphHints(Self.joinChunks(o.result.0), config)
      }
      // What was said first is pasted first.
      if let before {
        await before.value
        // The app must have fetched the first text before the next one is put on the clipboard.
        while !Task.isCancelled {
          let remaining = await MainActor.run { Paster.remainingPasteDelay() }
          if remaining <= 0 { break }
          try? await Task.sleep(for: .seconds(remaining))
        }
      }
      // Where the text should go is read at the very end: you may have switched fields while you were speaking.
      let focusStart = Date()
      let focus = Paster.focus()
      let focusMs = Int(Date().timeIntervalSince(focusStart) * 1000)
      DictationPerformance.logger.notice("stopToCleanupMs=\(Int(elapsed * 1000)) focusMs=\(focusMs) pressure=\(pressure)")
      let finalHints = hints
      await MainActor.run { Dictation.shared.finish(o, focus, finalHints) }
    }
  }

  private func showHeardNothing() {
    let name = recorder.microphoneName
    let text = name.isEmpty ? t("Er mikrofonen dempet, eller er feil mikrofon valgt?") : t("Fonem lyttet på \(name). Er den dempet, eller er feil mikrofon valgt?")
    showCard(Card(kind: .hint, heading: t("Hørte ingenting"), text: text, button: t("Innstillinger"), handling: "apne-innstillinger", seconds: 6))
  }

  private func finish(_ o: Session, _ focus: FocusInfo, _ hints: [String: Set<Int>] = [:]) {
    guard isWanted(o) else { return }
    if session === o {
      slowNotice?.cancel()
      slowNotice = nil
    }
    let i = o.settings
    let (chunks, raw, failure) = o.result

    if chunks.isEmpty, let failure {
      done(o)
      SoundEffects.shared.play(.failure)
      showCard(Card(kind: .failure, heading: t("Fikk ikke gjort om talen til tekst"), text: failure.localizedDescription, seconds: 6))
      return
    }
    var text = Self.joinChunks(chunks)
    if text.isEmpty {
      done(o)
      if o.highestLevel < 0.06 {
        showHeardNothing()
      }
      return
    }

    if o.command, failure == nil, !AppCore.quitting {
      performCommand(o, instruction: text, focus: focus)
      return
    }

    var enter = false
    if i.pressEnter, !o.command {
      let without = Cleanup.replace(text, #"[\s,.]*(?:trykk enter|trykk på enter|press enter|hit enter)[.!]?\s*$"#, "", caseInsensitive: true)
      if without != text, !without.isEmpty {
        text = without
        enter = failure == nil && !AppCore.quitting
      }
    }

    var config = CleanupConfig(i, category: focus.category)
    config.language = o.language
    if focus.isAI {
      // AI chats and terminals: write what was said, without polishing the tone.
      config.style = .formal
    }
    if AppCategories.isSingleLine(focus.bundleID) { config.paragraphs = false }
    text = Cleanup.finish(text, config, hints: hints)
    guard !text.isEmpty else {
      done(o)
      return
    }
    lastText = text
    lastID = o.id

    let out = Paster.adapt(text, to: focus, spaceAfter: i.spaceAfter)
    var pasted = false
    if o.command {
      // An incomplete instruction must never replace the selected text.
      save(o, text: text, raw: raw.joined(separator: " "), focus: focus)
      done(o)
      showCard(Card(kind: .failure, heading: t("Kommandoen ble ikke utført"), text: t("Sjekk utkastet med «Lim inn siste diktering»."), seconds: 7))
      return
    } else if let testOutput {
      testOutput(out)
      pasted = true
    } else if let pasteOnlyWhen, !pasteOnlyWhen() {
      log("Paste skipped by the test")
      pasted = true
    } else if focus.isSecureField {
      Paster.copy(text)
    } else {
      pasted = Paster.paste(out, focus: focus, pressEnter: enter)
      // If you correct a word right afterwards, Fonem asks whether it should go into the dictionary.
      if failure == nil, pasted, !enter { WordLearning.follow(pasted: out, focus: focus) }
    }
    save(o, text: text, raw: raw.joined(separator: " "), focus: focus)
    done(o)
    if failure != nil {
      showCard(Card(kind: .failure, heading: t("En del av teksten mangler"), text: t("Noe gikk galt underveis. Sjekk teksten før du sender den."), seconds: 7))
    } else if !pasted {
      showCard(Card(heading: t("Fant ikke noe tekstfelt"), text: t("Teksten er kopiert. Lim den inn med ⌘V."), seconds: 6))
    }
  }

  /// Joins the chunks into one text. Where a chunk ended in the middle of a sentence,
  /// the next one continues with a lowercase letter.
  static func joinChunks(_ chunks: [String]) -> String {
    var out = ""
    for bit in chunks {
      var b = bit.trimmingCharacters(in: .whitespaces)
      guard !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
      if out.isEmpty {
        out = b
        continue
      }
      // What comes after a list does not belong to the last point.
      if ParagraphSplitter.isListLine(out.components(separatedBy: "\n").last ?? ""), out.contains("\n") {
        out += "\n" + b
        continue
      }
      let end = out.trimmingCharacters(in: .whitespaces).last ?? "."
      if !".!?…:\n".contains(end) { b = Paster.continued(b) }
      // Chinese, Japanese and Thai have no spaces.
      let noSpace = Script.isCJK(end) || Script.isSoutheastAsian(end) || b.first.map(Script.isCJK) ?? false
      out += (out.hasSuffix("\n") || b.hasPrefix("\n") || noSpace) ? b : " " + b
    }
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func save(_ o: Session, text: String, raw: String, focus: FocusInfo, app: String? = nil) {
    let i = o.settings
    let secs = Double(o.audio.count) / Double(Self.rate)
    var row = HistoryEntry()
    row.id = o.id
    row.text = text
    row.raw = raw
    row.app = app ?? focus.appName
    row.seconds = secs
    row.word = Cleanup.wordCount(text)
    row.processingMs = Int(Date().timeIntervalSince(o.processingStart ?? Date()) * 1000)
    row.category = focus.isAI ? "ki" : focus.category.rawValue
    row.hasAudio = i.saveHistory && i.saveAudio

    if i.saveHistory {
      Store.history.commit(keepingDraft: true) { h in
        h.insert(row, at: 0)
        if h.count > 4000 { h.removeLast(h.count - 4000) }
      }
      if i.saveAudio {
        let audio = o.audio
        let id = o.id
        RecordingStore.save(audio, id: id)
      }
    }
    Store.statistics.commit(keepingDraft: true) { s in
      let n = Statistics.key(row.timestamp)
      var d = s.days[n] ?? Statistics.Day()
      d.word += row.word
      d.seconds += row.seconds
      d.total += 1
      s.days[n] = d
      if !row.app.isEmpty { s.apps[row.app, default: 0] += row.word }
      s.categories[row.category, default: 0] += row.word
    }
    onFinish?(row)
  }

  // MARK: Command mode

  private func performCommand(_ o: Session, instruction: String, focus: FocusInfo) {
    guard LanguageModel.isAvailable else {
      returnToIdle()
      SoundEffects.shared.play(.failure)
      showCard(Card(kind: .failure, heading: t("Kommandomodus trenger Apple Intelligence"), text: t("Språkmodellen på Macen er ikke klar (\(LanguageModel.status))."), seconds: 7))
      return
    }
    let language = o.settings.language
    func execute(_ selectedText: String?) {
      Task.detached(priority: .userInitiated) {
        let response = await LanguageModel.perform(instruction: instruction, text: selectedText, language: language)
        await MainActor.run {
          let `self` = Dictation.shared
          guard self.session === o, !o.isCancelled else { return }
          self.slowNotice?.cancel()
          guard let response else {
            self.returnToIdle()
            SoundEffects.shared.play(.failure)
            self.showCard(Card(kind: .failure, heading: t("Fikk ikke utført det"), text: t("Prøv igjen med en kortere instruks."), seconds: 5))
            return
          }
          self.lastText = response
          self.lastID = o.id
          var pasted = false
          if focus.isSecureField { Paster.copy(response) } else { pasted = Paster.paste(response, focus: focus) }
          self.save(o, text: response, raw: instruction, focus: focus, app: focus.appName.isEmpty ? "Kommando" : focus.appName)
          self.returnToIdle()
          if !pasted { self.showCard(Card(heading: t("Fant ikke noe tekstfelt"), text: t("Svaret er kopiert. Lim det inn med ⌘V."), seconds: 6)) }
        }
      }
    }
    if let m = focus.selectedText, !m.isEmpty {
      execute(m)
    } else if focus.isKnownTextField != false, !focus.isSecureField, focus.before == nil {
      // The app does not report the selection itself (web apps): get it with ⌘C.
      Paster.copySelection { execute($0) }
    } else {
      execute(nil)
    }
  }

  // MARK: Polish (⌥ 1)

  /// Fixes typos and punctuation in the selected text. Your words stay as they are.
  func polish() {
    guard phase == .idle else { return }
    let i = Store.settings.value
    guard i.polish else { return }
    guard LanguageModel.isAvailable else {
      SoundEffects.shared.play(.failure)
      showCard(Card(kind: .failure, heading: t("Finpuss trenger Apple Intelligence"), text: t("Språkmodellen på Macen er ikke klar (\(LanguageModel.status))."), seconds: 7))
      return
    }
    let o = Session(settings: i)
    o.processingStart = Date()
    session = o
    phase = .processing
    commandMode = true
    hotkey.setSessionActive(true)
    onChanged?()

    DispatchQueue.global(qos: .userInitiated).async {
      let focus = Paster.focus()
      DispatchQueue.main.async {
        guard self.session === o, !o.isCancelled else { return }
        if focus.isSecureField {
          self.returnToIdle()
          return
        }
        if let m = focus.selectedText, !m.isEmpty {
          self.polish(o, m, focus)
        } else if focus.isKnownTextField != false, focus.before == nil {
          // The app does not report the selection itself (web apps): get it with ⌘C.
          Paster.copySelection { self.polish(o, $0, focus) }
        } else {
          self.polish(o, nil, focus)
        }
      }
    }
  }

  private func polish(_ o: Session, _ selectedText: String?, _ focus: FocusInfo) {
    guard session === o, !o.isCancelled else { return }
    guard let selectedText, selectedText.contains(where: { $0.isLetter }) else {
      returnToIdle()
      showCard(Card(kind: .hint, heading: t("Marker teksten først"), text: t("Marker det du vil pusse, og trykk ⌥ 1."), seconds: 4))
      return
    }
    guard Cleanup.wordCount(selectedText) <= Polish.maxWords else {
      returnToIdle()
      showCard(Card(kind: .hint, heading: t("For mye tekst på én gang"), text: t("Finpuss tar opptil \(Polish.maxWords) ord. Marker en mindre del."), seconds: 5))
      return
    }
    let language = o.settings.language
    Task.detached(priority: .userInitiated) {
      let response = await Polish.execute(selectedText, language: language)
      await MainActor.run {
        let `self` = Dictation.shared
        guard self.session === o, !o.isCancelled else { return }
        guard let response else {
          self.returnToIdle()
          SoundEffects.shared.play(.failure)
          self.showCard(Card(kind: .failure, heading: t("Fikk ikke pusset teksten"), text: t("Språkmodellen svarte ikke. Prøv igjen."), seconds: 5))
          return
        }
        guard response.text != selectedText else {
          self.returnToIdle()
          self.showCard(Card(heading: t("Ingenting å rette"), text: response.rejected > 0 ? t("Forslaget endret på ordene dine og ble forkastet.") : "", seconds: 3))
          return
        }
        let pasted = Paster.paste(response.text, focus: focus)
        self.returnToIdle()
        if pasted {
          self.showCard(Card(heading: t("Finpusset"), text: t("⌘Z angrer."), seconds: 2.4))
        } else {
          self.showCard(Card(heading: t("Fant ikke noe tekstfelt"), text: t("Den pussede teksten er kopiert. Lim den inn med ⌘V."), seconds: 6))
        }
      }
    }
  }

  // MARK: Cancel and undo

  private func cancel(silent: Bool) {
    guard let o = session else { return }
    let previousPhase = phase
    o.markCancelled()
    // The speech model may be at work on the dictation before this one, and that one is to be finished.
    if finishing.isEmpty { SpeechEngine.shared.cancel() }
    tapWait?.cancel()
    tapWait = nil
    slowNotice?.cancel()
    slowNotice = nil
    SystemAudio.restore()
    let handsFree = o.handsFree
    let finishedAudio = o.audio
    returnToIdle()
    if !silent, o.startSoundPlayed || previousPhase == .processing { SoundEffects.shared.play(.cancelled) }

    audioQueue.async { [weak self] in
      guard let self else { return }
      // Right after release, the recording may still be in the recorder: fetch it from there so «Angre» (Undo) works.
      let audio = previousPhase == .processing && !finishedAudio.isEmpty ? finishedAudio : self.recorder.halt()
      guard !silent, audio.count > Self.rate * 8 / 10 else { return }
      DispatchQueue.main.async {
        guard self.phase == .idle || self.phase == .processing else { return }
        self.cancelled = (audio, handsFree)
        self.showCard(Card(heading: t("Diktering avbrutt"), button: t("Angre"), handling: "angre", seconds: 4))
      }
    }
  }

  /// The button in the «Diktering avbrutt» (Dictation cancelled) card: process the recording anyway.
  private func undoCancel() {
    guard let a = cancelled else { return }
    _ = setAside()
    guard phase == .idle else { return }
    cancelled = nil
    processRecording(a.audio)
  }

  /// Runs a finished recording through the whole pipeline and pastes.
  private func processRecording(_ audio: [Float]) {
    let i = Store.settings.value
    let new = Session(settings: i)
    new.after = finishing.last
    session = new
    phase = .processing
    new.processingStart = Date()
    new.highestLevel = 1
    hotkey.setSessionActive(true)
    onChanged?()
    DispatchQueue.global(qos: .userInitiated).async { new.setFocus(Paster.focus()) }
    for bit in Self.splitUp(audio, longest: Stitcher.chunkSeconds) { enqueueChunk(new, audio: bit, to: 0) }
    new.cutIndex = audio.count
    recordingFinished(new, audio)
  }

  /// Splits a long recording into chunks of under half a minute, cut where it is quietest.
  static func splitUp(_ audio: [Float], longest: Int = 28) -> [[Float]] {
    var chunks: [[Float]] = []
    var from = 0
    while audio.count - from > longest * rate {
      let a = from + (longest - 8) * rate
      let cut = a + quietestPoint(Array(audio[a..<(from + longest * rate)]))
      chunks.append(Array(audio[from..<cut]))
      from = cut
    }
    if from < audio.count { chunks.append(Array(audio[from...])) }
    return chunks
  }

  private func returnToIdle() {
    ticker?.invalidate()
    ticker = nil
    // The dictation before this one may still be being written.
    session = finishing.popLast()
    phase = session == nil ? .idle : .processing
    commandMode = false
    hotkey.setSessionActive(session != nil)
    onChanged?()
  }

  // MARK: Cards and buttons

  func showCard(_ k: Card?) { onCard?(k) }

  /// The buttons in the cards.
  func perform(_ handling: String) {
    switch handling {
    case "angre": undoCancel()
    case "laer-ord": WordLearning.accept()
    case "apne-mikrofon": Permissions.reveal(.microphone)
    case "apne-modell": AppModel.shared.selectedTab = "modell"; onOpen?("innstillinger")
    case "apne-innstillinger": onOpen?("innstillinger")
    case "apne": onOpen?("hjem")
    case "oppdater": MainWindow.shared.showUpdate()
    default: _ = Meetings.perform(handling, reveal: onOpen)
    }
  }

  // MARK: Last dictation

  var hasLastText: Bool { !lastText.isEmpty }

  func pasteLastDictation() {
    guard phase == .idle else { return }
    guard !lastText.isEmpty else {
      showCard(Card(kind: .hint, heading: t("Ingen diktering å lime inn ennå"), seconds: 2.5))
      return
    }
    let text = lastText
    let id = lastID
    let addSpace = Store.settings.value.spaceAfter
    DispatchQueue.global(qos: .userInitiated).async {
      let focus = Paster.focus()
      DispatchQueue.main.async {
        guard !AppCore.quitting, self.lastID == id, self.lastText == text else { return }
        let out = Paster.adapt(text, to: focus, spaceAfter: addSpace)
        if focus.isSecureField || !Paster.paste(out, focus: focus) {
          Paster.copy(text)
          self.showCard(Card(heading: t("Fant ikke noe tekstfelt"), text: t("Teksten er kopiert. Lim den inn med ⌘V."), seconds: 5))
        }
      }
    }
  }

  // MARK: History: retry, play back

  private var player: AVAudioPlayer?

  /// Runs a saved recording again with the current settings and updates the row.
  func retry(_ id: String, done: @escaping (HistoryEntry?) -> Void) {
    guard RecordingStore.exists(id) else { done(nil); return }
    let i = Store.settings.value
    Task.detached(priority: .userInitiated) {
      guard let audio = try? SoundFile.read(RecordingStore.path(id)), !audio.isEmpty else {
        await MainActor.run { done(nil) }
        return
      }
      let o = Session(settings: i)
      o.isRetry = true
      let old = Store.history.value.first { $0.id == id }
      let category = AppCategory(rawValue: old?.category ?? "") ?? .other
      o.setCategory(category, ai: old?.category == "ki")
      for bit in Self.splitUp(audio, longest: Stitcher.chunkSeconds) { await Self.processChunk(o, bit) }
      await Self.finishChunks(o)
      let (chunks, raw, failure) = o.result
      // A part that failed would leave a hole. Then the old text is better.
      guard failure == nil else {
        await MainActor.run { done(nil) }
        return
      }
      var config = CleanupConfig(i, category: category)
      config.language = o.language
      if old?.category == "ki" { config.style = .formal }
      let combined = Self.joinChunks(chunks)
      let text = Cleanup.finish(combined, config, hints: await Cleanup.paragraphHints(combined, config))
      await MainActor.run {
        guard !text.isEmpty else { done(nil); return }
        var new: HistoryEntry?
        let saved = Store.history.commit { h in
          guard let n = h.firstIndex(where: { $0.id == id }) else { return }
          h[n].text = text
          h[n].raw = raw.joined(separator: " ")
          h[n].word = Cleanup.wordCount(text)
          new = h[n]
        }
        if saved, self.lastID == id, let new { self.lastText = new.text }
        done(saved ? new : nil)
      }
    }
  }

  /// Plays back a saved recording. Returns false when it no longer exists.
  @discardableResult
  func playRecording(_ id: String) -> Bool {
    player?.stop()
    guard RecordingStore.exists(id), let s = try? AVAudioPlayer(contentsOf: RecordingStore.path(id)) else { return false }
    player = s
    s.play()
    return true
  }

  func stopPlayback() {
    player?.stop()
    player = nil
  }

  // MARK: Microphone test (onboarding and settings)

  private let testRecorder = Recorder()
  private var testTicker: Timer?
  var onTestLevel: ((Float) -> Void)?

  func startMicTest() {
    guard phase == .idle, Permissions.hasMicrophone else { return }
    stopMicTest()
    let uid = Store.settings.value.microphone
    audioQueue.async { [weak self] in
      guard let self else { return }
      let choice = CallMicrophone.forDictation(uid)
      self.testRecorder.avoidWireless = choice.inCall
      do { try self.testRecorder.start(deviceUID: choice.uid) } catch { log("Microphone test: \(error.localizedDescription)") }
    }
    let started = Date()
    testTicker = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.onTestLevel?(self.testRecorder.audioLevel)
      if Date().timeIntervalSince(started) > 90 { self.stopMicTest() }
    }
    if let testTicker { RunLoop.main.add(testTicker, forMode: .common) }
  }

  func stopMicTest() {
    guard testTicker != nil else { return }
    testTicker?.invalidate()
    testTicker = nil
    onTestLevel?(0)
    audioQueue.async { [weak self] in self?.testRecorder.halt() }
  }

  func shutDown() {
    ticker?.invalidate()
    accessWatcher?.invalidate()
    pruneTimer?.invalidate()
    hotkey.halt()
    SystemAudio.restore()
    audioQueue.sync {
      recorder.halt()
      testRecorder.halt()
    }
  }
}

// MARK: - One dictation

/// What belongs to one dictation. The chunks are filled in by the work queue, the rest
/// is owned by the main thread.
final class Session: @unchecked Sendable {
  let id = UUID().uuidString
  let started = Date()
  let settings: Settings
  let dictionary: [DictionaryEntry]

  // Main thread only.
  var handsFree = false
  var handsFreeSince: Date?
  var microphoneReady: Date?
  /// The microphone it was started with.
  var microphoneUID = ""
  var startSoundPlayed = false
  var notified = false
  var cutIndex = 0
  var highestLevel: Float = 0
  var processingStart: Date?
  var audio: [Float] = []
  var chain: Task<Void, Never>?
  /// The last part: until the text has been pasted.
  var writing: Task<Void, Never>?
  /// The dictation that was still being written when this one began. Its text comes first.
  var after: Session?

  private let lock = NSLock()
  private var _command = false
  private var _cancelled = false
  private var _chunks: [String] = []
  private var _raw: [String] = []
  private var _pending = ""
  private var _failure: Error?
  private var _category: AppCategory = .other
  private var _ai = false
  private var _heard: String?

  init(settings: Settings) {
    self.settings = settings
    dictionary = Store.dictionary.value
  }

  var command: Bool {
    get { lock.lock(); defer { lock.unlock() }; return _command }
    set { lock.lock(); _command = newValue; lock.unlock() }
  }
  var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
  func markCancelled() { lock.lock(); _cancelled = true; lock.unlock() }
  func setError(_ e: Error) { lock.lock(); _failure = e; lock.unlock() }
  func setFocus(_ f: FocusInfo) { setCategory(f.category, ai: f.isAI) }
  func setCategory(_ k: AppCategory, ai: Bool) { lock.lock(); _category = k; _ai = ai; lock.unlock() }

  /// The language the speech model recognized, when it was asked to find out for itself.
  func heard(_ language: String?) { lock.lock(); _heard = language; lock.unlock() }
  /// The language the cleanup rules should follow.
  var language: String { lock.lock(); defer { lock.unlock() }; return SpeechLanguage.forRules(settings.language, heard: _heard) }

  func append(raw: String, cleaned: String) {
    lock.lock()
    _raw.append(raw)
    if !cleaned.isEmpty { _chunks.append(cleaned) }
    lock.unlock()
  }

  /// Raw text the next chunk may still change: the last sentences, and the one that is not finished.
  var pending: String {
    get { lock.lock(); defer { lock.unlock() }; return _pending }
    set { lock.lock(); _pending = newValue; lock.unlock() }
  }
  /// The audio of the chunk before (used only by the work queue, one chunk at a time).
  var previousAudio: [Float] = []
  var spokenClosing: String?
  /// An old recording that is transcribed again. It is not stopped by what happens to a new dictation.
  var isRetry = false

  var rawSoFar: String {
    lock.lock()
    defer { lock.unlock() }
    return (_raw + (_pending.isEmpty ? [] : [_pending])).joined(separator: " ")
  }
  var result: ([String], [String], Error?) { lock.lock(); defer { lock.unlock() }; return (_chunks, _raw, _failure) }

  /// The setup for cleaning up one chunk. The tone is applied at the end, once the whole text has been joined.
  func chunkConfig(so far: String) -> CleanupConfig {
    lock.lock()
    let k = _category
    let ai = _ai
    lock.unlock()
    var o = CleanupConfig(settings, category: k)
    o.dictionary = dictionary
    o.language = language
    o.sample = String(far.suffix(1200))
    o.spokenClosing = spokenClosing
    // AI chats and terminals get the text as it was said, only lightly cleaned up.
    if ai, o.level == .smart { o.level = .light }
    return o
  }
}
