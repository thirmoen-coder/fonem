import Foundation
import whisper

// ============================================================
//  Talemotoren: whisper.cpp med Metal, modellen holdes i minnet.
//  Alle kall går på én egen kø — konteksten tåler ikke to tråder.
// ============================================================

struct Modellinfo: Codable, Equatable {
  var id: String
  var navn: String
  var beskrivelse: String
  var filnavn: String
  var adresse: String
  var megabyte: Int
  var norsk: Bool       // trent på norsk tale (Nasjonalbiblioteket)
  var anbefalt: Bool
}

enum Modellkatalog {
  static let alle: [Modellinfo] = [
    Modellinfo(
      id: "nb-large-q5", navn: "NB-Whisper Large",  // språk: ok
      beskrivelse: t("Nasjonalbibliotekets norske modell. Best balanse mellom presisjon og fart."),
      filnavn: "nb-whisper-large-q5_0.bin",
      adresse: "https://huggingface.co/NbAiLab/nb-whisper-large/resolve/main/ggml-model-q5_0.bin",
      megabyte: 1081, norsk: true, anbefalt: true),
    Modellinfo(
      id: "nb-large", navn: "NB-Whisper Large (full)",  // språk: ok
      beskrivelse: t("Samme modell uten komprimering. Marginalt mer presis, bruker tre ganger så mye minne."),
      filnavn: "nb-whisper-large.bin",
      adresse: "https://huggingface.co/NbAiLab/nb-whisper-large/resolve/main/ggml-model.bin",
      megabyte: 3095, norsk: true, anbefalt: false),
    Modellinfo(
      id: "nb-medium-q5", navn: "NB-Whisper Medium",  // språk: ok
      beskrivelse: t("Mindre norsk modell. Raskest, litt flere feil på vanskelige ord."),
      filnavn: "nb-whisper-medium-q5_0.bin",
      adresse: "https://huggingface.co/NbAiLab/nb-whisper-medium/resolve/main/ggml-model-q5_0.bin",
      megabyte: 539, norsk: true, anbefalt: false),
    Modellinfo(
      id: "turbo-q5", navn: "Whisper Large v3 Turbo",  // språk: ok
      beskrivelse: t("OpenAIs flerspråklige modell. Velg denne for engelsk og andre språk."),
      filnavn: "whisper-large-v3-turbo-q5_0.bin",
      adresse: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin",
      megabyte: 574, norsk: false, anbefalt: false),
  ]

  static func finn(_ id: String) -> Modellinfo? { alle.first { $0.id == id } }
  static func sti(_ m: Modellinfo) -> URL { Stier.modeller.appendingPathComponent(m.filnavn) }
  static func erInstallert(_ m: Modellinfo) -> Bool {
    guard let attr = try? FileManager.default.attributesOfItem(atPath: sti(m).path),
      let storrelse = attr[.size] as? NSNumber
    else { return false }
    // En avbrutt nedlasting ligger som .del-fil, så en fil med riktig navn er hel.
    // Likevel: en fil på under 90 % av ventet størrelse er ikke brukbar.
    return storrelse.int64Value > Int64(m.megabyte) * 900_000
  }
  static var installerte: [Modellinfo] { alle.filter(erInstallert) }
}

/// Ett ord slik modellen skrev det, med hvor sikker den var (0–1, det svakeste leddet i ordet).
struct Motorord: Equatable {
  var tekst: String
  var p: Float
}

struct Transkripsjon {
  var tekst: String
  var harTale: Bool
  var lydSekunder: Double
  var brukteSekunder: Double
  var ord: [Motorord] = []
  /// Det hovedmodellen skrev før den flerspråklige fikk si sitt (nil når den ikke ble brukt).
  var norskTekst: String? = nil
  /// Det den flerspråklige modellen hørte i samme lyd.
  var stotteTekst: String? = nil
  var stotteOrd: [Motorord] = []
}

enum Motorfeil: Error, LocalizedError {
  case manglerModell(String)
  case kunneIkkeLaste(String)
  case transkriberingFeilet(Int32)

