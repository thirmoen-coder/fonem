import AVFoundation
import CoreAudio
import Foundation

// ============================================================
//  Recording from the microphone, straight to 16 kHz mono — what the speech engine
//  wants. The microphone itself is in Microphone.swift. Here it is watched while it
//  records, and another one steps in if it does not deliver.
// ============================================================

struct AudioDevice: Codable, Equatable {
  var uid: String
  var name: String
  var builtIn: Bool
  var isBluetooth: Bool

  /// The names on disk. They never change, so saved data from older versions can be read.
  enum CodingKeys: String, CodingKey { case uid = "uid", name = "navn", builtIn = "innebygd", isBluetooth = "blatann" }
}

enum AudioDevices {
  /// All devices that can record audio.
  static func inputs() -> [AudioDevice] {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &size) == noErr else { return [] }
    var deviceIDs = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &size, &deviceIDs) == noErr else { return [] }

    var out: [AudioDevice] = []
    for id in deviceIDs {
      guard hasInput(id), let uid = text(id, kAudioDevicePropertyDeviceUID), let name = text(id, kAudioObjectPropertyName) else { continue }
      // Aggregate devices the system creates itself are just noise in the list.
      if uid.hasPrefix("CADefaultDeviceAggregate") || name.hasPrefix("CADefaultDeviceAggregate") { continue }
      // Fonem's own, for the audio from the Mac in a meeting.
      if uid.hasPrefix("app.fonem.mote.") { continue }
      let transport = numbers(id, kAudioDevicePropertyTransportType) ?? 0
      out.append(AudioDevice(
        uid: uid, name: name,
        builtIn: transport == kAudioDeviceTransportTypeBuiltIn,
        isBluetooth: transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE))
    }
    return out
  }

  static func id(forUID uid: String) -> AudioDeviceID? {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var cf = uid as CFString
    var unit = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = withUnsafeMutablePointer(to: &cf) { p in
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &adr, UInt32(MemoryLayout<CFString>.size), p, &size, &unit)
    }
    return status == noErr && unit != kAudioObjectUnknown ? unit : nil
  }

  /// The device the system records from, when it actually has an input. Nil when the Mac has no microphone.
  static func defaultInputID() -> AudioDeviceID? {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var id = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &size, &id) == noErr,
      id != kAudioObjectUnknown, hasInput(id)
    else { return nil }
    return id
  }

  static func defaultInput() -> AudioDevice? {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var id = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &size, &id) == noErr,
      let uid = text(id, kAudioDevicePropertyDeviceUID)
    else { return nil }
    return inputs().first { $0.uid == uid }
  }

  /// What the Mac plays sound on.
  static func defaultOutputUID() -> String? {
    var adr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var id = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &size, &id) == noErr, id != kAudioObjectUnknown else { return nil }
    return AudioProcesses.text(id, kAudioDevicePropertyDeviceUID)
  }

  static func hasInput(_ id: AudioDeviceID) -> Bool {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    return AudioObjectGetPropertyDataSize(id, &adr, 0, nil, &size) == noErr && size > 0
  }

  static func describe(_ id: AudioDeviceID) -> (uid: String, name: String)? {
    guard hasInput(id), let uid = text(id, kAudioDevicePropertyDeviceUID) else { return nil }
    return (uid, text(id, kAudioObjectPropertyName) ?? uid)
  }

  /// Wireless: needs a second or two before the first sound comes.
  static func isSlow(_ id: AudioDeviceID) -> Bool {
    let transport = numbers(id, kAudioDevicePropertyTransportType)
    return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE || isPhone(id)
  }

  static func isPhone(_ id: AudioDeviceID) -> Bool {
    let transport = numbers(id, kAudioDevicePropertyTransportType)
    return transport == kAudioDeviceTransportTypeContinuityCaptureWired || transport == kAudioDeviceTransportTypeContinuityCaptureWireless
  }

  static func isVirtual(_ id: AudioDeviceID) -> Bool {
    let transport = numbers(id, kAudioDevicePropertyTransportType)
    return transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate || transport == kAudioDeviceTransportTypeAutoAggregate
  }

  static func inputStreams(_ id: AudioDeviceID) -> [AudioObjectID] {
    var adr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &adr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var all = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &size, &all) == noErr else { return [] }
    return all
  }

  /// How many samples per second the device delivers. The stream knows best; the device may be in the middle of a switch.
  static func inputRate(_ id: AudioDeviceID) -> Double {
    if let stream = inputStreams(id).first {
      var format = AudioStreamBasicDescription()
      var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
      var adr = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
      if AudioObjectGetPropertyData(stream, &adr, 0, nil, &size, &format) == noErr, format.mSampleRate > 0 { return format.mSampleRate }
    }
    var rate: Double = 0
    var size = UInt32(MemoryLayout<Double>.size)
    var adr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    return AudioObjectGetPropertyData(id, &adr, 0, nil, &size, &rate) == noErr ? rate : 0
  }

  private static func text(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
    var adr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var cf: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &size, &cf) == noErr, let v = cf else { return nil }
    return v.takeRetainedValue() as String
  }

  private static func numbers(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var adr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var v: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &size, &v) == noErr else { return nil }
    return v
  }
}

