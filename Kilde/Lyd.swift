import AVFoundation
import CoreAudio
import Foundation

// ============================================================
//  Opptak fra mikrofonen, rett til 16 kHz mono — det talemotoren
//  vil ha. En ny lydmotor lages for hvert opptak, så et bytte av
//  mikrofon mellom to dikteringer aldri etterlater gammelt oppsett.
// ============================================================

struct Lydenhet: Codable, Equatable {
  var uid: String
  var navn: String
  var innebygd: Bool
  var blatann: Bool
}

enum Lydenheter {
  /// Alle enheter som kan ta opp lyd.
  static func innganger() -> [Lydenhet] {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var storrelse: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &storrelse) == noErr else { return [] }
    var ider = [AudioDeviceID](repeating: 0, count: Int(storrelse) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &storrelse, &ider) == noErr else { return [] }

    var ut: [Lydenhet] = []
    for id in ider {
      guard harInngang(id), let uid = tekst(id, kAudioDevicePropertyDeviceUID), let navn = tekst(id, kAudioObjectPropertyName) else { continue }
      // Sammensatte enheter som systemet lager selv, er bare støy i lista.
      if uid.hasPrefix("CADefaultDeviceAggregate") || navn.hasPrefix("CADefaultDeviceAggregate") { continue }
      let transport = tall(id, kAudioDevicePropertyTransportType) ?? 0
      ut.append(Lydenhet(
        uid: uid, navn: navn,
        innebygd: transport == kAudioDeviceTransportTypeBuiltIn,
        blatann: transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE))
    }
    return ut
  }

  static func id(forUID uid: String) -> AudioDeviceID? {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var cf = uid as CFString
    var enhet = AudioDeviceID(kAudioObjectUnknown)
    var storrelse = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = withUnsafeMutablePointer(to: &cf) { p in
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &adr, UInt32(MemoryLayout<CFString>.size), p, &storrelse, &enhet)
    }
    return status == noErr && enhet != kAudioObjectUnknown ? enhet : nil
  }

  /// Enheten systemet tar opp fra, når den faktisk har en inngang. Nil når Macen ikke har noen mikrofon.
  static func standardInngangID() -> AudioDeviceID? {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var id = AudioDeviceID(kAudioObjectUnknown)
    var storrelse = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &storrelse, &id) == noErr,
      id != kAudioObjectUnknown, harInngang(id)
    else { return nil }
    return id
  }

  static func standardInngang() -> Lydenhet? {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var id = AudioDeviceID(kAudioObjectUnknown)
    var storrelse = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adr, 0, nil, &storrelse, &id) == noErr,
      let uid = tekst(id, kAudioDevicePropertyDeviceUID)
    else { return nil }
    return innganger().first { $0.uid == uid }
  }

  static func harInngang(_ id: AudioDeviceID) -> Bool {
    var adr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain)
    var storrelse: UInt32 = 0
    return AudioObjectGetPropertyDataSize(id, &adr, 0, nil, &storrelse) == noErr && storrelse > 0
  }

  private static func tekst(_ id: AudioDeviceID, _ velger: AudioObjectPropertySelector) -> String? {
    var adr = AudioObjectPropertyAddress(mSelector: velger, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var cf: Unmanaged<CFString>?
    var storrelse = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &storrelse, &cf) == noErr, let v = cf else { return nil }
    return v.takeRetainedValue() as String
  }

  private static func tall(_ id: AudioDeviceID, _ velger: AudioObjectPropertySelector) -> UInt32? {
    var adr = AudioObjectPropertyAddress(mSelector: velger, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var v: UInt32 = 0
    var storrelse = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(id, &adr, 0, nil, &storrelse, &v) == noErr else { return nil }
    return v
  }
}

enum Opptaksfeil: Error, LocalizedError {
  case ingenMikrofon
  case kunneIkkeStarte(String)

  var errorDescription: String? {
    switch self {
    case .ingenMikrofon: return t("Fant ingen mikrofon. Koble til en mikrofon eller AirPods.")
    case .kunneIkkeStarte(let s): return t("Kunne ikke starte opptaket: \(s)")
    }
  }
}