  var errorDescription: String? {
    switch self {
    case .manglerModell(let n): return t("Talemodellen «\(n)» er ikke lastet ned.")
    case .kunneIkkeLaste(let n): return t("Kunne ikke laste talemodellen «\(n)».")
    case .transkriberingFeilet(let k): return t("Transkriberingen feilet (kode \(k)).")
    }
  }
}

final class Talemotor: @unchecked Sendable {
  static let delt = Talemotor()

  private let ko = DispatchQueue(label: "app.fonem.motor", qos: .userInitiated)
  private var ctx: OpaquePointer?
  private var vad: OpaquePointer?
  private var lastetModell: String?
  /// Den flerspråklige modellen som lytter ved siden av den norske (se Sprakflett).
  private var stotteCtx: OpaquePointer?
  private var lastetStotte: String?
  private var sistBrukt = Date()
  private let avbrytFlagg: UnsafeMutablePointer<Bool>
  private var frigjorTimer: DispatchSourceTimer?

  /// 16 000 punktprøver per sekund, mono.
  static let rate = 16_000

  private init() {
    avbrytFlagg = .allocate(capacity: 1)
    avbrytFlagg.initialize(to: false)
    // Motoren er pratsom på stderr. Slipp bare gjennom feil.
    whisper_log_set({ nivaa, tekst, _ in
      guard nivaa == GGML_LOG_LEVEL_ERROR, let tekst else { return }
      // Rammeverket leter alltid etter en Core ML-utgave først. Den finnes ikke, og det er meningen.
      if strstr(tekst, "Core ML") != nil { return }  // språk: ok
      FileHandle.standardError.write(Data(bytes: tekst, count: strlen(tekst)))
    }, nil)
  }

  // Leses fra hovedtråden uten å vente på køen (den kan være opptatt i flere sekunder).
  private let statuslas = NSLock()
  private var lastetNa: String?
  var lastetID: String? { statuslas.lock(); defer { statuslas.unlock() }; return lastetNa }
  var erLastet: Bool { lastetID != nil }
  private func settStatus(_ id: String?) { statuslas.lock(); lastetNa = id; statuslas.unlock() }

  /// Som `transkriber`, men uten å blokkere tråden som spør.
  func transkriberAsynk(_ lyd: [Float], modell: String, sprak: String, ledetekst: String, straler: Int = 5, stotte: String? = nil) async throws -> Transkripsjon {
    try await withCheckedThrowingContinuation { fortsett in
      DispatchQueue.global(qos: .userInitiated).async {
        do { fortsett.resume(returning: try self.transkriber(lyd, modell: modell, sprak: sprak, ledetekst: ledetekst, straler: straler, stotte: stotte)) }
        catch { fortsett.resume(throwing: error) }
      }
    }
  }

  /// Laster modellen i bakgrunnen (gjør ingenting hvis den alt er inne).
  func varmOpp(_ id: String, stotte: String? = nil, ferdig: (@Sendable (Error?) -> Void)? = nil) {
    ko.async {
      do {
        try self.sikreLastet(id)
        self.sikreStotte(stotte)
        ferdig?(nil)
      } catch { ferdig?(error) }
    }
  }

  func frigjor() {
    ko.async { self.frigjorUtenKo() }
  }

  /// Slipper bare den flerspråklige modellen (brukeren har slått av engelske ord).
  func slippStotte() {
    ko.async {
      if let s = self.stotteCtx { whisper_free(s) }
      self.stotteCtx = nil
      self.lastetStotte = nil
    }
  }

  /// Frigjør alt før appen avslutter. Uten dette stopper Metal-laget
  /// avslutningen med en feilmelding om ressurser som fortsatt er i bruk.
  func avslutt() {
    ko.sync {
      frigjorTimer?.cancel()
      frigjorTimer = nil
      frigjorUtenKo()
      if let v = vad { whisper_vad_free(v) }
      vad = nil
    }
  }