enum RecordingError: Error, LocalizedError {
  case noMicrophone
  case startFailed(String)

  var errorDescription: String? {
    switch self {
    case .noMicrophone: return t("Fant ingen mikrofon. Koble til en mikrofon eller AirPods.")
    case .startFailed(let s): return t("Kunne ikke starte opptaket: \(s)")
    }
  }
}

final class Recorder: @unchecked Sendable {
  private var streams: [String: MicStream] = [:]
  private var mixer = MicMixer()
  private var watch: DispatchSourceTimer?
  private let watchQueue = DispatchQueue(label: "app.fonem.mikrofon.vakt", qos: .userInitiated)
  /// Which recording this is, so something late from the previous one is never mixed in.
  private var round = 0
  private let lock = NSLock()
  private var samples: [Float] = []
  private var level: Float = 0
  private var active = false
  private let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechEngine.rate), channels: 1, interleaved: false)!

  var recording: Bool { lock.lock(); defer { lock.unlock() }; return active }

  /// In a meeting you may have muted the microphone yourself. Then no other is to take over.
  var replaceSilent = true

  /// In a call no headphones are opened as a stand-in: their sound would get worse for the one listening.
  var avoidWireless = false

  /// The microphone the audio comes from right now, or came from last.
  var microphoneName: String { lock.lock(); defer { lock.unlock() }; return currentName }
  private var currentName = ""

  /// How long to wait for the last syllable after the key is released.
  var tail: Double { lock.lock(); defer { lock.unlock() }; return mixer.isFeedingSlow ? 0.4 : 0.15 }

  /// For tests: audio (16 kHz) played into the recorder in real time instead of the microphone.
  /// It is delivered in 48 kHz buffers and goes through the same conversion and level metering as microphone audio.
  var testAudio: [Float]?
  private var testSource: DispatchSourceTimer?

  /// How long the last startup took: until the audio engine was running, and until the first audio arrived (seconds).
  private(set) var startup: (engine: Double, started: Double, firstAudio: Double?) = (0, 0, nil)
  private var startTime = Date()

  /// Number of samples recorded so far (16 kHz).
  var total: Int { lock.lock(); defer { lock.unlock() }; return samples.count }

  /// Audio level right now, 0–1, for the waves in the overlay.
  var audioLevel: Float { lock.lock(); defer { lock.unlock() }; return level }

  /// Gets what has been recorded since last time and empties the buffer (for long recordings such as meetings).
  func drain() -> [Float] {
    lock.lock(); defer { lock.unlock() }
    let p = samples
    samples.removeAll(keepingCapacity: true)
    return p
  }

  /// A slice of what has been recorded.
  func slice(from: Int, to: Int? = nil) -> [Float] {
    lock.lock(); defer { lock.unlock() }
    let b = min(to ?? samples.count, samples.count)
    let a = max(0, min(from, b))
    return Array(samples[a..<b])
  }

  func start(deviceUID: String) throws {
    halt()
    let t0 = Date()
    lock.lock()
    startTime = t0
    startup = (0, 0, nil)
    lock.unlock()
    if let audio = testAudio {
      try startTestAudio(audio)
      return
    }
    guard let device = MicChoice.wanted(deviceUID), let main = MicStream(device) else { throw RecordingError.noMicrophone }
    if !deviceUID.isEmpty, main.uid != deviceUID { log("The selected microphone is not available — using another") }
    // AirPods and the like need a second or two to wake up. Until then the Mac's own microphone records, so no words are lost.
    let cover = main.isSlow ? MicChoice.cover(for: main.uid, quick: true).flatMap(MicStream.init) : nil

    lock.lock()
    round += 1
    let now = round
    samples.removeAll(keepingCapacity: true)
    samples.reserveCapacity(SpeechEngine.rate * 60)
    level = 0
    mixer = MicMixer()
    mixer.replaceSilent = replaceSilent
    currentName = main.name
    active = true
    startup.engine = Date().timeIntervalSince(t0)
    use(main, wanted: true)
    if let cover { use(cover, wanted: false) }
    lock.unlock()

    if let cover {
      main.startInBackground()
      do { try cover.start() } catch { log("The covering microphone did not start: \(error.localizedDescription)") }
    } else {
      do { try main.start(timeout: main.isSlow ? 8 : 4) } catch {
        // The chosen one does not start. Better another microphone than none.
        guard let d = MicChoice.cover(for: main.uid, quick: avoidWireless), let other = MicStream(d) else {
          halt()
          throw error
        }
        log("The microphone did not start — using another: \(error.localizedDescription)")
        lock.lock()
        use(other, wanted: false)
        lock.unlock()
        do { try other.start(timeout: 8) } catch {
          halt()
          throw error
        }
      }
    }

    let timer = DispatchSource.makeTimerSource(queue: watchQueue)
    timer.schedule(deadline: .now() + 0.1, repeating: .milliseconds(100), leeway: .milliseconds(20))
    timer.setEventHandler { [weak self] in self?.check(now) }
    lock.lock()
    watch = timer
    startup.started = Date().timeIntervalSince(t0)
    lock.unlock()
    timer.resume()
  }

  /// With the lock held: listens to one more microphone.
  private func use(_ s: MicStream, wanted: Bool) {
    streams[s.uid] = s
    mixer.add(s.uid, wanted: wanted, isSlow: s.isSlow, now: Self.now)
    listen(to: s)
  }

  private func listen(to s: MicStream) {
    s.onAudio = { [weak self] s, audio in
      guard let self else { return }
      self.lock.lock()
      if self.active, self.streams[s.uid] === s { self.apply(self.mixer.deliver(s.uid, audio, now: Self.now)) }
      self.lock.unlock()
    }
  }

  private static var now: Double { ProcessInfo.processInfo.systemUptime }

  /// Several times a second: does audio still come? If not, the microphone is started again, or another takes over.
  private func check(_ number: Int) {
    lock.lock()
    guard active, round == number else {
      lock.unlock()
      return
    }
    let (actions, output) = mixer.check(now: Self.now)
    apply(output)
    let wanted = mixer.wanted
    lock.unlock()

    for action in actions {
      switch action {
      case .restart(let uid):
        log("No audio from the microphone — starting it again")
        // A device that comes back after having been away gets a new number, so it is looked up again.
        guard let d = AudioDevices.id(forUID: uid), let fresh = MicStream(d) else { continue }
        lock.lock()
        let old = streams[uid]
        let current = active && round == number && old != nil
        if current {
          streams[uid] = fresh
          listen(to: fresh)
        }
        lock.unlock()
        guard current else { continue }
        old?.stop()
        fresh.startInBackground()
      case .startCover:
        guard let d = MicChoice.cover(for: wanted, quick: avoidWireless), let s = MicStream(d) else { continue }
        log("The microphone gives no audio — another steps in")
        lock.lock()
        let current = active && round == number && streams[s.uid] == nil
        if current { use(s, wanted: false) }
        lock.unlock()
        if current { s.startInBackground() }
      case .stop(let uid):
        lock.lock()
        let s = round == number ? streams.removeValue(forKey: uid) : nil
        lock.unlock()
        s?.stop()
      }
    }
  }

  /// Stops and returns the whole recording.
  @discardableResult
  func halt() -> [Float] {
    lock.lock()
    if active, testSource == nil { apply(mixer.finish(now: Self.now)) }
    let all = Array(streams.values)
    let t = testSource
    let w = watch
    streams = [:]
    testSource = nil
    watch = nil
    active = false
    lock.unlock()
    t?.cancel()
    w?.cancel()
    for s in all { s.stop() }
    lock.lock(); defer { lock.unlock() }
    level = 0
    return samples
  }

  /// Plays the test audio in real time, in buffers the way the microphone delivers them. After the end comes silence.
  private func startTestAudio(_ audio: [Float]) throws {
    let rate48 = 48_000.0
    guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate48, channels: 1, interleaved: false),
      let up = AVAudioConverter(from: out, to: input), let down = AVAudioConverter(from: input, to: out),
      let source = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: AVAudioFrameCount(max(1, audio.count))),
      let fullBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(audio.count * 3 + 4096))
    else { throw RecordingError.startFailed("testlyd") }
    source.frameLength = AVAudioFrameCount(audio.count)
    audio.withUnsafeBufferPointer { p in
      if let b = p.baseAddress, let k = source.floatChannelData?[0] { k.update(from: b, count: audio.count) }
    }
    var supplied = false
    var failure: NSError?
    up.convert(to: fullBuffer, error: &failure) { _, status in
      if supplied {
        status.pointee = .endOfStream
        return nil
      }
      supplied = true
      status.pointee = .haveData
      return source
    }
    guard let alt = fullBuffer.floatChannelData?[0], fullBuffer.frameLength > 0 else { throw RecordingError.startFailed("testlyd") }
    let total48 = Int(fullBuffer.frameLength)

    lock.lock()
    samples.removeAll(keepingCapacity: true)
    samples.reserveCapacity(SpeechEngine.rate * 60)
    level = 0
    mixer = MicMixer()
    active = true
    lock.unlock()

    let blockSize = 1024
    var delivered = 0
    let started = Date()
    let clockFormatter = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "app.fonem.testlyd", qos: .userInteractive))
    clockFormatter.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
    clockFormatter.setEventHandler { [weak self] in
      _ = fullBuffer  // keeps the audio alive as long as the clock runs
      let expectedSamples = Int(Date().timeIntervalSince(started) * rate48)
      while delivered + blockSize <= expectedSamples {
        let block = (0..<blockSize).map { delivered + $0 < total48 ? alt[delivered + $0] : 0 }
        delivered += blockSize
        guard let self else { return }
        let samples = Resampler.convert(block, down)
        self.lock.lock()
        if self.active { self.apply(MicMixer.Output(audio: samples)) }
        self.lock.unlock()
      }
    }
    lock.lock()
    testSource = clockFormatter
    lock.unlock()
    clockFormatter.resume()
  }

  /// With the lock held: adds to the recording, and measures the level for the waves.
  private func apply(_ new: MicMixer.Output) {
    if new.drop > 0 { samples.removeLast(min(new.drop, samples.count)) }
    if let s = mixer.feeding.flatMap({ streams[$0] }) { currentName = s.name }
    guard !new.audio.isEmpty else { return }
    let rms = AudioLevel.rms(new.audio[...])
    // Decibels → 0–1. −50 dB is silent, −12 dB is loud speech.
    let db = 20 * log10(max(rms, 0.000_01))
    let normalized = max(0, min(1, (db + 50) / 38))
    if startup.firstAudio == nil { startup.firstAudio = Date().timeIntervalSince(startTime) }
    samples.append(contentsOf: new.audio)
    // Fast up, slower down — the waves look alive without flickering.
    level = normalized > level ? normalized : level * 0.82 + normalized * 0.18
  }
}

