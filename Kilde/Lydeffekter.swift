import AVFoundation
import CoreAudio

// ============================================================
//  De små lydene: start, stopp, låst, avbrutt, feil. De lages i
//  minnet når appen starter — myke toner som dør raskt ut — så
//  appen trenger ingen lydfiler.
// ============================================================

enum Lydeffekt: CaseIterable {
  case start, stopp, laast, avbrutt, feil, varsel
}

final class Lydeffekter {
  static let delt = Lydeffekter()
  private var spillere: [Lydeffekt: AVAudioPlayer] = [:]
  var paa = true
  var styrke: Float = 0.6

  private init() {
    for e in Lydeffekt.allCases {
      if let s = try? AVAudioPlayer(data: Self.lag(e), fileTypeHint: AVFileType.wav.rawValue) {
        s.prepareToPlay()
        spillere[e] = s
      }
    }
  }

  func spill(_ e: Lydeffekt) {
    guard paa, let s = spillere[e] else { return }
    s.volume = max(0, min(1, styrke))
    s.currentTime = 0
    s.play()
  }

  // MARK: Tonene

  private struct Tone {
    var hz: Double
    var start: Double    // sekunder
    var lengde: Double
    var styrke: Double
  }

  private static func toner(_ e: Lydeffekt) -> [Tone] {
    switch e {
    case .start: return [Tone(hz: 587.33, start: 0, lengde: 0.11, styrke: 0.55), Tone(hz: 880, start: 0.075, lengde: 0.17, styrke: 0.6)]
    case .stopp: return [Tone(hz: 880, start: 0, lengde: 0.10, styrke: 0.45), Tone(hz: 587.33, start: 0.07, lengde: 0.18, styrke: 0.5)]
    case .laast: return [Tone(hz: 880, start: 0, lengde: 0.08, styrke: 0.5), Tone(hz: 1174.66, start: 0.06, lengde: 0.08, styrke: 0.5), Tone(hz: 1318.5, start: 0.12, lengde: 0.2, styrke: 0.55)]
    case .avbrutt: return [Tone(hz: 392, start: 0, lengde: 0.12, styrke: 0.5), Tone(hz: 293.66, start: 0.08, lengde: 0.2, styrke: 0.5)]
    case .feil: return [Tone(hz: 311.13, start: 0, lengde: 0.13, styrke: 0.55), Tone(hz: 311.13, start: 0.16, lengde: 0.2, styrke: 0.55)]
    case .varsel: return [Tone(hz: 659.25, start: 0, lengde: 0.14, styrke: 0.5), Tone(hz: 659.25, start: 0.2, lengde: 0.14, styrke: 0.5), Tone(hz: 880, start: 0.4, lengde: 0.3, styrke: 0.55)]
    }
  }

  /// En WAV-fil i minnet (44,1 kHz, 16 bit, mono).
  private static func lag(_ e: Lydeffekt) -> Data {
    let rate = 44_100.0
    let t = toner(e)
    let varighet = (t.map { $0.start + $0.lengde }.max() ?? 0.2) + 0.03
    let n = Int(varighet * rate)
    var prover = [Double](repeating: 0, count: n)
    for tone in t {
      let a = Int(tone.start * rate)
      let m = Int(tone.lengde * rate)
      for i in 0..<m where a + i < n {
        let tid = Double(i) / rate
        // Rask inn (4 ms), myk ut — som et anslag på en klangstav.
        let inn = min(1, tid / 0.004)
        let ut = exp(-tid / (tone.lengde * 0.32))
        let slutt = min(1, Double(m - i) / (rate * 0.012))
        let fase = 2 * Double.pi * tone.hz * tid
        let bolge = sin(fase) + 0.22 * sin(2 * fase) + 0.06 * sin(3 * fase)
        prover[a + i] += bolge * inn * ut * slutt * tone.styrke * 0.5
      }
    }
    var data = Data()
    func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); le32(UInt32(36 + n * 2))
    data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8)); le32(16); le16(1); le16(1); le32(UInt32(rate)); le32(UInt32(rate) * 2); le16(2); le16(16)
    data.append(contentsOf: Array("data".utf8)); le32(UInt32(n * 2))
    for p in prover {
      let v = Int16(max(-1, min(1, p)) * 32_000)
      withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
  }
}

// ============================================================
//  Demp det som spilles mens du dikterer (musikk, video), og slå
//  lyden på igjen etterpå.
// ============================================================

enum Systemlyd {
  private static var dempetAvOss = false

  private static func utgang() -> AudioDeviceID? {
    var id = AudioDeviceID(0)
    var storrelse = UInt32(MemoryLayout<AudioDeviceID>.size)
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &storrelse, &id) == noErr, id != 0 else { return nil }
    return id
  }

  private static func dempet(_ id: AudioDeviceID) -> Bool? {
    var verdi: UInt32 = 0
    var storrelse = UInt32(MemoryLayout<UInt32>.size)
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectHasProperty(id, &adr), AudioObjectGetPropertyData(id, &adr, 0, nil, &storrelse, &verdi) == noErr else { return nil }
    return verdi != 0
  }

  private static func settDempet(_ id: AudioDeviceID, _ paa: Bool) {
    var verdi: UInt32 = paa ? 1 : 0
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    var kanEndres: DarwinBoolean = false
    guard AudioObjectHasProperty(id, &adr), AudioObjectIsPropertySettable(id, &adr, &kanEndres) == noErr, kanEndres.boolValue else { return }
    AudioObjectSetPropertyData(id, &adr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &verdi)
  }

  /// Demper utgangen hvis den ikke alt er dempet.
  static func demp() {
    guard !dempetAvOss, let id = utgang(), dempet(id) == false else { return }
    settDempet(id, true)
    dempetAvOss = true
  }

  /// Slår lyden på igjen — bare hvis det var appen som dempet den.
  static func gjenopprett() {
    guard dempetAvOss else { return }
    dempetAvOss = false
    if let id = utgang() { settDempet(id, false) }
  }
}
