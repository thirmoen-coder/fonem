import Foundation
import whisper
import os

enum DictationPerformance {
  static let logger = Logger(subsystem: "app.fonem", category: "latency")

  // Query at use time, including when the Mac was already under pressure at launch.
  static var underPressure: Bool {
    var level: Int32 = 0
    var size = MemoryLayout.size(ofValue: level)
    return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 && level >= 2
  }

  static func shouldSuggestParagraphs(pressure: Bool, elapsed: TimeInterval) -> Bool {
    !pressure && elapsed < 3
  }
}

// ============================================================
//  The speech engine: whisper.cpp with Metal, the model is kept in memory.
//  All calls run on one dedicated queue — the context cannot handle two threads.
// ============================================================

struct ModelInfo: Codable, Equatable {
  var id: String
  var name: String
  var details: String
  var fileName: String
  var address: String
  var megabyte: Int
  var norwegian: Bool       // trained on Norwegian speech (the National Library of Norway)
  var recommended: Bool

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case id = "id", name = "navn", details = "beskrivelse", fileName = "filnavn", address = "adresse", megabyte = "megabyte", norwegian = "norsk", recommended = "anbefalt" }
}

enum ModelCatalog {
  static let all: [ModelInfo] = [
    ModelInfo(
      id: "nb-large-q5", name: "NB-Whisper Large",  // lang: ok
      details: t("Nasjonalbibliotekets norske modell. Best balanse mellom presisjon og fart."),
      fileName: "nb-whisper-large-q5_0.bin",
      address: "https://huggingface.co/NbAiLab/nb-whisper-large/resolve/8c6249fdeeb4dcd05e5735a4c39640607eb6e4ac/ggml-model-q5_0.bin",
      megabyte: 1081, norwegian: true, recommended: true),
    ModelInfo(
      id: "nb-large", name: "NB-Whisper Large (full)",  // lang: ok
      details: t("Samme modell uten komprimering. Marginalt mer presis, bruker tre ganger så mye minne."),
      fileName: "nb-whisper-large.bin",
      address: "https://huggingface.co/NbAiLab/nb-whisper-large/resolve/8c6249fdeeb4dcd05e5735a4c39640607eb6e4ac/ggml-model.bin",
      megabyte: 3095, norwegian: true, recommended: false),
    ModelInfo(
      id: "nb-medium-q5", name: "NB-Whisper Medium",  // lang: ok
      details: t("Mindre norsk modell. Raskest, litt flere feil på vanskelige ord."),
      fileName: "nb-whisper-medium-q5_0.bin",
      address: "https://huggingface.co/NbAiLab/nb-whisper-medium/resolve/0ed074d5985bd56ca4140159a9dbffbc3fb5117e/ggml-model-q5_0.bin",
      megabyte: 539, norwegian: true, recommended: false),
    ModelInfo(
      id: "da-edda-q5", name: "Edda v0.2",  // lang: ok
      details: t("Trent på dansk tale av Danish Foundation Models. For dansk diktering og møter."),
      fileName: "edda-v0.2-q5_0.bin",
      address: "https://huggingface.co/ladll/edda-v0.2-ggml/resolve/2c4aaee895dcd155adc9adcab9ed07be5b1eed8a/ggml-edda-v0.2-q5_0.bin",
      megabyte: 574, norwegian: false, recommended: false),
    ModelInfo(
      id: "sv-kb-q5", name: "KB-Whisper Large",  // lang: ok
      details: t("Svensk talemodell fra Kungliga biblioteket i Sverige. For svensk diktering og møter."),
      fileName: "kb-whisper-large-q5_0.bin",
      address: "https://huggingface.co/KBLab/kb-whisper-large/resolve/d5d5984b4d8f7c4847a8ea203f1976285fb28300/ggml-model-q5_0.bin",
      megabyte: 1081, norwegian: false, recommended: false),
    ModelInfo(
      id: "turbo-q5", name: "Whisper Large v3 Turbo",  // lang: ok
      details: t("OpenAIs flerspråklige modell. Velg denne for engelsk og andre språk."),
      fileName: "whisper-large-v3-turbo-q5_0.bin",
      address: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin",
      megabyte: 574, norwegian: false, recommended: false),
    ModelInfo(
      id: "large-v3-q5", name: "Whisper Large v3 Q5",  // lang: ok
      details: t("Valgfri flerspråklig modell. Kan gi færre feil i noen språk, men bruker mer plass og regnekraft enn Turbo."),
      fileName: "whisper-large-v3-q5_0.bin",
      address: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-q5_0.bin",
      megabyte: 1081, norwegian: false, recommended: false),
  ]