enum SoundFile {
  /// Reads an audio file to 16 kHz mono (for tests and for «prøv på nytt» (try again)).
  static func read(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechEngine.rate), channels: 1, interleaved: false)!
    guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
    try file.read(into: input)
    guard let k = AVAudioConverter(from: file.processingFormat, to: out) else { return [] }
    let capacity = AVAudioFrameCount(Double(input.frameLength) * out.sampleRate / file.processingFormat.sampleRate) + 1024
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: capacity) else { return [] }
    var delivered = false
    var failure: NSError?
    k.convert(to: outBuffer, error: &failure) { _, status in
      if delivered { status.pointee = .endOfStream; return nil }
      delivered = true
      status.pointee = .haveData
      return input
    }
    if let failure { throw failure }
    guard let channel = outBuffer.floatChannelData?[0] else { return [] }
    return Array(UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
  }
}

extension SoundFile {
  /// Writes 16 kHz mono as 16-bit WAV (32 kB per second).
  static func write(_ audio: [Float], to url: URL) throws {
    var data = Data(capacity: 44 + audio.count * 2)
    func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    let rate = UInt32(SpeechEngine.rate)
    data.append(contentsOf: Array("RIFF".utf8)); le32(UInt32(36 + audio.count * 2))
    data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8)); le32(16); le16(1); le16(1); le32(rate); le32(rate * 2); le16(2); le16(16)
    data.append(contentsOf: Array("data".utf8)); le32(UInt32(audio.count * 2))
    var fullBuffer = [Int16](repeating: 0, count: audio.count)
    for i in 0..<audio.count { fullBuffer[i] = Int16(max(-1, min(1, audio[i])) * 32_767) }
    fullBuffer.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: audio.count * 2)) }
    try data.write(to: url, options: .atomic)
  }
}

