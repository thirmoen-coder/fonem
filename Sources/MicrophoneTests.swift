import AVFoundation
import CoreAudio
import Foundation

// ============================================================
//  Tests for the microphone: everything that can go wrong with AirPods, played through on a
//  simulated clock, without using a real microphone.
// ============================================================

enum MicrophoneTests {
  /// A simulated microphone. It hears the same speech as the others.
  private struct Mic {
    var id: String
    var isSlow = false
    /// When the first buffer comes, and until when it is nothing but zeros.
    var first = 0.05
    var zerosUntil = 0.0
    var latency = 0.02
    var gain: Float = 1
    /// No audio from here …
    var dies = Double.infinity
    /// … to here.
    var back = Double.infinity
    /// Only zeros from here.
    var zerosFrom = Double.infinity
    /// Nothing until it has been started again.
    var needsRestart = false
  }

  private struct Result {
    var words: Int
    var seconds: Double
    var feeding: String
    var microphones: Int
    var restarts: Int
  }

  /// One word a second, 0.7 s long. With `pauses` off the speech never stops.
  private static func speech(_ t: Double, pauses: Bool) -> Float {
    guard t > 0 else { return 0.0005 }
    let inSecond = t.truncatingRemainder(dividingBy: 1)
    let tone = Float(sin(2 * .pi * 220 * t))
    return (!pauses || (inSecond > 0.15 && inSecond < 0.85) ? 0.15 : 0.0007) * tone
  }

  private static func play(_ wanted: Mic, cover: Mic? = nil, later: Mic? = nil, seconds: Double = 12, pauses: Bool = true, meeting: Bool = false) -> Result {
    var m = MicMixer()
    m.replaceSilent = !meeting
    var recording: [Float] = []
    var running: [(mic: Mic, started: Double)] = [(wanted, 0)]
    m.add(wanted.id, wanted: true, isSlow: wanted.isSlow, now: 0)
    if let cover {
      running.append((cover, 0))
      m.add(cover.id, wanted: false, isSlow: cover.isSlow, now: 0)
    }
    var restarts = 0
    let step = 320, rate = Double(MicMixer.rate)
    func apply(_ o: MicMixer.Output) {
      recording.removeLast(min(o.drop, recording.count))
      recording += o.audio
    }
    for n in 1...Int(seconds * rate) / step {
      let now = Double(n * step) / rate
      for (mic, started) in running {
        let t = now - started
        if t < mic.first || (now > mic.dies && now < mic.back) || mic.needsRestart { continue }
        let silent = t < mic.zerosUntil || now > mic.zerosFrom
        let audio: [Float] = (0..<step).map { i in
          silent ? 0 : mic.gain * speech(now - Double(step - i) / rate - mic.latency, pauses: pauses)
        }
        apply(m.deliver(mic.id, audio, now: now))
      }
      guard n % 5 == 0 else { continue }
      let (actions, output) = m.check(now: now)
      apply(output)
      for a in actions {
        switch a {
        case .restart(let id):
          restarts += 1
          if let k = running.firstIndex(where: { $0.mic.id == id }) { running[k].mic.needsRestart = false }
        case .startCover:
          if let later {
            running.append((later, now))
            m.add(later.id, wanted: false, isSlow: later.isSlow, now: now)
          }
        case .stop(let id): running.removeAll { $0.mic.id == id }
        }
      }
    }
    apply(m.finish(now: seconds))

    // Count the words: stretches of sound with silence between.
    var words = 0, quiet = 10
    for i in stride(from: 0, to: recording.count - step, by: step) {
      if AudioLevel.rms(recording[i..<(i + step)]) > 0.03 {
        if quiet >= 5 { words += 1 }
        quiet = 0
      } else {
        quiet += 1
      }
    }
    return Result(words: words, seconds: Double(recording.count) / rate, feeding: m.feeding ?? "", microphones: running.count, restarts: restarts)
  }