  /// Slipper modellen ut av minnet etter en stund uten bruk.
  func settFrigjoring(etterMinutter min: Int) {
    ko.async { [self] in
      self.frigjorTimer?.cancel()
      self.frigjorTimer = nil
      guard min > 0 else { return }
      let t = DispatchSource.makeTimerSource(queue: self.ko)
      t.schedule(deadline: .now() + 60, repeating: 60)
      t.setEventHandler { [weak self] in
        guard let self, self.ctx != nil || self.stotteCtx != nil else { return }
        if Date().timeIntervalSince(self.sistBrukt) > Double(min) * 60 {
          logg("Frigjør talemodellen etter \(min) min uten bruk")
          self.frigjorUtenKo()
        }
      }
      t.resume()
      self.frigjorTimer = t
    }
  }

  /// Ber en pågående transkribering om å stanse.
  func avbryt() { avbrytFlagg.pointee = true }

  /// Transkriberer lyd (16 kHz mono). Blokkerer til den er ferdig.
  /// Med `stotte` lytter en flerspråklig modell på samme lyd, og engelske ord
  /// den norske modellen ikke fikk til, hentes derfra (se Sprakflett).
  func transkriber(
    _ lyd: [Float], modell: String, sprak: String, ledetekst: String, straler: Int = 5, stotte: String? = nil
  ) throws -> Transkripsjon {
    try ko.sync {
      let start = Date()
      try sikreLastet(modell)
      sistBrukt = Date()
      avbrytFlagg.pointee = false
      let lydSek = Double(lyd.count) / Double(Self.rate)
      func tom() -> Transkripsjon {
        Transkripsjon(tekst: "", harTale: false, lydSekunder: lydSek, brukteSekunder: Date().timeIntervalSince(start))
      }

      // 1) Finn talen. Uten tale skal modellen ikke få gjette (den dikter
      //    opp «Takk for at du så på» av stillhet).
      guard let tale = bareTale(lyd) else { return tom() }

      // 2) Modellen vil ha minst ett sekund.
      var inn = tale
      let minst = Int(Double(Self.rate) * 1.2)
      if inn.count < minst { inn.append(contentsOf: [Float](repeating: 0, count: minst - inn.count)) }

      // 3) Kjør.
      guard let c = ctx, let hoved = try kjor(c, inn, sprak: sprak, ledetekst: ledetekst, straler: straler) else { return tom() }
      var ut = Transkripsjon(
        tekst: hoved.tekst, harTale: !hoved.tekst.isEmpty, lydSekunder: lydSek,
        brukteSekunder: 0, ord: hoved.ord)

      // 4) Andre mening om engelske ord: en flerspråklig modell hører på samme lyd (se Sprakflett).
      //    Den spørres bare når den norske teksten har et ord som kan trenge det, så ren norsk
      //    diktering går like fort som før. Feiler den, står den norske teksten som den er.
      if ut.harTale, let stotte, stotte != modell, Sprakflett.alltidSpor || Sprakflett.kanTrengeHjelp(hoved.ord), let s = sikreStotte(stotte),
        let annen = try? kjor(s, inn, sprak: sprak, ledetekst: ledetekst, straler: straler), !avbrytFlagg.pointee
      {
        ut.norskTekst = hoved.tekst
        ut.stotteTekst = annen.tekst
        ut.stotteOrd = annen.ord
        let flettet = Sprakflett.flett(norsk: hoved.ord, stotte: annen.ord)
        if flettet.byttet > 0 { ut.tekst = flettet.tekst }
      }
      if avbrytFlagg.pointee { return tom() }
      sistBrukt = Date()
      ut.brukteSekunder = Date().timeIntervalSince(start)
      return ut
    }
  }

  // MARK: Internt (kalles bare på køen)

