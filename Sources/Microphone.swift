import AVFoundation
import CoreAudio
import Foundation
import IOKit

// ============================================================
//  One microphone, straight from the system.
//
//  The audio used to come through AVAudioEngine. When AirPods are asked to listen they leave music
//  mode (48 kHz) for call mode (24 kHz) just as the recording starts. AVAudioEngine stayed «running»
//  after that without delivering a sound, and nothing noticed. Here the audio is taken from the device
//  itself, the format may change at any time, and Recorder watches that audio really arrives.
// ============================================================

final class MicStream: @unchecked Sendable {
  let uid: String
  let name: String
  let device: AudioDeviceID
  /// Wireless microphones take a second or two to wake up.
  let isSlow: Bool

  /// 16 kHz mono. Called on the microphone's own queue.
  var onAudio: ((MicStream, [Float]) -> Void)?

  private let work: DispatchQueue
  private let control: DispatchQueue
  private let lock = NSLock()
  private var proc: AudioDeviceIOProcID?
  private var stopped = false
  private var rate: Double = 0
  private var measure = RateMeter()
  private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

  // Only used on `work`.
  private var converter: AVAudioConverter?
  private let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechEngine.rate), channels: 1, interleaved: false)!

  init?(_ device: AudioDeviceID) {
    guard let d = AudioDevices.describe(device) else { return nil }
    self.device = device
    uid = d.uid
    name = d.name
    isSlow = AudioDevices.isSlow(device)
    work = DispatchQueue(label: "app.fonem.mikrofon.lyd", qos: .userInteractive)
    control = DispatchQueue(label: "app.fonem.mikrofon.enhet", qos: .userInitiated)
  }

  // MARK: Start and stop

  /// Starts and waits until the device is running. Starting a wireless device can take a while.
  func start(timeout: Double = 4) throws {
    let done = DispatchSemaphore(value: 0)
    let result = StatusBox()
    control.async {
      result.value = self.open()
      // In the middle of a switch the device can refuse for a moment.
      if result.value != noErr {
        Thread.sleep(forTimeInterval: 0.3)
        result.value = self.open()
      }
      done.signal()
    }
    guard done.wait(timeout: .now() + timeout) == .success else {
      stop()
      throw RecordingError.startFailed("\(name): timeout")
    }
    guard result.value == noErr else {
      stop()
      throw RecordingError.startFailed("\(name) (\(result.value))")
    }
  }

  /// Starts without waiting. Tries a few times: in the middle of a switch the device can refuse for a moment.
  func startInBackground(attempts: Int = 4) {
    control.async { self.attempt(attempts) }
  }

  private func attempt(_ left: Int) {
    if isStopped { return }
    let status = open()
    guard status != noErr else { return }
    log("Microphone did not start (\(status))")
    if left > 1 { control.asyncAfter(deadline: .now() + 0.4) { self.attempt(left - 1) } }
  }

  /// Nothing more is delivered after this. The device itself is released in the background,
  /// since letting go of wireless microphones can take a while too.
  func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
    control.async { self.close() }
  }

  private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

  /// On `control`.
  private func open() -> OSStatus {
    if isStopped { return noErr }
    readRate()
    var p: AudioDeviceIOProcID?
    var status = AudioDeviceCreateIOProcIDWithBlock(&p, device, nil) { [weak self] _, input, time, _, _ in
      self?.receive(input, time)
    }
    guard status == noErr, let p else { return status == noErr ? kAudioHardwareUnspecifiedError : status }
    listen()
    status = AudioDeviceStart(device, p)
    guard status == noErr else {
      AudioDeviceDestroyIOProcID(device, p)
      unlisten()
      return status
    }
    lock.lock()
    proc = p
    let late = stopped
    lock.unlock()
    if late { close() }
    return noErr
  }

  /// On `control`.
  private func close() {
    unlisten()
    lock.lock()
    let p = proc
    proc = nil
    lock.unlock()
    guard let p else { return }
    AudioDeviceStop(device, p)
    AudioDeviceDestroyIOProcID(device, p)
  }

  // MARK: The format

  private func readRate() {
    let new = AudioDevices.inputRate(device)
    guard new > 0 else { return }
    lock.lock()
    if new != rate { measure.reset() }
    rate = new
    lock.unlock()
  }

  /// Says when the device changes format. The audio keeps coming by itself afterwards, only at another rate.
  private func listen() {
    var all = [
      (device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
      (device, kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput),
    ]
    for s in AudioDevices.inputStreams(device) { all.append((s, kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal)) }
    for (object, selector, scope) in all {
      var adr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readRate() }
      if AudioObjectAddPropertyListenerBlock(object, &adr, control, block) == noErr { listeners.append((object, adr, block)) }
    }
  }

  private func unlisten() {
    for (object, adr, block) in listeners {
      var adr = adr
      AudioObjectRemovePropertyListenerBlock(object, &adr, control, block)
    }
    listeners = []
  }

  // MARK: The audio

  /// On the system's audio thread: only a copy is taken here, the rest happens on `work`.
  private func receive(_ input: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>) {
    let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    guard let first = list.first, let data = first.mData, first.mNumberChannels > 0 else { return }
    let channels = Int(first.mNumberChannels)
    let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
    guard frames > 0 else { return }
    let p = data.assumingMemoryBound(to: Float.self)
    // Two-channel devices (wireless clip-on microphones, for example) may have the voice on either one.
    let mono = [Float](unsafeUninitializedCapacity: frames) { b, n in
      if channels == 2 {
        for i in 0..<frames { b[i] = (p[i * 2] + p[i * 2 + 1]) / 2 }
      } else {
        for i in 0..<frames { b[i] = p[i * channels] }
      }
      n = frames
    }
    let sampleTime = time.pointee.mSampleTime
    let seconds = Double(AudioConvertHostTimeToNanos(time.pointee.mHostTime)) / 1e9
    let hasTime = time.pointee.mFlags.contains([.sampleTimeValid, .hostTimeValid])
    work.async { [weak self] in self?.process(mono, sampleTime: hasTime ? sampleTime : nil, seconds: seconds) }
  }

  private func process(_ audio: [Float], sampleTime: Double?, seconds: Double) {
    lock.lock()
    if stopped {
      lock.unlock()
      return
    }
    if let sampleTime { measure.add(frames: audio.count, sampleTime: sampleTime, seconds: seconds) }
    let current = measure.correct(rate)
    lock.unlock()
    guard current > 0 else { return }
    if converter == nil || converter?.inputFormat.sampleRate != current {
      guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: current, channels: 1, interleaved: false) else { return }
      converter = AVAudioConverter(from: input, to: out)
    }
    guard let converter else { return }
    let samples = Resampler.convert(audio, converter)
    if !samples.isEmpty { onAudio?(self, samples) }
  }
}