  static func run(_ check: (String, String, String) -> Void) {
    func yes(_ name: String, _ ok: Bool, _ got: Any) { check(name, ok ? "yes" : "no: \(got)", "yes") }
    let mac = Mic(id: "mac")
    let airPods = Mic(id: "airpods", isSlow: true, first: 1.2, zerosUntil: 1.8, latency: 0.2)
    func changed(_ m: Mic, _ change: (inout Mic) -> Void) -> Mic {
      var m = m
      change(&m)
      return m
    }

    var r = play(mac)
    yes("microphone: the Mac's own, nothing wrong", r.words == 12 && abs(r.seconds - 12) < 0.1 && r.restarts == 0, r)

    r = play(airPods, cover: mac)
    yes("microphone: AirPods that wake up lose no words, and no word is heard twice", r.words == 12 && abs(r.seconds - 12) < 0.4, r)
    yes("microphone: the AirPods take over, with the Mac's own in reserve", r.feeding == "airpods" && r.microphones == 2, r)

    r = play(changed(airPods) { $0.first = 999 }, cover: mac)
    yes("microphone: AirPods that never deliver", r.words == 12 && r.feeding == "mac" && r.restarts > 1, r)

    r = play(changed(airPods) { $0.zerosUntil = 999 }, cover: mac)
    yes("microphone: AirPods that only deliver silence", r.words == 12 && r.feeding == "mac", r)

    r = play(changed(mac) { $0.dies = 4; $0.back = 6 }, later: airPods)
    yes("microphone: a wired one that comes back, and the AirPods are released", r.feeding == "mac" && r.microphones == 1, r)

    r = play(changed(airPods) { $0.gain = 0.004 }, cover: mac)
    yes("microphone: AirPods that run, but do not hear you", r.words == 12 && r.feeding == "mac", r)

    r = play(changed(airPods) { $0.first = 0.02; $0.zerosUntil = 0.1; $0.gain = 0.004 }, cover: changed(mac) { $0.first = 0.3 })
    yes("microphone: AirPods that come first, but do not hear you", r.words == 12 && r.feeding == "mac", r)

    r = play(changed(airPods) { $0.zerosFrom = 6 }, cover: mac, later: mac, seconds: 16)
    yes("microphone: AirPods that go silent in the middle", r.words == 16 && abs(r.seconds - 16) < 0.4 && r.feeding == "mac", r)

    r = play(changed(airPods) { $0.zerosFrom = 11.1 }, cover: mac)
    yes("microphone: AirPods that go silent just before the end", r.words == 12 && abs(r.seconds - 12) < 0.4, r)

    r = play(changed(airPods) { $0.gain = 0.3 }, cover: mac)
    yes("microphone: AirPods with a low voice are still used", r.words == 12 && r.feeding == "airpods", r)

    r = play(changed(airPods) { $0.first = 0.02; $0.zerosUntil = 999 }, cover: changed(mac) { $0.first = 0.3 })
    yes("microphone: silent AirPods that come first", r.words == 12, r)

    r = play(changed(airPods) { $0.first = 0.02; $0.zerosUntil = 999 }, cover: changed(mac) { $0.first = 0.1 }, seconds: 2)
    yes("microphone: silent AirPods and a short dictation", r.words == 2, r)

    r = play(changed(airPods) { $0.first = 999 }, cover: mac, seconds: 1)
    yes("microphone: a very short dictation before the AirPods are awake", r.words == 1 && r.seconds > 0.9, r)

    r = play(changed(airPods) { $0.needsRestart = true; $0.first = 0.1; $0.zerosUntil = 0 }, cover: mac)
    yes("microphone: AirPods that hang are started again", r.words == 12 && r.feeding == "airpods", r)

    r = play(changed(airPods) { $0.dies = 6 }, cover: mac, later: mac)
    yes("microphone: AirPods taken out in the middle", r.words == 12 && r.feeding == "mac", r)

    r = play(changed(airPods) { $0.dies = 6; $0.back = 8 }, cover: mac, later: mac)
    yes("microphone: AirPods that are away for two seconds", r.words == 12 && r.feeding == "airpods", r)

    r = play(airPods, cover: changed(mac) { $0.gain = 0.03 })
    yes("microphone: far from the Mac, with AirPods", r.words >= 10 && r.words <= 12 && r.feeding == "airpods", r)

    r = play(airPods, cover: changed(mac) { $0.zerosUntil = 999 })
    yes("microphone: AirPods and the lid closed", r.words >= 10 && r.feeding == "airpods", r)

    r = play(changed(mac) { $0.zerosUntil = 999 }, later: airPods)
    yes("microphone: the Mac's own is silent, the AirPods step in", r.words >= 8 && r.feeding == "airpods", r)

    r = play(changed(mac) { $0.needsRestart = true })
    yes("microphone: the only one hangs, and is started again", r.words >= 11, r)

    r = play(airPods, cover: mac, seconds: 20, pauses: false)
    yes("microphone: speech without pauses changes over in the end, at the right length", r.feeding == "airpods" && abs(r.seconds - 20) < 0.4, r)

    r = play(changed(mac) { $0.zerosUntil = 999 }, later: changed(mac) { $0.id = "other" }, meeting: true)
    yes("microphone: muted in a meeting, no other takes over", r.words == 0 && r.microphones == 1, r)

    // --- The rate ---
    func measured(stated: Double, real: Double, buffers: Int = 40) -> Double {
      var m = RateMeter()
      for n in 0..<buffers { m.add(frames: 480, sampleTime: Double(n * 480), seconds: Double(n) * 480 / real + (n % 3 == 0 ? 0.001 : 0)) }
      return m.correct(stated)
    }
    check("rate: what the device says is right", "\(measured(stated: 48_000, real: 48_000))", "48000.0")
    check("rate: 44.1 is not taken for 48", "\(measured(stated: 44_100, real: 44_100))", "44100.0")
    check("rate: says 48, delivers 24", "\(measured(stated: 48_000, real: 24_000))", "24000.0")
    check("rate: says 24, delivers 48", "\(measured(stated: 24_000, real: 48_000))", "48000.0")
    check("rate: says 48, delivers 16", "\(measured(stated: 48_000, real: 16_000))", "16000.0")
    check("rate: too little to go by", "\(measured(stated: 48_000, real: 24_000, buffers: 10))", "48000.0")

    // --- Which microphone ---
    let lid = MicChoice.Candidate(uid: "BuiltInMicrophoneDevice", builtIn: true)
    let pods = MicChoice.Candidate(uid: "pods", isSlow: true)
    let phone = MicChoice.Candidate(uid: "phone", isSlow: true, isPhone: true)
    let usb = MicChoice.Candidate(uid: "usb")
    let fake = MicChoice.Candidate(uid: "blackhole", isVirtual: true)
    func wanted(_ chosen: String, _ system: String?, _ all: [MicChoice.Candidate], closed: Bool = false) -> String {
      MicChoice.wanted(chosen, system: system, all: all, lidClosed: closed) ?? "none"
    }
    func cover(_ w: String, _ system: String?, _ all: [MicChoice.Candidate], closed: Bool = false, quick: Bool = false) -> String {
      MicChoice.cover(for: w, system: system, all: all, lidClosed: closed, quick: quick) ?? "none"
    }
    check("choice: the system's", wanted("", "pods", [lid, pods]), "pods")
    check("choice: your own", wanted(lid.uid, "pods", [lid, pods]), lid.uid)
    check("choice: your own is not connected", wanted("usb", "pods", [lid, pods]), "pods")
    check("choice: the Mac's own with the lid closed", wanted(lid.uid, "pods", [lid, pods], closed: true), "pods")
    check("choice: the lid closed and nothing else", wanted(lid.uid, lid.uid, [lid], closed: true), lid.uid)
    check("choice: the lid closed, never the iPhone by itself", wanted(lid.uid, lid.uid, [lid, phone, usb], closed: true), "usb")
    check("choice: no microphone", wanted("", nil, []), "none")
    check("cover: the Mac's own for AirPods", cover("pods", "pods", [lid, pods], quick: true), lid.uid)
    check("cover: none when the lid is closed", cover("pods", "pods", [lid, pods, phone, fake], closed: true, quick: true), "none")
    check("cover: AirPods for the Mac's own", cover(lid.uid, lid.uid, [lid, pods]), "pods")
    check("cover: never an iPhone or a virtual one", cover(lid.uid, "blackhole", [lid, phone, fake]), "none")
  }