final class Opptaker: @unchecked Sendable {
  private var motor: AVAudioEngine?
  private var konverter: AVAudioConverter?
  private var endring: NSObjectProtocol?
  private let las = NSLock()
  private var prover: [Float] = []
  private var nivaa: Float = 0
  private var aktiv = false
  private let ut = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Talemotor.rate), channels: 1, interleaved: false)!

  var tarOpp: Bool { las.lock(); defer { las.unlock() }; return aktiv }

  /// Til tester: lyd (16 kHz) som spilles inn i opptakeren i sanntid i stedet for mikrofonen.
  /// Den leveres i 48 kHz-buffere og går gjennom samme omforming og nivåmåling som mikrofonlyd.
  var testlyd: [Float]?
  private var testkilde: DispatchSourceTimer?

  /// Hvor lang tid siste oppstart tok: til lydmotoren gikk, og til den første lyden kom (sekunder).
  private(set) var oppstart: (motor: Double, startet: Double, forsteLyd: Double?) = (0, 0, nil)
  private var startTid = Date()

  /// Antall punktprøver tatt opp så langt (16 kHz).
  var antall: Int { las.lock(); defer { las.unlock() }; return prover.count }

  /// Lydnivå akkurat nå, 0–1, til bølgene i overlayet.
  var lydnivaa: Float { las.lock(); defer { las.unlock() }; return nivaa }

  /// Henter det som er tatt opp siden sist og tømmer bufferen (til lange opptak som møter).
  func hentOgTom() -> [Float] {
    las.lock(); defer { las.unlock() }
    let p = prover
    prover.removeAll(keepingCapacity: true)
    return p
  }

  /// Et utsnitt av det som er tatt opp.
  func utsnitt(fra: Int, til: Int? = nil) -> [Float] {
    las.lock(); defer { las.unlock() }
    let b = min(til ?? prover.count, prover.count)
    let a = max(0, min(fra, b))
    return Array(prover[a..<b])
  }

  func start(enhetUID: String) throws {
    stopp()
    let t0 = Date()
    las.lock()
    startTid = t0
    oppstart = (0, 0, nil)
    las.unlock()
    if let lyd = testlyd {
      try startTest(lyd)
      return
    }
    // Finn mikrofonen før lydmotoren røres. Har Macen ingen inngang (en Mac mini uten mikrofon),
    // kan AVAudioEngine likevel melde et format som ser gyldig ut, og så kaste et
    // Objective-C-unntak ved oppstart som stopper hele appen. Den valgte mikrofonen brukes når
    // den finnes, ellers systemets.
    let valgt = enhetUID.isEmpty ? nil : Lydenheter.id(forUID: enhetUID).flatMap { Lydenheter.harInngang($0) ? $0 : nil }
    if !enhetUID.isEmpty, valgt == nil { logg("Den valgte mikrofonen er ikke koblet til — bruker systemets") }
    guard let enhetID = valgt ?? Lydenheter.standardInngangID() else { throw Opptaksfeil.ingenMikrofon }

    let m = AVAudioEngine()
    let inn = m.inputNode

    if let enhet = inn.audioUnit {
      var d = enhetID
      let status = AudioUnitSetProperty(
        enhet, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d, UInt32(MemoryLayout<AudioDeviceID>.size))
      if status != noErr { logg("Kunne ikke velge mikrofon (\(status)) — bruker systemets") }
    }

    let format = inn.outputFormat(forBus: 0)
    let maskinvare = inn.inputFormat(forBus: 0)
    let motorTid = Date().timeIntervalSince(t0)
    guard format.sampleRate > 0, format.channelCount > 0, maskinvare.sampleRate > 0, maskinvare.channelCount > 0 else {
      throw Opptaksfeil.ingenMikrofon
    }

    las.lock()
    prover.removeAll(keepingCapacity: true)
    prover.reserveCapacity(Talemotor.rate * 60)
    nivaa = 0
    konverter = nil
    las.unlock()

    // Uten fast format velger lydmotoren formatet til enheten selv. Et fast format som ikke stemmer
    // med maskinvaren (AirPods og USB-mikrofoner bytter ofte format idet opptaket starter) får
    // AVAudioEngine til å kaste et Objective-C-unntak som stopper hele appen. Omformeren lages
    // i taImot ut fra bufferne som faktisk kommer.
    // Lydmotoren kan kaste Objective-C-unntak (ingen mikrofon, et format den ikke godtar).
    // FonemFang gjør dem om til en vanlig feil, så appen viser en beskjed i stedet for å stoppe.
    var startfeil: Error?
    if let unntak = FonemFang({
      inn.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
        self?.taImot(buffer)
      }
      m.prepare()
      do { try m.start() } catch { startfeil = error }
    }) {
      logg("Lydmotoren kastet et unntak ved oppstart: \(unntak)")
      _ = FonemFang { inn.removeTap(onBus: 0); m.stop() }
      throw Opptaksfeil.ingenMikrofon
    }
    if let startfeil {
      _ = FonemFang { inn.removeTap(onBus: 0) }
      throw Opptaksfeil.kunneIkkeStarte(startfeil.localizedDescription)
    }
    // Bytter lydenheten under opptaket, stopper motoren. Start den igjen så opptaket fortsetter.
    let vakt = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: m, queue: nil) { [weak m] _ in
      guard let m, !m.isRunning else { return }
      if let unntak = FonemFang({
        do { try m.start() } catch { logg("Kunne ikke starte opptaket igjen etter enhetsbytte: \(error.localizedDescription)") }
      }) { logg("Lydmotoren kastet et unntak etter enhetsbytte: \(unntak)") }
    }
    las.lock()
    endring = vakt
    motor = m
    aktiv = true
    oppstart.motor = motorTid
    oppstart.startet = Date().timeIntervalSince(t0)
    las.unlock()
  }

  /// Stopper og returnerer hele opptaket.
  @discardableResult
  func stopp() -> [Float] {
    las.lock()
    let m = motor
    let t = testkilde
    let vakt = endring
    motor = nil
    testkilde = nil
    endring = nil
    aktiv = false
    las.unlock()
    t?.cancel()
    if let vakt { NotificationCenter.default.removeObserver(vakt) }
    if let m {
      if let unntak = FonemFang({ m.inputNode.removeTap(onBus: 0); m.stop() }) { logg("Lydmotoren kastet et unntak ved stopp: \(unntak)") }
    }
    las.lock(); defer { las.unlock() }
    nivaa = 0
    return prover
  }

  /// Spiller testlyden inn i sanntid, i buffere slik mikrofonen leverer dem. Etter slutten kommer stillhet.
  private func startTest(_ lyd: [Float]) throws {
    let rate48 = 48_000.0
    guard let inn = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate48, channels: 1, interleaved: false),
      let opp = AVAudioConverter(from: ut, to: inn), let ned = AVAudioConverter(from: inn, to: ut),
      let kilde = AVAudioPCMBuffer(pcmFormat: ut, frameCapacity: AVAudioFrameCount(max(1, lyd.count))),
      let hel = AVAudioPCMBuffer(pcmFormat: inn, frameCapacity: AVAudioFrameCount(lyd.count * 3 + 4096))
    else { throw Opptaksfeil.kunneIkkeStarte("testlyd") }
    kilde.frameLength = AVAudioFrameCount(lyd.count)
    lyd.withUnsafeBufferPointer { p in
      if let b = p.baseAddress, let k = kilde.floatChannelData?[0] { k.update(from: b, count: lyd.count) }
    }
    var gitt = false
    var feil: NSError?
    opp.convert(to: hel, error: &feil) { _, status in
      if gitt {
        status.pointee = .endOfStream
        return nil
      }
      gitt = true
      status.pointee = .haveData
      return kilde
    }
    guard let alt = hel.floatChannelData?[0], hel.frameLength > 0 else { throw Opptaksfeil.kunneIkkeStarte("testlyd") }
    let antall48 = Int(hel.frameLength)

    las.lock()
    prover.removeAll(keepingCapacity: true)
    prover.reserveCapacity(Talemotor.rate * 60)
    nivaa = 0
    konverter = ned
    aktiv = true
    las.unlock()

    let ramme = 1024
    var levert = 0
    let startet = Date()
    let klokke = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "app.fonem.testlyd", qos: .userInteractive))
    klokke.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
    klokke.setEventHandler { [weak self] in
      _ = hel  // holder lyden i live så lenge klokka går
      let skalVaere = Int(Date().timeIntervalSince(startet) * rate48)
      while levert + ramme <= skalVaere {
        guard let b = AVAudioPCMBuffer(pcmFormat: inn, frameCapacity: AVAudioFrameCount(ramme)), let k = b.floatChannelData?[0] else { return }
        b.frameLength = AVAudioFrameCount(ramme)
        for i in 0..<ramme { k[i] = levert + i < antall48 ? alt[levert + i] : 0 }
        levert += ramme
        self?.taImot(b)
      }
    }
    las.lock()
    testkilde = klokke
    las.unlock()
    klokke.resume()
  }

  // Kalles på lydtråden.
  private func taImot(_ buffer: AVAudioPCMBuffer) {
    guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
    las.lock()
    var k = konverter
    las.unlock()
    // Første buffer, eller enheten har byttet format: lag en omformer som passer.
    if k == nil || k?.inputFormat != buffer.format {
      guard let ny = AVAudioConverter(from: buffer.format, to: ut) else { return }
      las.lock()
      konverter = ny
      las.unlock()
      k = ny
    }
    guard let k else { return }

    let forhold = ut.sampleRate / buffer.format.sampleRate
    let kapasitet = AVAudioFrameCount(Double(buffer.frameLength) * forhold) + 32
    guard let utBuffer = AVAudioPCMBuffer(pcmFormat: ut, frameCapacity: kapasitet) else { return }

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

    let n = Int(utBuffer.frameLength)
    var sum: Float = 0
    for i in 0..<n { sum += kanal[i] * kanal[i] }
    let rms = (sum / Float(n)).squareRoot()
    // Desibel → 0–1. −50 dB er stille, −12 dB er høy tale.
    let db = 20 * log10(max(rms, 0.000_01))
    let normert = max(0, min(1, (db + 50) / 38))

    las.lock()
    if oppstart.forsteLyd == nil { oppstart.forsteLyd = Date().timeIntervalSince(startTid) }
    prover.append(contentsOf: UnsafeBufferPointer(start: kanal, count: n))
    // Raskt opp, roligere ned — bølgene ser levende ut uten å flimre.
    nivaa = normert > nivaa ? normert : nivaa * 0.82 + normert * 0.18
    las.unlock()
  }
}

