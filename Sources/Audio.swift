import AVFoundation
import CoreAudio
import Foundation

// ============================================================
//  Recording from the microphone, straight to 16 kHz mono — what the speech engine
//  wants. A new audio engine is created for each recording, so switching
//  microphones between two dictations never leaves an old setup behind.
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

  static func hasInput(_ id: AudioDeviceID) -> Bool {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    return AudioObjectGetPropertyDataSize(id, &adr, 0, nil, &size) == noErr && size > 0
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
  private var engine: AVAudioEngine?
  private var converter: AVAudioConverter?
  private var changeObserver: NSObjectProtocol?
  private let lock = NSLock()
  private var samples: [Float] = []
  private var level: Float = 0
  private var active = false
  private let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechEngine.rate), channels: 1, interleaved: false)!

  var recording: Bool { lock.lock(); defer { lock.unlock() }; return active }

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
    // Find the microphone before touching the audio engine. If the Mac has no input (a Mac mini without a microphone),
    // AVAudioEngine can still report a format that looks valid, and then throw an
    // Objective-C exception on startup that stops the whole app. The selected microphone is used when
    // it exists, otherwise the system's.
    let selected = deviceUID.isEmpty ? nil : AudioDevices.id(forUID: deviceUID).flatMap { AudioDevices.hasInput($0) ? $0 : nil }
    if !deviceUID.isEmpty, selected == nil { log("The selected microphone is not connected — using the system's") }
    guard let deviceID = selected ?? AudioDevices.defaultInputID() else { throw RecordingError.noMicrophone }

    let m = AVAudioEngine()
    let input = m.inputNode

    if let unit = input.audioUnit {
      var d = deviceID
      let status = AudioUnitSetProperty(
        unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d, UInt32(MemoryLayout<AudioDeviceID>.size))
      if status != noErr { log("Could not select microphone (\(status)) — using the system's") }
    }

    let format = input.outputFormat(forBus: 0)
    let hardwareFormat = input.inputFormat(forBus: 0)
    let engineTime = Date().timeIntervalSince(t0)
    guard format.sampleRate > 0, format.channelCount > 0, hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
      throw RecordingError.noMicrophone
    }

    lock.lock()
    samples.removeAll(keepingCapacity: true)
    samples.reserveCapacity(SpeechEngine.rate * 60)
    level = 0
    converter = nil
    lock.unlock()

    // Without a fixed format the audio engine picks the device's format itself. A fixed format that does not match
    // the hardware (AirPods and USB microphones often switch format as recording starts) makes
    // AVAudioEngine throw an Objective-C exception that stops the whole app. The converter is created
    // in receive based on the buffers that actually arrive.
    // The audio engine can throw Objective-C exceptions (no microphone, a format it does not accept).
    // FonemCatch turns them into an ordinary error, so the app shows a message instead of stopping.
    var startError: Error?
    if let exception = FonemCatch({
      input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
        self?.receive(buffer)
      }
      m.prepare()
      do { try m.start() } catch { startError = error }
    }) {
      log("The audio engine threw an exception on startup: \(exception)")
      _ = FonemCatch { input.removeTap(onBus: 0); m.stop() }
      throw RecordingError.noMicrophone
    }
    if let startError {
      _ = FonemCatch { input.removeTap(onBus: 0) }
      throw RecordingError.startFailed(startError.localizedDescription)
    }
    // If the audio device changes during recording, the engine stops. Start it again so recording continues.
    let watcher = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: m, queue: nil) { [weak m] _ in
      guard let m, !m.isRunning else { return }
      if let exception = FonemCatch({
        do { try m.start() } catch { log("Could not restart recording after device change: \(error.localizedDescription)") }
      }) { log("The audio engine threw an exception after device change: \(exception)") }
    }
    lock.lock()
    changeObserver = watcher
    engine = m
    active = true
    startup.engine = engineTime
    startup.started = Date().timeIntervalSince(t0)
    lock.unlock()
  }

  /// Stops and returns the whole recording.
  @discardableResult
  func halt() -> [Float] {
    lock.lock()
    let m = engine
    let t = testSource
    let watcher = changeObserver
    engine = nil
    testSource = nil
    changeObserver = nil
    active = false
    lock.unlock()
    t?.cancel()
    if let watcher { NotificationCenter.default.removeObserver(watcher) }
    if let m {
      if let exception = FonemCatch({ m.inputNode.removeTap(onBus: 0); m.stop() }) { log("The audio engine threw an exception on stop: \(exception)") }
    }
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
    converter = down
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
        guard let b = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(blockSize)), let k = b.floatChannelData?[0] else { return }
        b.frameLength = AVAudioFrameCount(blockSize)
        for i in 0..<blockSize { k[i] = delivered + i < total48 ? alt[delivered + i] : 0 }
        delivered += blockSize
        self?.receive(b)
      }
    }
    lock.lock()
    testSource = clockFormatter
    lock.unlock()
    clockFormatter.resume()
  }

  // Called on the audio thread.
  private func receive(_ buffer: AVAudioPCMBuffer) {
    guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
    lock.lock()
    var k = converter
    lock.unlock()
    // First buffer, or the device has changed format: create a matching converter.
    if k == nil || k?.inputFormat != buffer.format {
      guard let new = AVAudioConverter(from: buffer.format, to: out) else { return }
      lock.lock()
      converter = new
      lock.unlock()
      k = new
    }
    guard let k else { return }

    let ratio = out.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: capacity) else { return }

    var delivered = false
    var failure: NSError?
    let status = k.convert(to: outBuffer, error: &failure) { _, outStatus in
      if delivered {
        outStatus.pointee = .noDataNow
        return nil
      }
      delivered = true
      outStatus.pointee = .haveData
      return buffer
    }
    guard status != .error, outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] else { return }

    let n = Int(outBuffer.frameLength)
    var sum: Float = 0
    for i in 0..<n { sum += channel[i] * channel[i] }
    let rms = (sum / Float(n)).squareRoot()
    // Decibels → 0–1. −50 dB is silent, −12 dB is loud speech.
    let db = 20 * log10(max(rms, 0.000_01))
    let normalized = max(0, min(1, (db + 50) / 38))

    lock.lock()
    if startup.firstAudio == nil { startup.firstAudio = Date().timeIntervalSince(startTime) }
    samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: n))
    // Fast up, slower down — the waves look alive without flickering.
    level = normalized > level ? normalized : level * 0.82 + normalized * 0.18
    lock.unlock()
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
  static func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: path(id).path) }

  static func save(_ audio: [Float], id: String) {
    guard !audio.isEmpty else { return }
    do { try SoundFile.write(audio, to: path(id)) } catch { log("Could not save the recording: \(error.localizedDescription)") }
  }

  static func delete(_ id: String) { try? FileManager.default.removeItem(at: path(id)) }

  static func deleteAll() {
    for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
      try? FileManager.default.removeItem(at: f)
    }
  }

  /// Removes recordings older than 14 days. Returns the ids that were removed.
  @discardableResult
  static func pruneOld(days: Int = 14) -> [String] {
    let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
    var removed: [String] = []
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for f in files {
      let changed = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
      if changed < cutoff {
        try? FileManager.default.removeItem(at: f)
        removed.append(f.deletingPathExtension().lastPathComponent)
      }
    }
    return removed
  }

  static var megabyte: Double {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    let sum = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    return Double(sum) / 1_048_576
  }
}