  // MARK: With a real device

  /// Starts every microphone that is not wireless, changes its format in the middle, and counts what comes.
  /// Nothing is kept, and nothing of what is heard is shown.
  static func devices() -> Bool {
    var ok = true
    for d in AudioDevices.inputs() {
      guard let id = AudioDevices.id(forUID: d.uid), !AudioDevices.isSlow(id) else { continue }
      if isBusy(id) {
        print("– \(d.name): in use by another app, skipped")
        continue
      }
      let rates = availableRates(id).filter { $0 >= 16_000 && $0 <= 96_000 }
      let original = AudioDevices.inputRate(id)
      print("\(d.name): \(Int(original)) Hz, can do \(rates.map { Int($0) })")
      let r = Recorder()
      do { try r.start(deviceUID: d.uid) } catch {
        print("✗ did not start: \(error.localizedDescription)")
        ok = false
        continue
      }
      var last = 0
      func count(_ name: String, _ seconds: Double) {
        Thread.sleep(forTimeInterval: seconds)
        let n = r.total
        let got = Double(n - last) / Double(SpeechEngine.rate)
        last = n
        let good = got > seconds * 0.7 && got < seconds * 1.3
        if !good { ok = false }
        print(String(format: "%@ %@: %.2f s of audio in %.2f s", good ? "✓" : "✗", name, got, seconds))
      }
      count("start", 1.5)
      for rate in rates where rate != original {
        setRate(id, rate)
        count("change to \(Int(rate)) Hz", 2)
      }
      setRate(id, original)
      count("back to \(Int(original)) Hz", 2)
      let started = r.startup
      print(String(format: "  running after %.0f ms, first audio after %.0f ms", started.started * 1000, (started.firstAudio ?? -1) * 1000))
      r.halt()
      for n in 1...5 {
        try? r.start(deviceUID: d.uid)
        last = 0
        count("quick start \(n)", 0.6)
        r.halt()
      }
    }
    return ok
  }