enum Lydfil {
  /// Leser en lydfil til 16 kHz mono (til tester og til «prøv på nytt»).
  static func les(_ url: URL) throws -> [Float] {
    let fil = try AVAudioFile(forReading: url)
    let ut = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Talemotor.rate), channels: 1, interleaved: false)!
    guard let inn = AVAudioPCMBuffer(pcmFormat: fil.processingFormat, frameCapacity: AVAudioFrameCount(fil.length)) else { return [] }
    try fil.read(into: inn)
    guard let k = AVAudioConverter(from: fil.processingFormat, to: ut) else { return [] }
    let kapasitet = AVAudioFrameCount(Double(inn.frameLength) * ut.sampleRate / fil.processingFormat.sampleRate) + 1024
    guard let utBuffer = AVAudioPCMBuffer(pcmFormat: ut, frameCapacity: kapasitet) else { return [] }
    var levert = false
    var feil: NSError?
    k.convert(to: utBuffer, error: &feil) { _, status in
      if levert { status.pointee = .endOfStream; return nil }
      levert = true
      status.pointee = .haveData
      return inn
    }
    if let feil { throw feil }
    guard let kanal = utBuffer.floatChannelData?[0] else { return [] }
    return Array(UnsafeBufferPointer(start: kanal, count: Int(utBuffer.frameLength)))
  }
}