  /// Én gjennomkjøring av lyden i én modell. nil = avbrutt underveis.
  private func kjor(
    _ c: OpaquePointer, _ inn: [Float], sprak: String, ledetekst: String, straler: Int
  ) throws -> (tekst: String, ord: [Motorord])? {
    var p = whisper_full_default_params(straler > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
    p.n_threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2)))
    p.beam_search.beam_size = Int32(max(1, straler))
    p.greedy.best_of = 1
    p.print_special = false
    p.print_progress = false
    p.print_realtime = false
    p.print_timestamps = false
    p.translate = false
    p.no_context = true
    p.no_timestamps = false
    p.single_segment = false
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
    p.abort_callback_user_data = UnsafeMutableRawPointer(avbrytFlagg)

    // Et ukjent valg (en hånd-redigert innstillingsfil) faller tilbake på at modellen kjenner igjen språket selv.
    let kode = Talesprak.erGyldig(sprak) ? sprak : Talesprak.auto
    let resultat: Int32 = kode.withCString { cSprak in
      ledetekst.withCString { cLedetekst in
        p.language = cSprak
        p.initial_prompt = ledetekst.isEmpty ? nil : cLedetekst
        return inn.withUnsafeBufferPointer { buf in
          whisper_full(c, p, buf.baseAddress, Int32(buf.count))
        }
      }
    }
    if avbrytFlagg.pointee { return nil }
    guard resultat == 0 else { throw Motorfeil.transkriberingFeilet(resultat) }

    var biter: [String] = []
    // Ordene bygges av rå byte: ett tegn (æ, ø, å) kan være delt på to ledd.
    var ord: [Motorord] = []
    var bygger: [UInt8] = []
    var svakest: Float = 1
    func avslutt() {
      if !bygger.isEmpty { ord.append(Motorord(tekst: String(decoding: bygger, as: UTF8.self), p: svakest)) }
      bygger = []
      svakest = 1
    }
    let slutt = whisper_token_eot(c)
    let n = whisper_full_n_segments(c)
    for i in 0..<n {
      guard let tekst = whisper_full_get_segment_text(c, i) else { continue }
      // En del modellen selv mener er stillhet, er nesten alltid oppdiktet.
      if whisper_full_get_segment_no_speech_prob(c, i) > 0.85 && n > 1 { continue }
      biter.append(String(cString: tekst))
      for j in 0..<whisper_full_n_tokens(c, i) {
        guard whisper_full_get_token_id(c, i, j) < slutt, let t = whisper_full_get_token_text(c, i, j) else { continue }
        let sikker = whisper_full_get_token_p(c, i, j)
        var k = 0
        while t[k] != 0 {
          let b = UInt8(bitPattern: t[k])
          if b == 0x20 || b == 0x0A || b == 0x09 {
            avslutt()
          } else {
            bygger.append(b)
            svakest = min(svakest, sikker)
          }
          k += 1
        }
      }
    }
    avslutt()
    return (biter.joined().trimmingCharacters(in: .whitespacesAndNewlines), ord)
  }

  /// Laster den flerspråklige modellen ved siden av hovedmodellen. Finnes den ikke, går alt som før.
  @discardableResult
  private func sikreStotte(_ id: String?) -> OpaquePointer? {
    guard let id, id != lastetModell else { return nil }
    if let s = stotteCtx, lastetStotte == id { return s }
    guard let m = Modellkatalog.finn(id), Modellkatalog.erInstallert(m) else { return nil }
    if let s = stotteCtx { whisper_free(s) }
    stotteCtx = nil
    lastetStotte = nil
    var cp = whisper_context_default_params()
    cp.use_gpu = true
    cp.flash_attn = true
    let t0 = Date()
    guard let ny = whisper_init_from_file_with_params(Modellkatalog.sti(m).path, cp) else {
      logg("Kunne ikke laste støttemodellen \(m.navn)")
      return nil
    }
    stotteCtx = ny
    lastetStotte = id
    logg(String(format: "Lastet %@ (for engelske ord) på %.2f s", m.navn, Date().timeIntervalSince(t0)))
    return ny
  }

  private func sikreLastet(_ id: String) throws {
    if ctx != nil, lastetModell == id { return }
    guard let m = Modellkatalog.finn(id) else { throw Motorfeil.manglerModell(id) }
    guard Modellkatalog.erInstallert(m) else { throw Motorfeil.manglerModell(m.navn) }
    frigjorUtenKo()
    var cp = whisper_context_default_params()
    cp.use_gpu = true
    cp.flash_attn = true
    let t0 = Date()
    guard let ny = whisper_init_from_file_with_params(Modellkatalog.sti(m).path, cp) else {
      throw Motorfeil.kunneIkkeLaste(m.navn)
    }
    ctx = ny
    lastetModell = id
    settStatus(id)
    sistBrukt = Date()
    logg(String(format: "Lastet %@ på %.2f s", m.navn, Date().timeIntervalSince(t0)))
  }

  private func frigjorUtenKo() {
    if let c = ctx { whisper_free(c) }
    ctx = nil
    lastetModell = nil
    if let s = stotteCtx { whisper_free(s) }
    stotteCtx = nil
    lastetStotte = nil
    settStatus(nil)
  }

  private func sikreVad() -> OpaquePointer? {
    if let v = vad { return v }
    let sti = Stier.vadModell.path
    guard FileManager.default.fileExists(atPath: sti) else {
      logg("Fant ikke VAD-modellen på \(sti) — bruker lydnivå i stedet")
      return nil
    }
    var vp = whisper_vad_default_context_params()
    vp.n_threads = 2
    vp.use_gpu = false
    vad = whisper_vad_init_from_file_with_params(sti, vp)
    return vad
  }

  /// Klipper bort stillhet før, etter og i lange pauser. Returnerer nil når
  /// opptaket ikke inneholder tale.
  private func bareTale(_ lyd: [Float]) -> [Float]? {
    guard lyd.count > Self.rate / 10 else { return nil }
    guard let v = sikreVad() else { return Lydnivaa.harLyd(lyd) ? lyd : nil }

    var vp = whisper_vad_default_params()
    vp.threshold = 0.45
    vp.min_speech_duration_ms = 120
    vp.min_silence_duration_ms = 250
    vp.max_speech_duration_s = Float.greatestFiniteMagnitude
    vp.speech_pad_ms = 30
    vp.samples_overlap = 0.1

    guard let seg = lyd.withUnsafeBufferPointer({ buf in
      whisper_vad_segments_from_samples(v, vp, buf.baseAddress, Int32(buf.count))
    }) else { return Lydnivaa.harLyd(lyd) ? lyd : nil }
    defer { whisper_vad_free_segments(seg) }

    let n = whisper_vad_segments_n_segments(seg)
    guard n > 0 else { return nil }

    // Tidene kommer i hundredels sekunder.
    var omraader: [(Int, Int)] = []
    for i in 0..<n {
      let a = Int(Double(whisper_vad_segments_get_segment_t0(seg, i)) / 100 * Double(Self.rate))
      let b = Int(Double(whisper_vad_segments_get_segment_t1(seg, i)) / 100 * Double(Self.rate))
      let fra = max(0, min(a, lyd.count)), til = max(0, min(b, lyd.count))
      if til > fra { omraader.append((fra, til)) }
    }
    guard !omraader.isEmpty else { return nil }

    // Litt luft rundt hver del, og behold korte pauser som de er (de bærer
    // setningsrytmen). Lange pauser kortes ned til et halvt sekund.
    let luft = Self.rate * 20 / 100          // 0,20 s
    let maksPause = Self.rate / 2            // 0,50 s
    var ut: [Float] = []
    ut.reserveCapacity(lyd.count)
    var forrigeSlutt: Int? = nil
    for (fra, til) in omraader {
      let start = max(forrigeSlutt ?? 0, fra - luft)
      if let fs = forrigeSlutt {
        let pause = start - fs
        if pause > 0 {
          let behold = min(pause, maksPause)
          ut.append(contentsOf: lyd[fs..<(fs + behold)])
        }
      }
      let slutt = min(lyd.count, til + luft)
      ut.append(contentsOf: lyd[start..<slutt])
      forrigeSlutt = slutt
    }
    return ut.isEmpty ? nil : ut
  }
}

enum Lydnivaa {
  /// Kvadratisk middelverdi for et utsnitt.
  static func rms(_ p: ArraySlice<Float>) -> Float {
    guard !p.isEmpty else { return 0 }
    var sum: Float = 0
    for x in p { sum += x * x }
    return (sum / Float(p.count)).squareRoot()
  }

  /// Grov sjekk uten VAD: finnes det noe som ligner tale?
  static func harLyd(_ lyd: [Float]) -> Bool {
    let ramme = Talemotor.rate / 50
    var hoye = 0
    var i = 0
    while i + ramme <= lyd.count {
      if rms(lyd[i..<(i + ramme)]) > 0.012 { hoye += 1 }
      i += ramme
    }
    return hoye >= 6
  }
}