private final class StatusBox: @unchecked Sendable { var value: OSStatus = noErr }

enum Resampler {
  /// One buffer through a converter that is kept between buffers.
  static func convert(_ audio: [Float], _ k: AVAudioConverter) -> [Float] {
    guard let source = AVAudioPCMBuffer(pcmFormat: k.inputFormat, frameCapacity: AVAudioFrameCount(audio.count)), let to = source.floatChannelData?[0] else { return [] }
    source.frameLength = AVAudioFrameCount(audio.count)
    audio.withUnsafeBufferPointer { if let b = $0.baseAddress { to.update(from: b, count: audio.count) } }
    let capacity = AVAudioFrameCount(Double(audio.count) * k.outputFormat.sampleRate / k.inputFormat.sampleRate) + 32
    guard let result = AVAudioPCMBuffer(pcmFormat: k.outputFormat, frameCapacity: capacity) else { return [] }
    var delivered = false
    var failure: NSError?
    let status = k.convert(to: result, error: &failure) { _, state in
      if delivered {
        state.pointee = .noDataNow
        return nil
      }
      delivered = true
      state.pointee = .haveData
      return source
    }
    guard status != .error, result.frameLength > 0, let channel = result.floatChannelData?[0] else { return [] }
    return Array(UnsafeBufferPointer(start: channel, count: Int(result.frameLength)))
  }
}

