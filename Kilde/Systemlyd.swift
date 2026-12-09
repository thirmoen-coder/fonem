import AVFoundation
import CoreAudio
import Foundation

// ============================================================
//  Lyd fra andre apper, til møtenotater:
//  • Lydprosesser: hvilke apper som bruker mikrofonen akkurat nå
//    (slik oppdages en samtale i Zoom, Teams, Meet, FaceTime …).
//  • Systemlydopptak: det Macen spiller av (stemmene til de andre
//    i samtalen), rett til 16 kHz mono. Fonems egne lyder er ikke med.
//  Ingenting av dette forlater maskinen.
// ============================================================

enum Lydprosesser {
  struct Prosess: Equatable {
    var pid: pid_t
    var buntID: String
    var brukerMikrofon: Bool
    var spillerLyd: Bool
  }

  /// Alle prosesser lydsystemet kjenner til.
  static func alle() -> [Prosess] {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var storrelse: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &adr, 0, nil, &storrelse) == noErr, storrelse > 0 else { return [] }
    var ider = [AudioObjectID](repeating: 0, count: Int(storrelse) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &adr, 0, nil, &storrelse, &ider) == noErr else { return [] }
    ider = Array(ider.prefix(Int(storrelse) / MemoryLayout<AudioObjectID>.size))
    var ut: [Prosess] = []
    for id in ider {
      guard let pid: pid_t = verdi(id, kAudioProcessPropertyPID) else { continue }
      let inn: UInt32 = verdi(id, kAudioProcessPropertyIsRunningInput) ?? 0
      let utgang: UInt32 = verdi(id, kAudioProcessPropertyIsRunningOutput) ?? 0
      ut.append(Prosess(pid: pid, buntID: tekst(id, kAudioProcessPropertyBundleID) ?? "", brukerMikrofon: inn != 0, spillerLyd: utgang != 0))
    }
    return ut
  }

  /// Lydsystemets objekt for en prosess (til å holde den utenfor et opptak).
  static func objekt(forPID pid: pid_t) -> AudioObjectID? {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var p = pid
    var id = AudioObjectID(kAudioObjectUnknown)
    var storrelse = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, UInt32(MemoryLayout<pid_t>.size), &p, &storrelse, &id)
    return status == noErr && id != kAudioObjectUnknown ? id : nil
  }

  private static func verdi<T>(_ id: AudioObjectID, _ velger: AudioObjectPropertySelector) -> T? {
    var adr = AudioObjectPropertyAddress(mSelector: velger, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var storrelse = UInt32(MemoryLayout<T>.size)
    let p = UnsafeMutablePointer<T>.allocate(capacity: 1)
    defer { p.deallocate() }
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &storrelse, p) == noErr else { return nil }
    return p.pointee
  }

  static func tekst(_ id: AudioObjectID, _ velger: AudioObjectPropertySelector) -> String? {
    var adr = AudioObjectPropertyAddress(mSelector: velger, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var cf: Unmanaged<CFString>?
    var storrelse = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &storrelse, &cf) == noErr, let v = cf else { return nil }
    return v.takeRetainedValue() as String
  }
}

enum Systemlydfeil: Error, LocalizedError {
  case kunneIkkeStarte(String)
  var errorDescription: String? {
    switch self {
    case .kunneIkkeStarte(let s): return t("Kunne ikke ta opp lyden fra Macen: \(s)")
    }
  }
}

