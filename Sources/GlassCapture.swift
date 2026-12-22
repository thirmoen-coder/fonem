import AVFoundation
import AppKit
import SwiftUI

@available(macOS 26.0, *)
enum GlassCaptureStage: Equatable {
  case idle, permission, starting, listening, writing, cancelling
  case failure(Problem)

  enum Problem: Equatable {
    case access, model, input(String), transcription(String), interrupted, silence
    var title: String {
      switch self {
      case .access: t("Gi tilgang til mikrofonen")
      case .model: t("Mangler talemodell")
      case .input: t("Fikk ikke startet opptaket")
      case .transcription: t("Kunne ikke lage teksten")
      case .interrupted: t("Behandlingen er avbrutt")
      case .silence: t("Hørte ingen tale")
      }
    }
    var detail: String {
      switch self {
      case .access: t("Tillat Fonem under Personvern og sikkerhet → Mikrofon. Prøv så igjen.")
      case .model: t("Last ned den valgte modellen i Innstillinger og prøv igjen.")
      case .input(let text), .transcription(let text): text
      case .interrupted: t("Du kan gjøre et nytt forsøk med det samme opptaket.")
      case .silence: t("Sjekk at mikrofonen er på. Forkast opptaket for å starte på nytt.")
      }
    }
  }
}

// Poll only the signal subview. A disconnected device can leave the last
// nonzero audioLevel behind. Count samples as well as measuring amplitude.
@available(macOS 26.0, *)
final class GlassInputSignal: ObservableObject {
  @Published private(set) var name = ""
  @Published private(set) var bars = 0
  @Published private(set) var quiet = false
  private var lastSound = 0.0
  private var lastBuffer = 0.0
  private var samples = 0
  private var timer: Timer?

  func update(name: String, count: Int, level: Float, now: Double) {
    if self.name != name { self.name = name }
    if count != samples {
      lastBuffer = now
      samples = count
    }
    let live = now - lastBuffer < 0.35 && count > 0
    let value = live && level > 0.025 ? min(5, Int(level * 6) + 1) : 0
    if value > 0 { lastSound = now }
    if bars != value { bars = value }
    let warn = now - lastSound >= 3
    if quiet != warn { quiet = warn }
  }
  func start(_ recorder: Recorder, state: GlassState) {
    stop()
    lastSound = ProcessInfo.processInfo.systemUptime
    let poll = Timer(timeInterval: 0.09, repeats: true) { [weak self, weak state] timer in
      guard let self, let state, state.recording else {
        timer.invalidate()
        return
      }
      if Permissions.isScreenLocked || recorder.total >= 20 * 60 * SpeechEngine.rate {
        state.stopAndTranscribe(.shared, includeTail: false)
        return
      }
      let previous = self.name
      let silent = self.quiet
      let label = recorder.microphoneName
      self.update(
        name: label.isEmpty ? t("Systemmikrofon") : label,
        count: recorder.total, level: recorder.audioLevel,
        now: ProcessInfo.processInfo.systemUptime)
      if self.name != previous { state.announce(t("Lytter med \(self.name)")) }
      if self.quiet && !silent { state.announce(t("Ingen lyd. Sjekk mikrofonen.")) }
    }
    timer = poll
    RunLoop.main.add(poll, forMode: .common)
    poll.fire()
  }
  func stop() {
    timer?.invalidate()
    timer = nil
    samples = 0
    lastBuffer = 0
    bars = 0
    name = ""
    quiet = false
  }
}