  /// The old way, for comparison: what AVAudioEngine does when the format changes in the middle.
  static func oldEngine() {
    guard let id = AudioDevices.defaultInputID(), !isBusy(id) else { return print("no free microphone") }
    let original = AudioDevices.inputRate(id)
    guard let other = availableRates(id).first(where: { $0 != original && $0 >= 16_000 && $0 <= 96_000 }) else { return print("only one rate") }
    let m = AVAudioEngine()
    var seconds = 0.0
    m.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { b, _ in seconds += Double(b.frameLength) / b.format.sampleRate }
    let o = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: m, queue: nil) { _ in
      print("  message about change, running: \(m.isRunning)")
      if !m.isRunning { try? m.start() }
    }
    try? m.start()
    Thread.sleep(forTimeInterval: 1.5)
    print(String(format: "start: %.2f s in 1.50 s", seconds))
    seconds = 0
    setRate(id, other)
    Thread.sleep(forTimeInterval: 2)
    print(String(format: "after change %d → %d Hz: %.2f s in 2.00 s, says it is running: %@", Int(original), Int(other), seconds, m.isRunning ? "yes" : "no"))
    m.stop()
    NotificationCenter.default.removeObserver(o)
    setRate(id, original)
  }

  /// With AirPods connected: what comes from them, the old way and the new. Only numbers are shown.
  static func wireless() {
    for d in AudioDevices.inputs() { print("input: \(d.name)\(d.isBluetooth ? " · Bluetooth" : "")") }
    print("the system's: \(AudioDevices.defaultInput()?.name ?? "none") · lid closed: \(MicChoice.isLidClosed)")
    guard let d = AudioDevices.inputs().first(where: \.isBluetooth), let id = AudioDevices.id(forUID: d.uid) else { return print("no wireless microphone") }
    print("\(d.name): says \(Int(AudioDevices.inputRate(id))) Hz, in use: \(isBusy(id))")

    for n in 1...2 {
      print("THE OLD WAY \(n)")
      let m = AVAudioEngine()
      let input = m.inputNode
      var dev = id
      let status = input.audioUnit.map { AudioUnitSetProperty($0, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size)) } ?? -1
      print("  chosen: \(status) · format \(Int(input.inputFormat(forBus: 0).sampleRate)) in, \(Int(input.outputFormat(forBus: 0).sampleRate)) out")
      var seconds = 0.0, first = -1.0, loudest: Float = 0, zeros = 0, buffers = 0
      let t0 = Date()
      var failure: Error?
      let o = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: m, queue: nil) { _ in
        print(String(format: "  %.2f s: message about change, running: %@", Date().timeIntervalSince(t0), m.isRunning ? "yes" : "no"))
        guard !m.isRunning else { return }
        if let e = FonemCatch({ do { try m.start() } catch { print("  could not start again: \(error.localizedDescription)") } }) { print("  exception: \(e)") }
      }
      let e = FonemCatch {
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { b, _ in
          buffers += 1
          if first < 0 { first = Date().timeIntervalSince(t0) }
          seconds += Double(b.frameLength) / b.format.sampleRate
          guard let p = b.floatChannelData?[0] else { return }
          let r = AudioLevel.rms(Array(UnsafeBufferPointer(start: p, count: Int(b.frameLength)))[...])
          loudest = max(loudest, r)
          if r == 0 { zeros += 1 }
        }
        m.prepare()
        do { try m.start() } catch { failure = error }
      }
      if let e { print("  exception: \(e)") }
      if let failure { print("  did not start: \(failure.localizedDescription)") }
      for _ in 1...5 {
        Thread.sleep(forTimeInterval: 1)
        print(String(format: "  %.1f s: %.2f s of audio, %d buffers (%d only zeros), loudest %.4f, running: %@", Date().timeIntervalSince(t0), seconds, buffers, zeros, loudest, m.isRunning ? "yes" : "no"))
      }
      _ = FonemCatch { input.removeTap(onBus: 0); m.stop() }
      NotificationCenter.default.removeObserver(o)
      Thread.sleep(forTimeInterval: 3)
    }

    print("THE MICROPHONE ALONE")
    if let s = MicStream(id) {
      let lock = NSLock()
      var count = 0, first = -1.0, signal = -1.0, loudest: Float = 0
      let t0 = Date()
      s.onAudio = { _, a in
        lock.lock()
        if first < 0 { first = Date().timeIntervalSince(t0) }
        let r = AudioLevel.rms(a[...])
        if r > 1e-7, signal < 0 { signal = Date().timeIntervalSince(t0) }
        loudest = max(loudest, r)
        count += a.count
        lock.unlock()
      }
      do { try s.start(timeout: 8) } catch { print("  \(error.localizedDescription)") }
      print(String(format: "  started after %.2f s", Date().timeIntervalSince(t0)))
      var last = 0
      for _ in 1...5 {
        Thread.sleep(forTimeInterval: 1)
        lock.lock()
        print(String(format: "  %.1f s: %.2f s of audio this second, loudest %.4f, %d Hz", Date().timeIntervalSince(t0), Double(count - last) / 16_000, loudest, Int(AudioDevices.inputRate(id))))
        last = count
        loudest = 0
        lock.unlock()
      }
      print(String(format: "  first audio after %.2f s, first that was not zeros after %.2f s", first, signal))
      s.stop()
      Thread.sleep(forTimeInterval: 3)
    }

    print("MANY SHORT ONES")
    for _ in 1...5 {
      let r = Recorder()
      try? r.start(deviceUID: d.uid)
      Thread.sleep(forTimeInterval: 1)
      print(String(format: "  ready after %.0f ms, %.2f s of audio in 1.00 s", r.startup.started * 1000, Double(r.halt().count) / 16_000))
      Thread.sleep(forTimeInterval: 0.3)
    }

    for n in 1...2 {
      print("THE NEW FONEM \(n)")
      let r = Recorder()
      do { try r.start(deviceUID: d.uid) } catch { print("  \(error.localizedDescription)") }
      print(String(format: "  ready after %.0f ms", r.startup.started * 1000))
      var last = 0
      for _ in 1...8 {
        Thread.sleep(forTimeInterval: 1)
        let total = r.total
        print(String(format: "  %.2f s of audio this second, level %.4f, from %@", Double(total - last) / 16_000, AudioLevel.rms(r.slice(from: last)[...]), r.microphoneName))
        last = total
      }
      r.halt()
      Thread.sleep(forTimeInterval: 2)
    }
  }

  /// How long from the key press until the microphone in use hears something. Only times are printed, and nothing is kept.
  static func startup() {
    for n in 1...8 {
      let r = Recorder()
      let t0 = Date()
      do { try r.start(deviceUID: Store.settings.value.microphone) } catch { print("  \(error.localizedDescription)") }
      while r.startup.firstAudio == nil, Date().timeIntervalSince(t0) < 2 { Thread.sleep(forTimeInterval: 0.002) }
      let first = Date().timeIntervalSince(t0)
      Thread.sleep(forTimeInterval: max(0, 1 - Date().timeIntervalSince(t0)))
      let held = Date().timeIntervalSince(t0)
      let audio = r.halt()
      // The first stretch where a room is heard at all (a microphone that is switched on gives zeros, or a ramp, to begin with).
      let level = stride(from: 0, to: audio.count - 160, by: 160).map { AudioLevel.rms(audio[$0..<($0 + 160)]) }
      let usual = level.sorted()[level.count / 2]
      let awake = Double(level.firstIndex { $0 > usual * 0.5 } ?? -1) * 0.01
      print(String(format: "  %d: ready %.0f ms, first audio %.0f ms, %.0f ms of %.0f missing, hears after %.0f ms more (%@)", n, r.startup.started * 1000, first * 1000, (held - Double(audio.count) / 16_000) * 1000, held * 1000, awake * 1000, r.microphoneName as NSString))
      Thread.sleep(forTimeInterval: n == 4 ? 6 : 0.5)
    }
  }

  private static func isBusy(_ id: AudioDeviceID) -> Bool {
    var v: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    var adr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    return AudioObjectGetPropertyData(id, &adr, 0, nil, &size, &v) == noErr && v != 0
  }

  private static func availableRates(_ id: AudioDeviceID) -> [Double] {
    var adr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyAvailableNominalSampleRates, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &adr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var all = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &size, &all) == noErr else { return [] }
    return all.map(\.mMinimum)
  }

  private static func setRate(_ id: AudioDeviceID, _ rate: Double) {
    var r = rate
    var adr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    AudioObjectSetPropertyData(id, &adr, 0, nil, UInt32(MemoryLayout<Double>.size), &r)
  }
}