/// Recordings kept for 14 days, so a dictation can be played back or run again.
enum RecordingStore {
  static let folder: URL = {
    let u = Paths.support.appendingPathComponent("Opptak", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  static func path(_ id: String) -> URL { folder.appendingPathComponent(id + ".wav") }
  private static let io = DispatchQueue(label: "app.fonem.recordings", qos: .utility)

  static func flush() { io.sync {} }

  static func exists(_ id: String) -> Bool {
    io.sync { FileManager.default.fileExists(atPath: path(id).path) }
  }

  /// A delete enqueued after the write removes it. A late write enqueued after
  /// deletion sees no owner and cannot resurrect an erased recording.
  static func save(_ audio: [Float], id: String) {
    guard !audio.isEmpty else { return }
    io.async {
      guard Store.history.value.contains(where: { $0.id == id && $0.hasAudio }) else { return }
      do { try SoundFile.write(audio, to: path(id)) }
      catch {
        log("Could not save the recording: \(error.localizedDescription)")
        Store.history.commit(keepingDraft: true) { rows in
          if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].hasAudio = false }
        }
        DispatchQueue.main.async {
          AppModel.shared.refresh()
          AppModel.shared.si(t("Opptaket ble ikke lagret."), failure: true)
        }
      }
    }
  }