@available(macOS 26.0, *)
extension GlassState {
  func record(_ m: AppModel) {
    if recording {
      stopAndTranscribe(m)
      return
    }
    guard !busy, editing == nil, !AppCore.quitting, !Permissions.isScreenLocked,
      !Dictation.shared.hasWork, m.busy == nil else { return }
    player.stop()
    guard m.modelReady else { fail(.model); return }
    m.stopMicTest()
    window?.makeFirstResponder(nil)
    stage = .permission
    let request = UUID()
    permissionRequest = request
    AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
      DispatchQueue.main.async {
        self?.permissionResult(allowed, request: request, model: m)
      }
    }
  }

  func permissionResult(_ allowed: Bool, request: UUID, model: AppModel) {
    guard stage == .permission, permissionRequest == request else { return }
    permissionRequest = nil
    if allowed { prepare() } else { fail(.access) }
  }

  private func fail(_ reason: GlassCaptureStage.Problem) {
    stage = .failure(reason)
    announce(reason.title + ". " + reason.detail)
  }

  private func prepare() {
    guard stage == .idle || stage == .permission else { return }
    guard !AppCore.quitting, !Permissions.isScreenLocked, !Dictation.shared.hasWork else {
      discard()
      return
    }
    stage = .starting
    player.stop()
    recorder = Recorder()
    let device = recorder
    let settings = Store.settings.value
    captureSettings = settings
    work = Task.detached(priority: .userInitiated) { [self] in
      do {
        guard let model = ModelCatalog.find(settings.model), ModelCatalog.isInstalled(model) else {
          throw EngineError.modelMissing(settings.model)
        }
        try Task.checkCancellation()
        let choice = CallMicrophone.forDictation(settings.microphone)
        device.avoidWireless = choice.inCall
        try device.start(deviceUID: choice.uid)
        try Task.checkCancellation()
        let started = await MainActor.run {
          guard self.stage == .starting else { return false }
          self.work = nil
          self.stage = .listening
          if settings.sounds { SoundEffects.shared.play(.start) }
          if settings.muteMedia { SystemAudio.mute() }
          self.input.start(device, state: self)
          return true
        }
        if started { return }
      } catch {
        device.halt()
        _ = device.drain()

        await MainActor.run {
          self.work = nil
          if self.stage == .cancelling {
            self.discarded()
          } else {
            self.fail(error is EngineError ? .model : .input(error.localizedDescription))
          }
        }
        return
      }
      // A discard arrived between start() and the main-thread handoff.
      device.halt()
      _ = device.drain()

      await MainActor.run { self.discarded() }
    }
  }

  func stopAndTranscribe(_ m: AppModel, includeTail: Bool = true) {
    guard recording else { return }
    input.stop()
    endInput(discarded: false)
    stage = .writing
    let device = recorder
    work = Task.detached(priority: .userInitiated) { [self] in
      if includeTail { try? await Task.sleep(for: .seconds(device.tail)) }
      device.halt()
      let samples = device.drain()

      await MainActor.run {
        if self.stage == .cancelling {
          if self.keepForRetry && !samples.isEmpty { self.retainedAudio = samples }
          self.discarded()
          return
        }
        self.process(samples, m)
      }
    }
  }

  private func endInput(discarded: Bool) {
    if captureSettings?.muteMedia == true { SystemAudio.restore() }
    if captureSettings?.sounds == true { SoundEffects.shared.play(discarded ? .cancelled : .halt) }
  }

  // Use exactly the production chunk pipeline, including multilingual support,
  // overlap and language-specific cleanup. No focus lookup, paste or Enter here.
  func process(_ samples: [Float], _ m: AppModel) {
    retainedAudio = samples.isEmpty ? nil : samples
    stage = .writing
    let settings = captureSettings ?? Store.settings.value
    let session = Session(settings: settings)
    session.isRetry = true // Independent of cancellation of a global dictation.
    decoding = session
    work = Task.detached(priority: .userInitiated) { [self] in
      do {
        try Task.checkCancellation()
        for part in Dictation.splitUp(samples, longest: Stitcher.chunkSeconds) {
          try Task.checkCancellation()
          await Dictation.processChunk(session, part)
          if let error = session.result.2 { throw error }
        }
        try Task.checkCancellation()
        await Dictation.finishChunks(session)
        let (pieces, original, _) = session.result
        let combined = Dictation.joinChunks(pieces)
        let config = session.chunkConfig(so: combined)
        let hints = await Cleanup.paragraphHints(combined, config)
        try Task.checkCancellation()
        let final = Cleanup.finish(combined, config, hints: hints)
        await MainActor.run {
          self.decoding = nil
          self.work = nil
          guard self.stage == .writing else { self.discarded(); return }
          guard !final.isEmpty else { self.fail(.silence); return }
          let row = HistoryEntry(
            text: final, raw: original.joined(separator: " "), app: App.name,
            seconds: Double(samples.count) / Double(SpeechEngine.rate), word: Cleanup.wordCount(final),
            processingMs: Int(Date().timeIntervalSince(session.started) * 1000),
            category: AppCategory.other.rawValue)
          self.retainedAudio = nil
          self.stage = .idle
          self.add(row, to: m, samples: samples)
        }
      } catch {
        await MainActor.run {
          self.decoding = nil
          self.work = nil
          if self.stage == .cancelling {
            self.discarded()
          } else if case EngineError.modelMissing = error {
            self.fail(.model)
          } else {
            self.fail(.transcription(error.localizedDescription))
          }
        }
      }
    }
  }

  func retry(_ m: AppModel) {
    guard case .failure = stage, !AppCore.quitting, !Dictation.shared.hasWork else { return }
    if let audio = retainedAudio {
      // A new selection can fix a failed decode. Never widen the privacy choice.
      var settings = Store.settings.value
      settings.saveHistory = settings.saveHistory && (captureSettings?.saveHistory ?? true)
      settings.saveAudio = settings.saveAudio && (captureSettings?.saveAudio ?? true)
      captureSettings = settings
      process(audio, m)
    } else {
      stage = .idle
      captureSettings = nil
      record(m)
    }
  }

  // Do not let a pending permission callback, decoder or startup own a later
  // session. Wait for it to release the device and buffers before accepting work.
  func cancelOperation() {
    // A second click on Stop, just as the central action changes, must not
    // destroy a finished recording. Only an explicit discard releases it.
    if transcribing { keepForRetry = true }
    discard()
  }

  func discard() {
    guard busy, stage != .cancelling else { return }
    let previous = stage
    stage = .cancelling
    input.stop()
    permissionRequest = nil
    if !keepForRetry { retainedAudio = nil }
    if previous == .listening {
      endInput(discarded: true)
      let device = recorder
      work = Task.detached { [self] in
        device.halt()
        _ = device.drain()

        await MainActor.run { self.discarded() }
      }
    } else if let work {
      work.cancel()
      decoding?.markCancelled()
    } else {
      discarded()
    }
  }

  private func discarded() {
    work = nil
    let recoverable = keepForRetry && retainedAudio != nil
    keepForRetry = false
    if recoverable {
      fail(.interrupted)
      return
    }
    retainedAudio = nil
    stage = .idle
    announce(t("Avbrutt"))
    captureSettings = nil
  }
}