/// Measures how fast the audio really comes. In the middle of a switch a device can say 48 kHz and
/// deliver 24: then the speech would be played at double speed, and the speech model would understand nothing.
struct RateMeter {
  static let common: [Double] = [8_000, 16_000, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
  private var last: (end: Double, seconds: Double, frames: Int)?
  private var rates: [Double] = []

  mutating func reset() {
    last = nil
    rates = []
  }

  mutating func add(frames: Int, sampleTime: Double, seconds: Double) {
    // Only buffers that follow right after each other count.
    if let l = last, abs(l.end - sampleTime) < 1, seconds > l.seconds {
      rates.append(Double(l.frames) / (seconds - l.seconds))
      if rates.count > 25 { rates.removeFirst() }
    }
    last = (sampleTime + Double(frames), seconds, frames)
  }

  /// The rate the device says it has, unless what it delivers is something quite different.
  func correct(_ stated: Double) -> Double {
    guard rates.count >= 15 else { return stated }
    let measured = rates.sorted()[rates.count / 2]
    guard stated <= 0 || measured / stated > 1.28 || measured / stated < 0.78 else { return stated }
    return Self.common.min { abs($0 - measured) < abs($1 - measured) } ?? stated
  }
}

// ============================================================
//  Which microphone the words are taken from, moment by moment.
//
//  `wanted` is the microphone you have chosen. `cover` is another one that steps in while the first
//  wakes up, or if it goes quiet: the Mac's own when you use AirPods. No audio hardware in here, so
//  everything that can go wrong is tried in the tests.
// ============================================================

struct MicMixer {
  enum Action: Equatable {
    case restart(String)
    /// Get another microphone going, if there is one.
    case startCover
    case stop(String)
  }

  /// What is to happen to the recording: take away a little at the end, then add.
  struct Output: Equatable {
    var drop = 0
    var audio: [Float] = []
  }

  private struct Source {
    var id: String
    var isSlow: Bool
    var since: Double            // started, or started again
    var first: Double?           // first audio
    var last: Double?            // latest audio
    var signal: Double?          // first audio that was not pure silence
    var lastSignal: Double?      // latest
    var hears = false            // has heard the same speech as the cover
    var restarts = 0
    var recent: [Float] = []     // the last second
    var held: [Float] = []       // not used yet
  }

  static let rate = SpeechEngine.rate
  private static let window = rate / 4
  private static let longestHeld = rate * 3

  private var sources: [Source] = []
  private(set) var wanted = ""
  private(set) var feeding: String?
  private var feedingSince = 0.0
  private var askedForCover = false
  /// Must a microphone that only delivers zeros be replaced? (In a meeting you may have muted it yourself.)
  var replaceSilent = true

  private func index(_ id: String) -> Int? { sources.firstIndex { $0.id == id } }

  /// The microphone you have chosen has been heard.
  var wantedHeard: Bool { index(wanted).map { sources[$0].signal != nil } ?? false }

  mutating func add(_ id: String, wanted isWanted: Bool, isSlow: Bool, now: Double) {
    sources.removeAll { $0.id == id }
    sources.append(Source(id: id, isSlow: isSlow, since: now))
    if isWanted { wanted = id }
    if !isWanted { askedForCover = false }
  }

  /// New audio from a microphone.
  mutating func deliver(_ id: String, _ audio: [Float], now: Double) -> Output {
    guard let n = index(id), !audio.isEmpty else { return Output() }
    if sources[n].first == nil { sources[n].first = now }
    sources[n].last = now
    if audio.contains(where: { abs($0) > 1e-7 }) {
      sources[n].lastSignal = now
      if sources[n].signal == nil { sources[n].signal = now }
    }
    sources[n].recent = Array((sources[n].recent + audio).suffix(Self.rate))

    if feeding == nil {
      // A wireless one must show that it hears you before it is trusted, so the cover goes first.
      if id == wanted, sources[n].isSlow, sources.count > 1 {
        sources[n].held.append(contentsOf: audio)
        if now - sources[n].since < 0.6 { return Output() }
        return Output(audio: switchTo(id, held: Self.longestHeld, now: now))
      }
      feeding = id
      feedingSince = now
    }
    if feeding == id { return Output(audio: audio) }

    sources[n].held.append(contentsOf: audio)
    if sources[n].held.count > Self.longestHeld { sources[n].held.removeFirst(sources[n].held.count - Self.longestHeld) }
    if id == wanted { return wantedIsReady(now: now) }
    // The cover hears something, and the wanted one has never done so.
    if replaceSilent, sources[n].signal != nil, let w = index(wanted), feeding == wanted, isSilent(sources[w], now: now) {
      let audio = switchTo(id, held: Self.longestHeld, now: now)
      return Output(drop: audio.count, audio: audio)
    }
    return Output()
  }