extension Lydfil {
  /// Skriver 16 kHz mono som 16-bits WAV (32 kB per sekund).
  static func skriv(_ lyd: [Float], til url: URL) throws {
    var data = Data(capacity: 44 + lyd.count * 2)
    func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    let rate = UInt32(Talemotor.rate)
    data.append(contentsOf: Array("RIFF".utf8)); le32(UInt32(36 + lyd.count * 2))
    data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8)); le32(16); le16(1); le16(1); le32(rate); le32(rate * 2); le16(2); le16(16)
    data.append(contentsOf: Array("data".utf8)); le32(UInt32(lyd.count * 2))
    var hel = [Int16](repeating: 0, count: lyd.count)
    for i in 0..<lyd.count { hel[i] = Int16(max(-1, min(1, lyd[i])) * 32_767) }
    hel.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: lyd.count * 2)) }
    try data.write(to: url, options: .atomic)
  }
}

/// Opptakene som ligger igjen i 14 dager, så en diktering kan spilles av eller kjøres på nytt.
enum Opptakslager {
  static let mappe: URL = {
    let u = Stier.stotte.appendingPathComponent("Opptak", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  static func sti(_ id: String) -> URL { mappe.appendingPathComponent(id + ".wav") }
  static func finnes(_ id: String) -> Bool { FileManager.default.fileExists(atPath: sti(id).path) }

  static func lagre(_ lyd: [Float], id: String) {
    guard !lyd.isEmpty else { return }
    do { try Lydfil.skriv(lyd, til: sti(id)) } catch { logg("Kunne ikke lagre opptaket: \(error.localizedDescription)") }
  }

  static func slett(_ id: String) { try? FileManager.default.removeItem(at: sti(id)) }

  static func slettAlle() {
    for f in (try? FileManager.default.contentsOfDirectory(at: mappe, includingPropertiesForKeys: nil)) ?? [] {
      try? FileManager.default.removeItem(at: f)
    }
  }

  /// Fjerner opptak eldre enn 14 dager. Returnerer id-ene som ble fjernet.
  @discardableResult
  static func ryddGamle(dager: Int = 14) -> [String] {
    let grense = Date().addingTimeInterval(-Double(dager) * 86_400)
    var fjernet: [String] = []
    let filer = (try? FileManager.default.contentsOfDirectory(at: mappe, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for f in filer {
      let endret = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
      if endret < grense {
        try? FileManager.default.removeItem(at: f)
        fjernet.append(f.deletingPathExtension().lastPathComponent)
      }
    }
    return fjernet
  }

  static var megabyte: Double {
    let filer = (try? FileManager.default.contentsOfDirectory(at: mappe, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    let sum = filer.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    return Double(sum) / 1_048_576
  }
}
