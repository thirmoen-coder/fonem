import AVFoundation
import CoreAudio
import Foundation

// ============================================================
//  Audio from other apps, for meeting notes:
//  • AudioProcesses: which apps are using the microphone right now
//    (this is how a call in Zoom, Teams, Meet, FaceTime … is detected).
//  • SystemAudioRecorder: what the Mac plays (the voices of the others
//    in the call), straight to 16 kHz mono. Fonem's own sounds are not included.
//  None of this leaves the machine.
// ============================================================

enum AudioProcesses {
  struct AudioProcess: Equatable {
    var pid: pid_t
    var bundleID: String
    var usesMicrophone: Bool
    var isPlayingAudio: Bool
    /// The devices in use right now (UID).
    var microphones: [String] = []
    var speakers: [String] = []
  }

  /// All processes the audio system knows about.
  static func all() -> [AudioProcess] {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &adr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var deviceIDs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &adr, 0, nil, &size, &deviceIDs) == noErr else { return [] }
    deviceIDs = Array(deviceIDs.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    var out: [AudioProcess] = []
    for id in deviceIDs {
      guard let pid: pid_t = value(id, kAudioProcessPropertyPID) else { continue }
      let input: UInt32 = value(id, kAudioProcessPropertyIsRunningInput) ?? 0
      let output: UInt32 = value(id, kAudioProcessPropertyIsRunningOutput) ?? 0
      out.append(AudioProcess(
        pid: pid, bundleID: text(id, kAudioProcessPropertyBundleID) ?? "", usesMicrophone: input != 0, isPlayingAudio: output != 0,
        microphones: input != 0 ? devices(id, kAudioObjectPropertyScopeInput) : [], speakers: output != 0 ? devices(id, kAudioObjectPropertyScopeOutput) : []))
    }
    return out
  }

  private static func devices(_ process: AudioObjectID, _ scope: AudioObjectPropertyScope) -> [String] {
    var adr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(process, &adr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var all = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(process, &adr, 0, nil, &size, &all) == noErr else { return [] }
    return all.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).compactMap { text($0, kAudioDevicePropertyDeviceUID) }
  }

  /// The audio system's object for a process (to keep it out of a recording).
  static func audioObject(forPID pid: pid_t) -> AudioObjectID? {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var p = pid
    var id = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, UInt32(MemoryLayout<pid_t>.size), &p, &size, &id)
    return status == noErr && id != kAudioObjectUnknown ? id : nil
  }

  private static func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
    var adr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    let p = UnsafeMutablePointer<T>.allocate(capacity: 1)
    defer { p.deallocate() }
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &size, p) == noErr else { return nil }
    return p.pointee
  }

  static func text(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var adr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var cf: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &size, &cf) == noErr, let v = cf else { return nil }
    return v.takeRetainedValue() as String
  }
}

enum SystemAudioError: Error, LocalizedError {
  case startFailed(String)
  var errorDescription: String? {
    switch self {
    case .startFailed(let s): return t("Kunne ikke ta opp lyden fra Macen: \(s)")
    }
  }
}