  /// The cover is in use. Is it time to move on to the microphone you have chosen?
  private mutating func wantedIsReady(now: Double) -> Output {
    guard let f = feeding, f != wanted, let w = index(wanted), let c = index(f), let heard = sources[w].signal else { return Output() }
    let ready = now - heard
    guard ready >= 0.3, sources[w].recent.count >= Self.window else { return Output() }
    // The cover hears nothing at all (the lid is closed): everything is taken from the wanted one.
    if sources[c].signal == nil { return Output(audio: switchTo(wanted, held: Self.longestHeld, now: now)) }
    // Does it hear the speech at all? A microphone can be running without your voice coming through.
    // A whole second is compared, since the two are not quite in step.
    let a = AudioLevel.rms(sources[c].recent[...]), b = AudioLevel.rms(sources[w].recent[...])
    if ready > 1, a > 0.006, b > a * 0.2 { sources[w].hears = true }
    // Preferably in a pause, so no word is cut in two. Wireless audio is about 0.2 s behind,
    // so that much is taken away, or it would be heard twice.
    let late = sources[w].isSlow ? Self.rate / 5 : 0
    if sources[w].hears {
      // Quiet around the place where the two are joined, as both of them hear it.
      let before = sources[c].recent.suffix(late + Self.rate / 10).prefix(Self.rate / 5), after = sources[w].recent.suffix(Self.rate / 10)
      let calm = AudioLevel.rms(before) < max(0.003, a * 0.2) && AudioLevel.rms(after) < max(0.003, b * 0.2)
      if calm || ready > 8 { return Output(drop: late, audio: switchTo(wanted, held: 0, now: now)) }
    }
    // You are far from the Mac: only the wanted one hears you. Then its version replaces the faint one.
    if ready > 1, b > 0.006, b > a * 4 {
      let better = switchTo(wanted, held: Self.longestHeld, now: now)
      return Output(drop: better.count + late, audio: better)
    }
    return Output()
  }

  /// The recording is over. If the microphone in use fell silent at the end, the other one has the last words.
  mutating func finish(now: Double) -> Output {
    guard let f = feeding, let n = index(f), let other = sources.first(where: { $0.id != f && $0.signal != nil && !$0.held.isEmpty }) else { return Output() }
    let last = sources[n].last ?? now
    let heard = replaceSilent ? sources[n].lastSignal ?? sources[n].since : last
    let gap = now - heard
    guard gap > 0.3 else { return Output() }
    // Zeros that came instead of words are taken away.
    let zeros = Int(max(0, last - heard) * Double(Self.rate))
    let audio = switchTo(other.id, held: Int(gap * Double(Self.rate)), now: now)
    return Output(drop: min(zeros, audio.count), audio: audio)
  }

  private mutating func switchTo(_ id: String, held: Int, now: Double) -> [Float] {
    guard let n = index(id) else { return [] }
    let audio = Array(sources[n].held.suffix(held))
    for i in sources.indices { sources[i].held = [] }
    feeding = id
    feedingSince = now
    return audio
  }

  /// The chosen microphone is wireless: the last syllable takes longer to arrive.
  var isFeedingSlow: Bool { feeding.flatMap(index).map { sources[$0].isSlow } ?? false }

  /// Audio comes, but it is nothing but zeros.
  private func isSilent(_ s: Source, now: Double) -> Bool {
    // Has it been heard before, it may be a microphone that cuts the pauses away completely.
    if let heard = s.lastSignal { return now - heard > 1.2 }
    guard let first = s.first else { return false }
    return now - first > (s.isSlow ? 2.5 : 0.8)
  }

  private func isDead(_ s: Source, now: Double) -> Bool {
    if let last = s.last, last >= s.since { return now - last > 0.6 }
    return now - s.since > (s.isSlow ? 3 : 0.8)
  }