  private static func remove(_ url: URL) -> Bool {
    do { try FileManager.default.removeItem(at: url); return true }
    catch CocoaError.fileNoSuchFile { return true }
    catch { log("Could not delete recording: \(error.localizedDescription)"); return false }
  }

  @discardableResult
  static func delete(_ id: String) -> Bool { io.sync { remove(path(id)) } }

  @discardableResult
  static func deleteAll() -> Bool {
    io.sync {
      guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return false }
      var ok = true
      for file in files where !remove(file) { ok = false }
      return ok
    }
  }

  /// Snapshot owners on the main thread so a newly inserted row cannot be
  /// mistaken for a missing file while its write is being enqueued.
  static func pruneOld(days: Int = 14) {
    let rows = Store.history.value
    io.async {
      let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
      let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
      for file in files where file.pathExtension == "wav" {
        let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let changed, changed < cutoff { _ = remove(file) }
      }
      let gone = Set(rows.filter { $0.hasAudio && !FileManager.default.fileExists(atPath: path($0.id).path) }.map(\.id))
      guard !gone.isEmpty else { return }
      Store.history.commit { h in
        for n in h.indices where gone.contains(h[n].id) { h[n].hasAudio = false }
      }
      DispatchQueue.main.async { AppModel.shared.refresh() }
    }
  }

  static var megabyte: Double {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    let sum = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    return Double(sum) / 1_048_576
  }
}