  static func find(_ id: String) -> ModelInfo? { all.first { $0.id == id } }
  static func path(_ m: ModelInfo) -> URL { Paths.models.appendingPathComponent(m.fileName) }
  static func isInstalled(_ m: ModelInfo) -> Bool {
    ModelIntegrity.accepts(path(m), for: m, verify: false)
  }

  /// Called on a background queue before installation or first use.
  static func usableFile(_ url: URL, for m: ModelInfo) -> Bool {
    ModelIntegrity.accepts(url, for: m, verify: true, cacheResult: url.standardizedFileURL == path(m).standardizedFileURL)
  }
  static var installedModels: [ModelInfo] { all.filter(isInstalled) }
}

/// One word as the model wrote it, with how sure it was (0–1, the weakest token in the word).
struct EngineWord: Equatable {
  var text: String
  var p: Float
}

struct Transcription {
  var text: String
  var hasSpeech: Bool
  /// Nobody said anything. (When somebody did, but the model wrote nothing, `hasSpeech` is false and this is too.)
  var isSilent = false
  var audioSeconds: Double
  var elapsedSeconds: Double
  var word: [EngineWord] = []
  /// The language the model recognized, when the choice was “auto”.
  var language: String? = nil
  /// Decoder actually used, including local language-specific passes in Auto.
  var decoder: String? = nil
  /// A standalone closing phrase backed by speech detection, not just text matching.
  var spokenClosing: String? = nil
  /// The previous audio was excluded because a different language was detected.
  var skippedLead = false
  /// What the main model wrote before the multilingual one had its say (nil when it was not used).
  var norwegianText: String? = nil
  /// What the multilingual model heard in the same audio.
  var supportText: String? = nil
  var supportWords: [EngineWord] = []
}

enum EngineError: Error, LocalizedError {
  case modelMissing(String)
  case invalidModel(String)
  case loadFailed(String)
  case transcriptionFailed(Int32)

  var errorDescription: String? {
    switch self {
    case .modelMissing(let n): return t("Talemodellen «\(n)» er ikke lastet ned.")
    case .invalidModel(let n): return t("Kontrollen av «\(n)» feilet. Last ned modellen på nytt.")
    case .loadFailed(let n): return t("Kunne ikke laste talemodellen «\(n)».")
    case .transcriptionFailed(let k): return t("Transkriberingen feilet (kode \(k)).")
    }
  }
}

final class SpeechEngine: @unchecked Sendable {
  static let shared = SpeechEngine()

  private let ko = DispatchQueue(label: "app.fonem.motor", qos: .userInitiated)
  private var ctx: OpaquePointer?
  private var vad: OpaquePointer?
  private var loadedModel: String?
  /// The multilingual model that listens alongside the Norwegian one (see LanguageBlend).
  private var supportCtx: OpaquePointer?
  private var loadedSupport: String?
  private var lastUsed = Date()
  private let cancelFlag: UnsafeMutablePointer<Bool>
  private var releaseTimer: DispatchSourceTimer?

  /// 16,000 samples per second, mono.
  static let rate = 16_000

  private init() {
    cancelFlag = .allocate(capacity: 1)
    cancelFlag.initialize(to: false)
    // The engine is chatty on stderr. Let only errors through.
    whisper_log_set({ level, text, _ in
      guard level == GGML_LOG_LEVEL_ERROR, let text else { return }
      // The framework always looks for a Core ML version first. There is none, and that is intended.
      if strstr(text, "Core ML") != nil { return }  // lang: ok
      FileHandle.standardError.write(Data(bytes: text, count: strlen(text)))
    }, nil)
  }

