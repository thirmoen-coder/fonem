import AVFoundation
import CoreAudio

// ============================================================
//  The small sounds: start, stop, locked, cancelled, error. They are made in
//  memory when the app starts — soft tones that die out quickly — so
//  the app needs no sound files.
// ============================================================

enum SoundEffect: CaseIterable {
  case start, halt, locked, cancelled, failure, warning
}

final class SoundEffects {
  static let shared = SoundEffects()
  private var players: [SoundEffect: AVAudioPlayer] = [:]
  var isOn = true
  var strength: Float = 0.6

  private init() {
    for e in SoundEffect.allCases {
      if let s = try? AVAudioPlayer(data: Self.lag(e), fileTypeHint: AVFileType.wav.rawValue) {
        s.prepareToPlay()
        players[e] = s
      }
    }
  }

  func play(_ e: SoundEffect) {
    guard isOn, let s = players[e] else { return }
    s.volume = max(0, min(1, strength))
    s.currentTime = 0
    s.play()
  }

  // MARK: The tones

  private struct Tone {
    var hz: Double
    var start: Double    // seconds
    var length: Double
    var strength: Double
  }

  private static func tones(_ e: SoundEffect) -> [Tone] {
    switch e {
    case .start: return [Tone(hz: 587.33, start: 0, length: 0.11, strength: 0.55), Tone(hz: 880, start: 0.075, length: 0.17, strength: 0.6)]
    case .halt: return [Tone(hz: 880, start: 0, length: 0.10, strength: 0.45), Tone(hz: 587.33, start: 0.07, length: 0.18, strength: 0.5)]
    case .locked: return [Tone(hz: 880, start: 0, length: 0.08, strength: 0.5), Tone(hz: 1174.66, start: 0.06, length: 0.08, strength: 0.5), Tone(hz: 1318.5, start: 0.12, length: 0.2, strength: 0.55)]
    case .cancelled: return [Tone(hz: 392, start: 0, length: 0.12, strength: 0.5), Tone(hz: 293.66, start: 0.08, length: 0.2, strength: 0.5)]
    case .failure: return [Tone(hz: 311.13, start: 0, length: 0.13, strength: 0.55), Tone(hz: 311.13, start: 0.16, length: 0.2, strength: 0.55)]
    case .warning: return [Tone(hz: 659.25, start: 0, length: 0.14, strength: 0.5), Tone(hz: 659.25, start: 0.2, length: 0.14, strength: 0.5), Tone(hz: 880, start: 0.4, length: 0.3, strength: 0.55)]
    }
  }

  /// A WAV file in memory (44.1 kHz, 16 bit, mono).
  private static func lag(_ e: SoundEffect) -> Data {
    let rate = 44_100.0
    let t = tones(e)
    let duration = (t.map { $0.start + $0.length }.max() ?? 0.2) + 0.03
    let n = Int(duration * rate)
    var samples = [Double](repeating: 0, count: n)
    for tone in t {
      let a = Int(tone.start * rate)
      let m = Int(tone.length * rate)
      for i in 0..<m where a + i < n {
        let timestamp = Double(i) / rate
        // Fast attack (4 ms), soft release — like a strike on a glockenspiel.
        let input = min(1, timestamp / 0.004)
        let out = exp(-timestamp / (tone.length * 0.32))
        let end = min(1, Double(m - i) / (rate * 0.012))
        let phase = 2 * Double.pi * tone.hz * timestamp
        let wave = sin(phase) + 0.22 * sin(2 * phase) + 0.06 * sin(3 * phase)
        samples[a + i] += wave * input * out * end * tone.strength * 0.5
      }
    }
    var data = Data()
    func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); le32(UInt32(36 + n * 2))
    data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8)); le32(16); le16(1); le16(1); le32(UInt32(rate)); le32(UInt32(rate) * 2); le16(2); le16(16)
    data.append(contentsOf: Array("data".utf8)); le32(UInt32(n * 2))
    for p in samples {
      let v = Int16(max(-1, min(1, p)) * 32_000)
      withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
  }
}

// ============================================================
//  Mute what is playing while you dictate (music, video), and turn
//  the sound back on afterwards.
// ============================================================

enum SystemAudio {
  /// The device the app muted. Headphones may have been put in or taken out since then.
  private static var muted: AudioDeviceID?

  private static func output() -> AudioDeviceID? {
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
    return id
  }

  private static func isMuted(_ id: AudioDeviceID) -> Bool? {
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectHasProperty(id, &adr), AudioObjectGetPropertyData(id, &adr, 0, nil, &size, &value) == noErr else { return nil }
    return value != 0
  }

  private static func setMuted(_ id: AudioDeviceID, _ isOn: Bool) {
    var value: UInt32 = isOn ? 1 : 0
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    var isSettable: DarwinBoolean = false
    guard AudioObjectHasProperty(id, &adr), AudioObjectIsPropertySettable(id, &adr, &isSettable) == noErr, isSettable.boolValue else { return }
    AudioObjectSetPropertyData(id, &adr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
  }

  /// Mutes the output if it is not already muted.
  static func mute() {
    guard muted == nil, let id = output(), isMuted(id) == false else { return }
    setMuted(id, true)
    muted = id
  }

  /// Turns the sound back on — only if it was the app that muted it.
  static func restore() {
    guard let id = muted else { return }
    muted = nil
    setMuted(id, false)
  }
}