  /// Several times a second: is audio still coming? Returns what must be done, and audio to add.
  mutating func check(now: Double) -> (actions: [Action], output: Output) {
    var actions: [Action] = []
    var output = Output()
    for n in sources.indices {
      let s = sources[n]
      let dead = isDead(s, now: now)
      let silent = replaceSilent && isSilent(s, now: now)
      guard dead || silent else { continue }
      // From now on it must show all over again that it hears you.
      sources[n].signal = nil
      sources[n].lastSignal = nil
      sources[n].hears = false
      if silent { sources[n].first = min(s.first ?? now, now - 3) }
      if feeding == s.id, dead || s.id == wanted, let other = sources.first(where: { $0.id != s.id && $0.signal != nil && now - ($0.last ?? 0) < 0.5 }) {
        // What the other one has heard since the last sound. The zeros that came instead are taken away.
        let gap = min(3, now - (dead ? s.last ?? s.since : s.lastSignal ?? s.since))
        let audio = switchTo(other.id, held: Int(gap * Double(Self.rate)), now: now)
        output = Output(drop: dead ? 0 : audio.count, audio: audio)
      }
      if s.id == wanted, !askedForCover, !sources.contains(where: { $0.id != s.id }) {
        askedForCover = true
        actions.append(.startCover)
      }
      // Try again, a little less often each time. A microphone that is only silent gets one new try.
      if dead || s.restarts < 1 {
        let wait = min(5, 0.6 * pow(2, Double(s.restarts)))
        if now - s.since > wait {
          sources[n].restarts += 1
          sources[n].since = now
          if dead { sources[n].first = nil }
          actions.append(.restart(s.id))
        }
      }
    }
    // The chosen one has taken over and keeps going: the other one can rest. But AirPods can be taken out
    // at any time, so there the cover stays with it to the end.
    if feeding == wanted, now - feedingSince > 1.5, let w = index(wanted), !sources[w].isSlow, sources[w].signal != nil, let last = sources[w].last, now - last < 0.5 {
      for s in sources where s.id != wanted { actions.append(.stop(s.id)) }
      sources.removeAll { $0.id != wanted }
      askedForCover = false
      sources[0].restarts = 0
    }
    return (actions, output)
  }
}

// ============================================================
//  Choosing the microphone.
// ============================================================

enum MicChoice {
  /// With the lid closed the built-in microphone is physically switched off. It can be started, but only gives silence.
  static var isLidClosed: Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return false }
    defer { IOObjectRelease(root) }
    return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
  }

  struct Candidate: Equatable {
    var uid: String
    var builtIn = false
    var isSlow = false
    var isPhone = false
    var isVirtual = false
    /// Built into the Mac, under the lid.
    var isInLid: Bool { uid == "BuiltInMicrophoneDevice" }
  }

  /// The one to record from: the one chosen in Settings if it is connected, otherwise the Mac's choice.
  /// Never the one in the lid when the lid is closed, if there is another.
  static func wanted(_ chosen: String, system: String?, all: [Candidate], lidClosed: Bool) -> String? {
    let usable = all.filter { !(lidClosed && $0.isInLid) }
    let order = [chosen, system ?? ""] + usable.filter { !$0.isPhone && !$0.isVirtual }.map(\.uid)
    return order.first { uid in usable.contains { $0.uid == uid } } ?? order.first { uid in all.contains { $0.uid == uid } } ?? all.first?.uid
  }

  /// One that can step in for it. Never an iPhone: it would start ringing on the table.
  /// `quick` leaves out the wireless ones, which need a while to wake up themselves.
  static func cover(for wanted: String, system: String?, all: [Candidate], lidClosed: Bool, quick: Bool) -> String? {
    let usable = all.filter { $0.uid != wanted && !$0.isPhone && !$0.isVirtual && !(lidClosed && $0.isInLid) && !(quick && $0.isSlow) }
    return (usable.first(where: \.builtIn) ?? usable.first { $0.uid == system } ?? usable.first(where: \.isSlow) ?? usable.first)?.uid
  }

  // MARK: With the devices on this Mac

  private static func candidates() -> [Candidate] {
    AudioDevices.inputs().map { d in
      let id = AudioDevices.id(forUID: d.uid)
      return Candidate(
        uid: d.uid, builtIn: d.builtIn, isSlow: id.map(AudioDevices.isSlow) ?? false,
        isPhone: id.map(AudioDevices.isPhone) ?? false, isVirtual: id.map(AudioDevices.isVirtual) ?? false)
    }
  }

  static func wanted(_ chosen: String) -> AudioDeviceID? {
    wanted(chosen, system: AudioDevices.defaultInput()?.uid, all: candidates(), lidClosed: isLidClosed).flatMap(AudioDevices.id(forUID:))
  }

  static func cover(for wanted: String, quick: Bool) -> AudioDeviceID? {
    cover(for: wanted, system: AudioDevices.defaultInput()?.uid, all: candidates(), lidClosed: isLidClosed, quick: quick).flatMap(AudioDevices.id(forUID:))
  }
}