  // Read from the main thread without waiting for the queue (it can be busy for several seconds).
  private let statusLock = NSLock()
  private var loadedNow: String?
  var loadedID: String? { statusLock.lock(); defer { statusLock.unlock() }; return loadedNow }
  var isLoaded: Bool { loadedID != nil }
  private func setStatus(_ id: String?) { statusLock.lock(); loadedNow = id; statusLock.unlock() }

  /// Like `transcribe`, but without blocking the calling thread.
  func transcribeAsync(_ audio: [Float], model: String, language: String, prompt: String, beams: Int = 5, support: String? = nil, lead: Int = 0, previousLanguage: String? = nil, canCancel: Bool = true, complete: Bool = false) async throws -> Transcription {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        do { continuation.resume(returning: try self.transcribe(audio, model: model, language: language, prompt: prompt, beams: beams, support: support, lead: lead, previousLanguage: previousLanguage, canCancel: canCancel, complete: complete)) }
        catch { continuation.resume(throwing: error) }
      }
    }
  }

  /// Loads the model in the background (does nothing if it is already loaded).
  func warmUp(_ id: String, support: String? = nil, done: (@Sendable (Error?) -> Void)? = nil) {
    ko.async {
      do {
        try self.ensureLoaded(id)
        // ask() still loads the witness when required for omissions or English words.
        if !DictationPerformance.underPressure { self.ensureSupport(support) }
        done?(nil)
      } catch { done?(error) }
    }
  }

  func releaseAfter() {
    ko.async { self.releaseOnQueue() }
  }

  /// Releases only the multilingual model (the user has turned off English words).
  func releaseSupport() {
    ko.async {
      if let s = self.supportCtx { whisper_free(s) }
      self.supportCtx = nil
      self.loadedSupport = nil
    }
  }

  /// Frees everything before the app quits. Without this, the Metal layer halts
  /// the shutdown with an error about resources still in use.
  func shutDown() {
    ko.sync {
      releaseTimer?.cancel()
      releaseTimer = nil
      releaseOnQueue()
      if let v = vad { whisper_vad_free(v) }
      vad = nil
    }
  }

  /// Releases the model from memory after a while without use.
  func setUnloadDelay(afterMinutes min: Int) {
    ko.async { [self] in
      self.releaseTimer?.cancel()
      self.releaseTimer = nil
      guard min > 0 else { return }
      let t = DispatchSource.makeTimerSource(queue: self.ko)
      t.schedule(deadline: .now() + 60, repeating: 60)
      t.setEventHandler { [weak self] in
        guard let self, self.ctx != nil || self.supportCtx != nil else { return }
        if Date().timeIntervalSince(self.lastUsed) > Double(min) * 60 {
          log("Releasing the speech model after \(min) min without use")
          self.releaseOnQueue()
        }
      }
      t.resume()
      self.releaseTimer = t
    }
  }

  /// Asks a running transcription to stop.
  /// A meeting, or an old recording that is run again, is left alone.
  func cancel() {
    statusLock.lock()
    defer { statusLock.unlock() }
    if mayCancel { cancelFlag.pointee = true }
  }
  private var mayCancel = false

  /// Transcribes audio (16 kHz mono). Blocks until it is done.
  /// With `support`, a multilingual model listens to the same audio, and English words
  /// the Norwegian model got wrong are taken from it (see LanguageBlend).
  /// With `complete`, words the model skipped are found and put back in (see Omissions).
  func transcribe(
    _ audio: [Float], model: String, language: String, prompt: String, beams: Int = 5, support: String? = nil, lead: Int = 0, previousLanguage: String? = nil, canCancel: Bool = true, complete: Bool = false
  ) throws -> Transcription {
    try ko.sync {
      let start = Date()
      let language = SpeechLanguage.normalized(language)
      let model = SpeechLanguage.compatibleModel(model, for: language)
      try ensureLoaded(model)
      lastUsed = Date()
      statusLock.lock()
      cancelFlag.pointee = false
      mayCancel = canCancel
      statusLock.unlock()
      defer { statusLock.lock(); mayCancel = false; statusLock.unlock() }
      let audioSec = Double(audio.count) / Double(Self.rate)
      func isBlank(silent: Bool = false) -> Transcription {
        Transcription(text: "", hasSpeech: false, isSilent: silent, audioSeconds: audioSec, elapsedSeconds: Date().timeIntervalSince(start))
      }

      // Language detection must hear only new speech. The overlap may be longer
      // than the new utterance. Reusing its language can translate either side.
      guard let main = ctx else { return isBlank() }
      var c = main
      var detected: String?
      var confidence: Float = 0
      var independent: [Float]?
      if lead > 0 {
        guard lead < audio.count, let fresh = speechOnly(Array(audio[lead...])) else { return isBlank(silent: true) }
        if language == SpeechLanguage.auto {
          detected = detectLanguage(main, fresh, confidence: &confidence)
          // Keep an established language on an ambiguous short tail. A clear
          // switch still excludes the overlap, even on a short utterance.
          if fresh.count < Self.rate * 2, confidence < 0.70,
            let previousLanguage, SpeechLanguage.codes.contains(previousLanguage) {
            detected = previousLanguage
          }
          if detected == nil || detected != previousLanguage { independent = fresh }
          if cancelFlag.pointee { return isBlank() }
        }
      }
      guard let speech = independent ?? speechOnly(audio) else { return isBlank(silent: true) }
      // Detect on the multilingual model, never on a fine-tune. Only use a
      // specialist if already downloaded. Keep the main model loaded across
      // language changes and use the one auxiliary slot for the decoder.
      if language == SpeechLanguage.auto {
        if lead == 0, SpeechLanguage.specialists.values.contains(where: {
          ModelCatalog.find($0).map(ModelCatalog.isInstalled) ?? false
        }) {
          detected = detectLanguage(main, speech, confidence: &confidence)
        }
        if cancelFlag.pointee { return isBlank() }
        if confidence >= 0.70, let heard = detected, let id = SpeechLanguage.specialists[heard],
          let dedicated = ensureSupport(id) { c = dedicated }
      }
      let decodeLanguage = detected ?? language

      // 2) The model wants at least one second.
      var input = speech
      let minimum = Int(Double(Self.rate) * 1.2)
      if input.count < minimum { input.append(contentsOf: [Float](repeating: 0, count: minimum - input.count)) }

      // 3) Run.
      func decode() throws -> Decode? {
        try listen(c, input, language: decodeLanguage, prompt: prompt, beams: beams)
      }
      var decoded: Decode?
      if c != main {
        decoded = try? decode()
        if cancelFlag.pointee { return isBlank() }
        if decoded?.text.isEmpty != false { c = main }
      }
      if c == main { decoded = try decode() }
      guard var primary = decoded else { return isBlank() }
      let closing: String? = {
        // A subtitle-like phrase alone is ambiguous. Require actual VAD, a single
        // confident decode and no overlapping audio. Keep credit filtering intact.
        guard lead == 0, vad != nil, !SpeechLanguage.isNorwegian(primary.language ?? decodeLanguage),
          whisper_full_n_segments(c) == 1, whisper_full_get_segment_no_speech_prob(c, 0) < 0.1,
          !primary.word.isEmpty, primary.word.allSatisfy({ $0.p >= 0.2 }),
          Cleanup.isClosing(primary.text) else { return nil }
        return primary.text
      }()

      // 4) Second opinion: a multilingual model listens to the same audio. It knows the English words (see LanguageBlend),
      //    and it hears what the Norwegian model skips (see Omissions). If it fails, the Norwegian text stays as it is.
      let second = SpeechLanguage.isNorwegian(language) && support != model ? support : nil
      var witness: Decode?
      func ask() -> Decode? {
        if witness == nil, let second, let s = ensureSupport(second) { witness = try? listen(s, input, language: language, prompt: prompt, beams: beams) }
        return cancelFlag.pointee ? nil : witness
      }
      // A short dictation is hardly ever missing anything, and should not have to wait for the answer.
      let seconds = Double(speech.count) / Double(Self.rate)
      let mayLack = seconds > 8 || Double(primary.word.count) < seconds * 1.2
      if complete, mayLack, let w = ask(), let all = Omissions.fill(primary.word, w.word) {
        log("Put in \(all.count - primary.word.count) words the main model skipped")
        primary = Decode(text: all.map(\.text).joined(separator: " "), word: all, language: primary.language)
      }
      // The model wrote (almost) nothing, and there is no one else to ask: let it hear the audio in pieces.
      if complete, primary.word.count < 3, speech.count > Self.rate * 4, !cancelFlag.pointee {
        let (a, b) = divide(input, speech.count * 2 / 5, speech.count * 3 / 5)
        if let x = try? listen(c, a, language: decodeLanguage, prompt: prompt, beams: beams), let y = try? listen(c, b, language: decodeLanguage, prompt: "", beams: beams),
          Omissions.isTrustworthy(x.word + y.word)
        {
          primary = Decode.join(x, y)
        }
      }
      var out = Transcription(text: primary.text, hasSpeech: !primary.text.isEmpty, audioSeconds: audioSec, elapsedSeconds: 0, word: primary.word,
        language: detected ?? primary.language, decoder: c == main ? model : loadedSupport, spokenClosing: primary.text == closing ? closing : nil, skippedLead: independent != nil)
      if out.hasSpeech, second != nil, LanguageBlend.alwaysQuery || LanguageBlend.mayNeedHelp(primary.word), let w = ask() {
        out.norwegianText = primary.text
        out.supportText = w.text
        out.supportWords = w.word
        let isInterleaved = LanguageBlend.merge(norwegian: primary.word, support: w.word)
        if isInterleaved.swapped > 0 { out.text = isInterleaved.text }
      }
      if cancelFlag.pointee { return isBlank() }
      lastUsed = Date()
      out.elapsedSeconds = Date().timeIntervalSince(start)
      return out
    }
  }

  // MARK: Internal (called only on the queue)

  /// The model writes at most about 220 tokens at a time. In most languages that is far more than anyone can say in half a minute,
  /// but Bengali or Burmese can need several tokens for one letter, and then the rest would be lost. Those are heard in short pieces.
  private static let manyTokens: Set<String> = [
    "am", "as", "bn", "bo", "gu", "hy", "ka", "km", "kn", "lo", "ml", "mr", "my", "ne", "pa", "sa", "sd", "si", "te",
  ]
  private static let tokenLimit = 215
  /// These reach the limit in a long chunk. Dividing them at once saves a pass that would be thrown away.
  private static let severalTokens: Set<String> = ["hi", "ta", "th", "ur"]

  /// Divides the audio where it is quietest between two points.
  private func divide(_ audio: [Float], _ from: Int, _ to: Int) -> ([Float], [Float]) {
    let cut = from + Dictation.quietestPoint(Array(audio[from..<to]))
    return (Array(audio[..<cut]), Array(audio[cut...]))
  }

  /// Same detector as whisper_full(auto), run before deciding whether to keep
  /// the overlap. Pass the result explicitly to avoid a second language probe.
  private func detectLanguage(_ c: OpaquePointer, _ samples: [Float], confidence: inout Float) -> String? {
    let threads = Self.threads
    let status = samples.withUnsafeBufferPointer { buf in
      whisper_pcm_to_mel(c, buf.baseAddress, Int32(buf.count), threads)
    }
    guard status == 0, !cancelFlag.pointee else { return nil }
    var probabilities = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
    let id = whisper_lang_auto_detect(c, 0, threads, &probabilities)
    guard probabilities.indices.contains(Int(id)), let name = whisper_lang_str(id) else { return nil }
    confidence = probabilities[Int(id)]
    return String(cString: name)
  }

  private static let threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2)))

  /// whisper_full_lang_id refers only to the *last* pass. Never let a short final
  /// fragment choose a rewrite language for a whole mixed-language recording.
  private struct Decode {
    let text: String
    let word: [EngineWord]
    let language: String?
    static func join(_ a: Decode, _ b: Decode) -> Decode {
      let heard: String?
      if a.text.isEmpty { heard = b.language }
      else if b.text.isEmpty || a.language == b.language { heard = a.language }
      else { heard = nil }
      return Decode(text: Dictation.joinChunks([a.text, b.text]), word: a.word + b.word, language: heard)
    }
  }

  /// Listens to the audio, in pieces when it is more than the model can write down in one go. nil = cancelled midway.
  private func usesSpecialist(_ c: OpaquePointer, _ code: String) -> Bool {
    guard let specialist = SpeechLanguage.specialists[code] else { return false }
    return (c == ctx && loadedModel == specialist) || (c == supportCtx && loadedSupport == specialist)
  }

  private func listen(
    _ c: OpaquePointer, _ input: [Float], language: String, prompt: String, beams: Int
  ) throws -> Decode? {
    let short = Self.rate * 3
    func divide(_ from: Int, _ to: Int) -> ([Float], [Float]) { self.divide(input, from, to) }
    func both(_ a: [Float], _ b: [Float]) throws -> Decode? {
      // The model wants at least one second.
      let b = b.count < Self.rate * 6 / 5 ? b + [Float](repeating: 0, count: Self.rate * 6 / 5 - b.count) : b
      guard let first = try listen(c, a, language: language, prompt: prompt, beams: beams),
        let second = try listen(c, b, language: language, prompt: prompt, beams: beams)
      else { return nil }
      return Decode.join(first, second)
    }
    // Single-segment decoders must never drop text beyond the context window.
    if usesSpecialist(c, language), input.count > Self.rate * 27 {
      let (a, b) = divide(input.count * 2 / 5, input.count * 3 / 5)
      return try both(a, b)
    }
    if Self.manyTokens.contains(language), input.count > Self.rate * 5 {
      let (a, b) = divide(Self.rate * 5 / 2, Self.rate * 5)
      return try both(a, b)
    }
    if Self.severalTokens.contains(language), input.count > Self.rate * 15 {
      let (a, b) = divide(input.count * 2 / 5, input.count * 3 / 5)
      return try both(a, b)
    }
    guard let r = try execute(c, input, language: language, prompt: prompt, beams: beams) else { return nil }
    if r.tokens >= Self.tokenLimit, input.count > short * 2 {
      let (a, b) = divide(input.count * 2 / 5, input.count * 3 / 5)
      return try both(a, b)
    }
    let heard = language == SpeechLanguage.auto ? whisper_lang_str(whisper_full_lang_id(c)).map { String(cString: $0) } : nil
    return Decode(text: r.text, word: r.word, language: heard)
  }

  /// For tests: what one pass did. Only numbers: where each piece of text was heard, and whether it was thrown away.
  struct Pass {
    var seconds: Double
    var parts: [(from: Double, to: Double, noSpeech: Float, kept: Bool, words: Int)]
  }
  var onPass: ((Pass) -> Void)?

  /// One pass of the audio through one model. nil = cancelled midway.
  private func execute(
    _ c: OpaquePointer, _ input: [Float], language: String, prompt: String, beams: Int
  ) throws -> (text: String, word: [EngineWord], tokens: Int)? {
    var p = whisper_full_default_params(beams > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
    p.n_threads = Self.threads
    p.beam_search.beam_size = Int32(max(1, beams))
    p.greedy.best_of = 1
    p.print_special = false
    p.print_progress = false
    p.print_realtime = false
    p.print_timestamps = false
    p.translate = false
    p.no_context = true
    // These fine-tunes expect the no-timestamps task. Timestamp decoding can
    // stall, emit a spurious prefix, or discard short Danish utterances.
    let single = usesSpecialist(c, language)
    p.no_timestamps = single
    p.single_segment = single
    p.suppress_blank = true
    p.suppress_nst = true
    p.temperature = 0
    p.temperature_inc = 0.2
    p.detect_language = false
    p.vad = false
    p.abort_callback = { data in
      guard let data else { return false }
      return data.assumingMemoryBound(to: Bool.self).pointee
    }
    p.abort_callback_user_data = UnsafeMutableRawPointer(cancelFlag)

    let result: Int32 = language.withCString { cLanguage in
      prompt.withCString { cPrompt in
        p.language = cLanguage
        p.initial_prompt = prompt.isEmpty ? nil : cPrompt
        return input.withUnsafeBufferPointer { buf in
          whisper_full(c, p, buf.baseAddress, Int32(buf.count))
        }
      }
    }
    if cancelFlag.pointee { return nil }
    guard result == 0 else { throw EngineError.transcriptionFailed(result) }

    var chunks: [String] = []
    // The words are built from raw bytes: one character (æ, ø, å) can be split across two tokens.
    var word: [EngineWord] = []
    var pendingBytes: [UInt8] = []
    var weakest: Float = 1
    func shutDown() {
      if !pendingBytes.isEmpty { word.append(EngineWord(text: String(decoding: pendingBytes, as: UTF8.self), p: weakest)) }
      pendingBytes = []
      weakest = 1
    }
    let end = whisper_token_eot(c)
    let n = whisper_full_n_segments(c)
    let tokens = (0..<n).reduce(0) { $0 + Int(whisper_full_n_tokens(c, $1)) }
    if let onPass {
      onPass(Pass(seconds: Double(input.count) / Double(Self.rate), parts: (0..<n).map { i in
        let noSpeech = whisper_full_get_segment_no_speech_prob(c, i)
        return (Double(whisper_full_get_segment_t0(c, i)) / 100, Double(whisper_full_get_segment_t1(c, i)) / 100, noSpeech, !(noSpeech > 0.85 && n > 1),
          whisper_full_get_segment_text(c, i).map { Cleanup.wordCount(String(cString: $0)) } ?? 0)
      }))
    }
    for i in 0..<n {
      guard let text = whisper_full_get_segment_text(c, i) else { continue }
      // A segment the model itself thinks is silence is almost always made up.
      if whisper_full_get_segment_no_speech_prob(c, i) > 0.85 && n > 1 { continue }
      chunks.append(String(cString: text))
      for j in 0..<whisper_full_n_tokens(c, i) {
        guard whisper_full_get_token_id(c, i, j) < end, let t = whisper_full_get_token_text(c, i, j) else { continue }
        let tokenProb = whisper_full_get_token_p(c, i, j)
        var k = 0
        while t[k] != 0 {
          let b = UInt8(bitPattern: t[k])
          if b == 0x20 || b == 0x0A || b == 0x09 {
            shutDown()
          } else {
            pendingBytes.append(b)
            weakest = min(weakest, tokenProb)
          }
          k += 1
        }
      }
    }
    shutDown()
    // Half a character: the model stopped in the middle of it.
    let text = chunks.joined().replacingOccurrences(of: "\u{FFFD}", with: "")
    return (text.trimmingCharacters(in: .whitespacesAndNewlines), word, tokens)
  }

  /// Loads the multilingual model alongside the main model. If it is missing, everything works as before.
  @discardableResult
  private func ensureSupport(_ id: String?) -> OpaquePointer? {
    guard let id, id != loadedModel else { return nil }
    if let s = supportCtx, loadedSupport == id { return s }
    guard let m = ModelCatalog.find(id), ModelCatalog.usableFile(ModelCatalog.path(m), for: m) else { return nil }
    if let s = supportCtx { whisper_free(s) }
    supportCtx = nil
    loadedSupport = nil
    var cp = whisper_context_default_params()
    cp.use_gpu = true
    cp.flash_attn = true
    let t0 = Date()
    guard let new = whisper_init_from_file_with_params(ModelCatalog.path(m).path, cp) else {
      log("Could not load the support model \(m.name)")
      return nil
    }
    supportCtx = new
    loadedSupport = id
    log(String(format: "Loaded %@ (auxiliary) in %.2f s", m.name, Date().timeIntervalSince(t0)))
    return new
  }

  private func ensureLoaded(_ id: String) throws {
    if ctx != nil, loadedModel == id { lastUsed = Date(); return }
    guard let m = ModelCatalog.find(id) else { throw EngineError.modelMissing(id) }
    guard ModelCatalog.isInstalled(m) else { throw EngineError.modelMissing(m.name) }
    guard ModelCatalog.usableFile(ModelCatalog.path(m), for: m) else { throw EngineError.invalidModel(m.name) }
    releaseOnQueue()
    var cp = whisper_context_default_params()
    cp.use_gpu = true
    cp.flash_attn = true
    let t0 = Date()
    guard let new = whisper_init_from_file_with_params(ModelCatalog.path(m).path, cp) else {
      throw EngineError.loadFailed(m.name)
    }
    ctx = new
    loadedModel = id
    setStatus(id)
    lastUsed = Date()
    log(String(format: "Loaded %@ in %.2f s", m.name, Date().timeIntervalSince(t0)))
  }

  private func releaseOnQueue() {
    if let c = ctx { whisper_free(c) }
    ctx = nil
    loadedModel = nil
    if let s = supportCtx { whisper_free(s) }
    supportCtx = nil
    loadedSupport = nil
    setStatus(nil)
  }

  private func ensureVad() -> OpaquePointer? {
    if let v = vad { return v }
    let path = Paths.vadModel.path
    guard FileManager.default.fileExists(atPath: path) else {
      log("Could not find the VAD model at \(path) — using audio level instead")
      return nil
    }
    var vp = whisper_vad_default_context_params()
    vp.n_threads = 2
    vp.use_gpu = false
    vad = whisper_vad_init_from_file_with_params(path, vp)
    return vad
  }

  /// Trims away silence before, after and in long pauses. Returns nil when
  /// the recording contains no speech.
  private func speechOnly(_ audio: [Float]) -> [Float]? {
    guard audio.count > Self.rate / 10 else { return nil }
    guard let v = ensureVad() else { return AudioLevel.hasAudio(audio) ? audio : nil }

    var vp = whisper_vad_default_params()
    vp.threshold = 0.45
    vp.min_speech_duration_ms = 120
    vp.min_silence_duration_ms = 250
    vp.max_speech_duration_s = Float.greatestFiniteMagnitude
    vp.speech_pad_ms = 30
    vp.samples_overlap = 0.1

    guard let seg = audio.withUnsafeBufferPointer({ buf in
      whisper_vad_segments_from_samples(v, vp, buf.baseAddress, Int32(buf.count))
    }) else { return AudioLevel.hasAudio(audio) ? audio : nil }
    defer { whisper_vad_free_segments(seg) }

    let n = whisper_vad_segments_n_segments(seg)
    guard n > 0 else { return nil }

    // The times come in hundredths of a second.
    var spans: [(Int, Int)] = []
    for i in 0..<n {
      let a = Int(Double(whisper_vad_segments_get_segment_t0(seg, i)) / 100 * Double(Self.rate))
      let b = Int(Double(whisper_vad_segments_get_segment_t1(seg, i)) / 100 * Double(Self.rate))
      let from = max(0, min(a, audio.count)), to = max(0, min(b, audio.count))
      if to > from { spans.append((from, to)) }
    }
    guard !spans.isEmpty else { return nil }

    // A little padding around each segment, and keep short pauses as they are (they carry
    // the rhythm of the sentence). Long pauses are shortened to half a second.
    let airGap = Self.rate * 20 / 100          // 0,20 s
    let maxPause = Self.rate / 2            // 0,50 s
    var out: [Float] = []
    out.reserveCapacity(audio.count)
    var previousEnd: Int? = nil
    for (from, to) in spans {
      let start = max(previousEnd ?? 0, from - airGap)
      if let prevEnd = previousEnd {
        let pause = start - prevEnd
        if pause > 0 {
          let keep = min(pause, maxPause)
          out.append(contentsOf: audio[prevEnd..<(prevEnd + keep)])
        }
      }
      let end = min(audio.count, to + airGap)
      out.append(contentsOf: audio[start..<end])
      previousEnd = end
    }
    return out.isEmpty ? nil : out
  }
}

enum AudioLevel {
  /// Root mean square of a slice.
  static func rms(_ p: ArraySlice<Float>) -> Float {
    guard !p.isEmpty else { return 0 }
    var sum: Float = 0
    for x in p { sum += x * x }
    return (sum / Float(p.count)).squareRoot()
  }

  /// Rough check without VAD: is there anything that resembles speech?
  static func hasAudio(_ audio: [Float]) -> Bool {
    let blockSize = SpeechEngine.rate / 50
    var loudFrames = 0
    var i = 0
    while i + blockSize <= audio.count {
      if rms(audio[i..<(i + blockSize)]) > 0.012 { loudFrames += 1 }
      i += blockSize
    }
    return loudFrames >= 6
  }
}