final class Systemlydopptak: @unchecked Sendable {
  private var tapp = AudioObjectID(kAudioObjectUnknown)
  private var samling = AudioObjectID(kAudioObjectUnknown)
  private var proc: AudioDeviceIOProcID?
  private let ko = DispatchQueue(label: "app.fonem.systemlyd", qos: .userInitiated)
  private let las = NSLock()
  private var prover: [Float] = []
  private var konverter: AVAudioConverter?
  private var monoInn: AVAudioFormat?
  private var kanaler = 2
  private var flettet = true
  private let ut = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Talemotor.rate), channels: 1, interleaved: false)!

  var gaar: Bool { las.lock(); defer { las.unlock() }; return proc != nil }

  /// Henter det som er tatt opp siden sist (16 kHz mono) og tømmer bufferen.
  func hentOgTom() -> [Float] {
    las.lock(); defer { las.unlock() }
    let p = prover
    prover.removeAll(keepingCapacity: true)
    return p
  }

  func start() throws {
    stopp()
    // Alt Macen spiller av, unntatt Fonems egne lyder.
    let egen = Lydprosesser.objekt(forPID: getpid())
    let b = CATapDescription(stereoGlobalTapButExcludeProcesses: egen.map { [$0] } ?? [])
    b.uuid = UUID()
    b.name = "Fonem møtenotat"  // språk: ok
    b.isPrivate = true
    b.muteBehavior = .unmuted

    var t = AudioObjectID(kAudioObjectUnknown)
    var status = AudioHardwareCreateProcessTap(b, &t)
    guard status == noErr, t != kAudioObjectUnknown else { throw Systemlydfeil.kunneIkkeStarte("tapp (\(status))") }

    var format = AudioStreamBasicDescription()
    var storrelse = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    var adr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    status = AudioObjectGetPropertyData(t, &adr, 0, nil, &storrelse, &format)
    guard status == noErr, format.mSampleRate > 0, format.mChannelsPerFrame > 0,
      format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32,
      let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.mSampleRate, channels: 1, interleaved: false),
      let k = AVAudioConverter(from: mono, to: ut)
    else {
      AudioHardwareDestroyProcessTap(t)
      throw Systemlydfeil.kunneIkkeStarte("ukjent lydformat")  // språk: ok
    }

    // En privat samleenhet som bare inneholder tappen. Den vises ikke i lydinnstillingene.
    let oppsett: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Fonem møtenotat",  // språk: ok
      kAudioAggregateDeviceUIDKey: "app.fonem.mote." + UUID().uuidString,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceIsStackedKey: false,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: b.uuid.uuidString]],
    ]
    var s = AudioObjectID(kAudioObjectUnknown)
    status = AudioHardwareCreateAggregateDevice(oppsett as CFDictionary, &s)
    guard status == noErr, s != kAudioObjectUnknown else {
      AudioHardwareDestroyProcessTap(t)
      throw Systemlydfeil.kunneIkkeStarte("samleenhet (\(status))")
    }

    las.lock()
    prover.removeAll(keepingCapacity: true)
    konverter = k
    monoInn = mono
    kanaler = Int(format.mChannelsPerFrame)
    flettet = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
    las.unlock()

    var p: AudioDeviceIOProcID?
    status = AudioDeviceCreateIOProcIDWithBlock(&p, s, ko) { [weak self] _, inn, _, _, _ in self?.taImot(inn) }
    if status == noErr, let p { status = AudioDeviceStart(s, p) }
    guard status == noErr, let p else {
      if let p { AudioDeviceDestroyIOProcID(s, p) }
      AudioHardwareDestroyAggregateDevice(s)
      AudioHardwareDestroyProcessTap(t)
      throw Systemlydfeil.kunneIkkeStarte("start (\(status))")
    }
    las.lock()
    tapp = t
    samling = s
    proc = p
    las.unlock()
  }

  func stopp() {
    las.lock()
    let t = tapp, s = samling, p = proc
    tapp = AudioObjectID(kAudioObjectUnknown)
    samling = AudioObjectID(kAudioObjectUnknown)
    proc = nil
    las.unlock()
    if let p {
      AudioDeviceStop(s, p)
      AudioDeviceDestroyIOProcID(s, p)
    }
    if s != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(s) }
    if t != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(t) }
  }

  // Kalles på lydkøen: blander kanalene til mono og gjør om til 16 kHz.
  private func taImot(_ inn: UnsafePointer<AudioBufferList>) {
    las.lock()
    let k = konverter, mono = monoInn, kan = kanaler, flett = flettet
    las.unlock()
    guard let k, let mono else { return }
    let liste = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inn))
    guard let forste = liste.first, let data = forste.mData else { return }
    let rammer = Int(forste.mDataByteSize) / (MemoryLayout<Float>.size * (flett ? kan : 1))
    guard rammer > 0, let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(rammer)), let ut0 = buffer.floatChannelData?[0] else { return }
    buffer.frameLength = AVAudioFrameCount(rammer)
    if flett {
      let p = data.assumingMemoryBound(to: Float.self)
      for i in 0..<rammer {
        var sum: Float = 0
        for c in 0..<kan { sum += p[i * kan + c] }
        ut0[i] = sum / Float(kan)
      }
    } else {
      for i in 0..<rammer { ut0[i] = 0 }
      var brukt = 0
      for b in liste.prefix(kan) {
        guard let d = b.mData, Int(b.mDataByteSize) >= rammer * MemoryLayout<Float>.size else { continue }
        let p = d.assumingMemoryBound(to: Float.self)
        for i in 0..<rammer { ut0[i] += p[i] }
        brukt += 1
      }
      if brukt > 1 { for i in 0..<rammer { ut0[i] /= Float(brukt) } }
    }

    let kapasitet = AVAudioFrameCount(Double(rammer) * self.ut.sampleRate / mono.sampleRate) + 32
    guard let utBuffer = AVAudioPCMBuffer(pcmFormat: self.ut, frameCapacity: kapasitet) else { return }
    var levert = false
    var feil: NSError?
    let status = k.convert(to: utBuffer, error: &feil) { _, utStatus in
      if levert {
        utStatus.pointee = .noDataNow
        return nil
      }
      levert = true
      utStatus.pointee = .haveData
      return buffer
    }
    guard status != .error, utBuffer.frameLength > 0, let kanal = utBuffer.floatChannelData?[0] else { return }
    las.lock()
    prover.append(contentsOf: UnsafeBufferPointer(start: kanal, count: Int(utBuffer.frameLength)))
    las.unlock()
  }
}