final class SystemAudioRecorder: @unchecked Sendable {
  private var processTap = AudioObjectID(kAudioObjectUnknown)
  private var aggregateDevice = AudioObjectID(kAudioObjectUnknown)
  private var proc: AudioDeviceIOProcID?
  private let ko = DispatchQueue(label: "app.fonem.systemlyd", qos: .userInitiated)
  /// Where changes of device are handled.
  private let changes = DispatchQueue(label: "app.fonem.systemlyd.bytte", qos: .userInitiated)
  private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
  private var pending: DispatchWorkItem?
  private var wantsToRun = false
  private let lock = NSLock()
  private var samples: [Float] = []
  private var converter: AVAudioConverter?
  private var monoInput: AVAudioFormat?
  private var channelCount = 2
  private var isInterleaved = true
  private let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechEngine.rate), channels: 1, interleaved: false)!

  var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return proc != nil }

  /// Fetches what has been recorded since last time (16 kHz mono) and empties the buffer.
  func drain() -> [Float] {
    lock.lock(); defer { lock.unlock() }
    let p = samples
    samples.removeAll(keepingCapacity: true)
    return p
  }

  func start() throws {
    halt()
    lock.lock()
    samples.removeAll(keepingCapacity: true)
    wantsToRun = true
    lock.unlock()
    do { try open() } catch {
      halt()
      throw error
    }
    changes.sync { listen() }
  }

  /// When AirPods are put in, taken out or start using their microphone, the audio from the Mac changes
  /// device and format. The tap is then made again, and what is already recorded is kept.
  private func listen() {
    unlisten()
    lock.lock()
    let tap = processTap
    lock.unlock()
    for (object, selector) in [(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice), (tap, kAudioTapPropertyFormat)] where object != kAudioObjectUnknown {
      var adr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.changed() }
      if AudioObjectAddPropertyListenerBlock(object, &adr, changes, block) == noErr { listeners.append((object, adr, block)) }
    }
  }

  private func unlisten() {
    for (object, adr, block) in listeners {
      var adr = adr
      AudioObjectRemovePropertyListenerBlock(object, &adr, changes, block)
    }
    listeners = []
  }

  /// On `changes`. Several messages come at once; the last one counts.
  private func changed() {
    pending?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.lock.lock()
      let run = self.wantsToRun
      self.lock.unlock()
      guard run else { return }
      self.unlisten()
      self.close()
      do { try self.open() } catch { log("The audio from the Mac could not be started again: \(error.localizedDescription)") }
      self.lock.lock()
      let stopped = !self.wantsToRun
      self.lock.unlock()
      if stopped { self.close() } else { self.listen() }
    }
    pending = work
    changes.asyncAfter(deadline: .now() + 0.6, execute: work)
  }

  private func open() throws {
    // Everything the Mac plays, except Fonem's own sounds.
    let own = AudioProcesses.audioObject(forPID: getpid())
    let b = CATapDescription(stereoGlobalTapButExcludeProcesses: own.map { [$0] } ?? [])
    b.uuid = UUID()
    b.name = "Fonem møtenotat"  // lang: ok
    b.isPrivate = true
    b.muteBehavior = .unmuted

    var t = AudioObjectID(kAudioObjectUnknown)
    var status = AudioHardwareCreateProcessTap(b, &t)
    guard status == noErr, t != kAudioObjectUnknown else { throw SystemAudioError.startFailed("tapp (\(status))") }

    var format = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    var adr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    status = AudioObjectGetPropertyData(t, &adr, 0, nil, &size, &format)
    guard status == noErr, format.mSampleRate > 0, format.mChannelsPerFrame > 0,
      format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32,
      let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.mSampleRate, channels: 1, interleaved: false),
      let k = AVAudioConverter(from: mono, to: out)
    else {
      AudioHardwareDestroyProcessTap(t)
      throw SystemAudioError.startFailed("ukjent lydformat")  // lang: ok
    }

    // A private aggregate device that contains only the tap. It does not show up in the sound settings.
    let config: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Fonem møtenotat",  // lang: ok
      kAudioAggregateDeviceUIDKey: "app.fonem.mote." + UUID().uuidString,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceIsStackedKey: false,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: b.uuid.uuidString]],
    ]
    var s = AudioObjectID(kAudioObjectUnknown)
    status = AudioHardwareCreateAggregateDevice(config as CFDictionary, &s)
    guard status == noErr, s != kAudioObjectUnknown else {
      AudioHardwareDestroyProcessTap(t)
      throw SystemAudioError.startFailed("samleenhet (\(status))")
    }

    lock.lock()
    converter = k
    monoInput = mono
    channelCount = Int(format.mChannelsPerFrame)
    isInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
    lock.unlock()

    var p: AudioDeviceIOProcID?
    status = AudioDeviceCreateIOProcIDWithBlock(&p, s, ko) { [weak self] _, input, _, _, _ in self?.receive(input) }
    if status == noErr, let p { status = AudioDeviceStart(s, p) }
    guard status == noErr, let p else {
      if let p { AudioDeviceDestroyIOProcID(s, p) }
      AudioHardwareDestroyAggregateDevice(s)
      AudioHardwareDestroyProcessTap(t)
      throw SystemAudioError.startFailed("start (\(status))")
    }
    lock.lock()
    processTap = t
    aggregateDevice = s
    proc = p
    lock.unlock()
  }

  func halt() {
    lock.lock()
    wantsToRun = false
    lock.unlock()
    changes.sync {
      pending?.cancel()
      unlisten()
      close()
    }
  }

  private func close() {
    lock.lock()
    let t = processTap, s = aggregateDevice, p = proc
    processTap = AudioObjectID(kAudioObjectUnknown)
    aggregateDevice = AudioObjectID(kAudioObjectUnknown)
    proc = nil
    lock.unlock()
    if let p {
      AudioDeviceStop(s, p)
      AudioDeviceDestroyIOProcID(s, p)
    }
    if s != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(s) }
    if t != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(t) }
  }

  // Called on the audio queue: mixes the channels down to mono and converts to 16 kHz.
  private func receive(_ input: UnsafePointer<AudioBufferList>) {
    lock.lock()
    let k = converter, mono = monoInput, numChannels = channelCount, merge = isInterleaved
    lock.unlock()
    guard let k, let mono else { return }
    let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    guard let initial = list.first, let data = initial.mData else { return }
    let frameCount = Int(initial.mDataByteSize) / (MemoryLayout<Float>.size * (merge ? numChannels : 1))
    guard frameCount > 0, let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(frameCount)), let out0 = buffer.floatChannelData?[0] else { return }
    buffer.frameLength = AVAudioFrameCount(frameCount)
    if merge {
      let p = data.assumingMemoryBound(to: Float.self)
      for i in 0..<frameCount {
        var sum: Float = 0
        for c in 0..<numChannels { sum += p[i * numChannels + c] }
        out0[i] = sum / Float(numChannels)
      }
    } else {
      for i in 0..<frameCount { out0[i] = 0 }
      var used = 0
      for b in list.prefix(numChannels) {
        guard let d = b.mData, Int(b.mDataByteSize) >= frameCount * MemoryLayout<Float>.size else { continue }
        let p = d.assumingMemoryBound(to: Float.self)
        for i in 0..<frameCount { out0[i] += p[i] }
        used += 1
      }
      if used > 1 { for i in 0..<frameCount { out0[i] /= Float(used) } }
    }

    let capacity = AVAudioFrameCount(Double(frameCount) * self.out.sampleRate / mono.sampleRate) + 32
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: self.out, frameCapacity: capacity) else { return }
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
    lock.lock()
    samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
    lock.unlock()
  }
}
