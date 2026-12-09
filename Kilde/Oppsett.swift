import Foundation

// ============================================================
//  Stier, innstillinger og enkel JSON-lagring.
//  Alt ligger i ~/Library/Application Support/Fonem/ — ingenting
//  forlater maskinen.
// ============================================================

enum App {
  static let navn = "Fonem"
  static let buntID = "app.fonem.Fonem"
  static var versjon: String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
  }
}

enum Stier {
  static let stotte: URL = {
    // Under utvikling kan FONEM_DATA peke til en egen mappe, så ekte data ikke røres.
    if let s = ProcessInfo.processInfo.environment["FONEM_DATA"], !s.isEmpty {
      let u = URL(fileURLWithPath: s, isDirectory: true)
      try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
      return u
    }
    // Het appen «Tale» på denne Macen før, følger dataene med hit (se Flytting.swift).
    Flytting.vedOppstart()
    let rot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let u = rot.appendingPathComponent(App.navn, isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  static let modeller: URL = {
    let u = stotte.appendingPathComponent("Modeller", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  static func fil(_ navn: String) -> URL { stotte.appendingPathComponent(navn) }

  /// Ressursmappen i appbunten. Under utvikling kan FONEM_RESSURSER peke et annet sted.
  static let ressurser: URL = {
    if let s = ProcessInfo.processInfo.environment["FONEM_RESSURSER"], !s.isEmpty {
      return URL(fileURLWithPath: s, isDirectory: true)
    }
    return Bundle.main.resourceURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  }()

  static var vadModell: URL { ressurser.appendingPathComponent("ggml-silero-v6.2.0.bin") }
}

/// Skriver til stderr (syns i Konsoll og i testkjøringer).
func logg(_ s: @autoclosure () -> String) {
  FileHandle.standardError.write(("[Fonem] " + s() + "\n").data(using: .utf8)!)
}

// MARK: - Innstillinger

/// Hvor på skjermen pillen står.
enum Pilleplass: String, Codable, CaseIterable {
  case nede, oppe, venstre, hoyre

  var navn: String {
    switch self {
    case .nede: return t("Nederst")
    case .oppe: return t("Øverst")
    case .venstre: return t("Venstre kant")
    case .hoyre: return t("Høyre kant")
    }
  }
  var paaSiden: Bool { self == .venstre || self == .hoyre }
}

/// Hvordan teksten skal ryddes etter transkribering.
enum Ryddenivaa: String, Codable, CaseIterable {
  case av      // nøyaktig det modellen hørte
  case lett    // regler: fyllord, mellomrom, talekommandoer
  case smart   // regler + språkmodellen på maskinen (selvrettelser, lister)
}

/// Tonen i teksten, per type app.
enum Stil: String, Codable, CaseIterable {
  case formell      // Stor forbokstav og full tegnsetting.
  case uformell     // Stor forbokstav, lettere tegnsetting (ikke punktum til slutt i korte meldinger).
  case veldigUformell = "veldig-uformell"  // små bokstaver, nesten ingen tegnsetting
}

/// Hvilken tast som holdes inne for å diktere.
enum Hurtigtastvalg: String, Codable, CaseIterable {
  case fn
  case hoyreOption = "hoyre-option"
  case hoyreKommando = "hoyre-kommando"
  case kontrollOption = "kontroll-option"
  case egendefinert
}

struct Innstillinger: Codable, Equatable {
  /// Innstillingene en ny installasjon starter med: talespråk og talemodell følger språket Macen står på.
  /// Norsk Mac: norsk og Nasjonalbibliotekets modell. Ellers Macens språk og den flerspråklige modellen.
  static func forNyInstallasjon() -> Innstillinger {
    var i = Innstillinger()
    let miljo = ProcessInfo.processInfo.environment
    // Testkjøringer med egne data starter norsk, så de gir samme svar på alle maskiner (FONEM_SPRAK=en ber om engelsk).
    let sprak = miljo["FONEM_SPRAK"] == "en" ? "en" : miljo["FONEM_SPRAK"] == "nb" || miljo["FONEM_DATA"] != nil ? "no" : Talesprak.systemets
    i.sprak = sprak
    i.modell = Talesprak.anbefaltModell(sprak)
    return i
  }

  var hurtigtast: Hurtigtastvalg = .fn
  /// Egendefinert kombinasjon: tastekode (-1 = bare modifikatorer) og modifikatorflagg.
  var egenTastekode: Int = -1
  var egneModifikatorer: UInt64 = 0
  var egenVisning: String = ""

  var sprak: String = "no"                 // «auto» eller en av kodene i Talesprak.alle (no, nn, en, de …)
  var modell: String = "nb-large-q5"
  var rydding: Ryddenivaa = .smart
  var talekommandoer: Bool = true          // «ny linje», «nytt avsnitt»
  var fjernFyllord: Bool = true
  var avsnitt: Bool = true                 // del lange dikteringer i avsnitt (ordene endres aldri)
  var oppdagSamtaler: Bool = true          // spør om møtenotat når en samtale starter
  var sperrEmoji: Bool = true              // fn som hurtigtast: stopp trykket før macOS åpner emojivelgeren

  var stilPersonlig: Stil = .uformell
  var stilJobb: Stil = .uformell
  var stilEpost: Stil = .formell
  var stilAnnet: Stil = .formell

  var lyder: Bool = true
  var lydstyrke: Double = 0.6
  var dempMedier: Bool = false
  var mikrofon: String = ""                // enhets-UID, tom = systemets valg
  var visPilleAlltid: Bool = true
  var pilleplass: Pilleplass = .nede       // hvor på skjermen pillen står
  var startVedInnlogging: Bool = false
  var lagreHistorikk: Bool = true
  var mellomromEtter: Bool = true          // legg til mellomrom etter innlimt tekst
  var frigjorModellEtterMin: Int = 20      // 0 = behold alltid i minnet
  var bakgrunn: String = "dis"
  var innforingFerdig: Bool = false
  var kommandomodus: Bool = false          // eksperimentelt: hold hurtigtast + ⌃ og si hva som skal gjøres
  var trykkEnter: Bool = false             // eksperimentelt: «trykk enter» til slutt sender meldingen
  var lagreLyd: Bool = true                // behold opptaket i 14 dager (for «prøv på nytt»)
  var notatblokk: Bool = true              // ⌥ S henter fram et flytende notat
  var finpuss: Bool = false                // eksperimentelt: ⌥ 1 retter skrivefeil og tegnsetting i markert tekst
  var laerOrd: Bool = true                 // foreslå ord til ordboka når du retter en diktering
  var engelskeOrd: Bool = true             // en flerspråklig modell lytter ved siden av og retter engelske ord i norsk tale
  var appsprak: String = "system"          // språket i grensesnittet: system, nb eller en (gjelder fra neste oppstart)

  init() {}

  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    let s = Innstillinger()
    func les<T: Decodable>(_ k: CodingKeys, _ std: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? std }
    hurtigtast = les(.hurtigtast, s.hurtigtast)
    egenTastekode = les(.egenTastekode, s.egenTastekode)
    egneModifikatorer = les(.egneModifikatorer, s.egneModifikatorer)
    egenVisning = les(.egenVisning, s.egenVisning)
    sprak = les(.sprak, s.sprak)
    modell = les(.modell, s.modell)
    rydding = les(.rydding, s.rydding)
    talekommandoer = les(.talekommandoer, s.talekommandoer)
    fjernFyllord = les(.fjernFyllord, s.fjernFyllord)
    avsnitt = les(.avsnitt, s.avsnitt)
    oppdagSamtaler = les(.oppdagSamtaler, s.oppdagSamtaler)
    sperrEmoji = les(.sperrEmoji, s.sperrEmoji)
    stilPersonlig = les(.stilPersonlig, s.stilPersonlig)
    stilJobb = les(.stilJobb, s.stilJobb)
    stilEpost = les(.stilEpost, s.stilEpost)
    stilAnnet = les(.stilAnnet, s.stilAnnet)
    lyder = les(.lyder, s.lyder)
    lydstyrke = les(.lydstyrke, s.lydstyrke)
    dempMedier = les(.dempMedier, s.dempMedier)
    mikrofon = les(.mikrofon, s.mikrofon)
    visPilleAlltid = les(.visPilleAlltid, s.visPilleAlltid)
    pilleplass = les(.pilleplass, s.pilleplass)
    startVedInnlogging = les(.startVedInnlogging, s.startVedInnlogging)
    lagreHistorikk = les(.lagreHistorikk, s.lagreHistorikk)
    mellomromEtter = les(.mellomromEtter, s.mellomromEtter)
    frigjorModellEtterMin = les(.frigjorModellEtterMin, s.frigjorModellEtterMin)
    bakgrunn = les(.bakgrunn, s.bakgrunn)
    innforingFerdig = les(.innforingFerdig, s.innforingFerdig)
    kommandomodus = les(.kommandomodus, s.kommandomodus)
    trykkEnter = les(.trykkEnter, s.trykkEnter)
    lagreLyd = les(.lagreLyd, s.lagreLyd)
    notatblokk = les(.notatblokk, s.notatblokk)
    finpuss = les(.finpuss, s.finpuss)
    laerOrd = les(.laerOrd, s.laerOrd)
    engelskeOrd = les(.engelskeOrd, s.engelskeOrd)
    appsprak = les(.appsprak, s.appsprak)
  }
}

// MARK: - JSON-lager

/// Leser og skriver én Codable-verdi til en fil. Skriving er atomisk, så et
/// krasj midt i lagringen aldri etterlater en halv fil.
final class Fillager<T: Codable> {
  private let url: URL
  private let las = NSLock()
  private var verdiLagret: T

  init(_ filnavn: String, standard: T) {
    url = Stier.fil(filnavn)
    if let data = try? Data(contentsOf: url), let v = try? JSONDecoder.lager.decode(T.self, from: data) {
      verdiLagret = v
    } else {
      verdiLagret = standard
    }
  }

  var verdi: T {
    las.lock(); defer { las.unlock() }
    return verdiLagret
  }

  /// Endrer verdien og lagrer. Returnerer den nye verdien.
  @discardableResult
  func endre(_ f: (inout T) -> Void) -> T {
    las.lock()
    f(&verdiLagret)
    let ny = verdiLagret
    las.unlock()
    lagre(ny)
    return ny
  }

  private func lagre(_ v: T) {
    do {
      let data = try JSONEncoder.lager.encode(v)
      try data.write(to: url, options: .atomic)
    } catch {
      logg("Kunne ikke lagre \(url.lastPathComponent): \(error.localizedDescription)")
    }
  }
}

extension JSONEncoder {
  static let lager: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    e.dateEncodingStrategy = .iso8601
    return e
  }()
}

extension JSONDecoder {
  static let lager: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }()
}

enum Lager {
  static let innstillinger = Fillager<Innstillinger>("innstillinger.json", standard: Innstillinger.forNyInstallasjon())
  static let ordbok = Fillager<[Ordbokoppforing]>("ordbok.json", standard: [])
  static let snarveier = Fillager<[Tekstsnarvei]>("snarveier.json", standard: [])
  static let historikk = Fillager<[Historikkrad]>("historikk.json", standard: [])
  static let statistikk = Fillager<Statistikk>("statistikk.json", standard: Statistikk())
  static let moter = Fillager<[Motenotat]>("moter.json", standard: [])
}

// MARK: - Datatyper

/// Et ord appen skal kjenne igjen. Med `erstatter` satt rettes feilhøringer
/// («klavio» → «Klaviyo»); uten hjelper ordet bare modellen å stave riktig.
struct Ordbokoppforing: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var ord: String
  var erstatter: String = ""     // kommadelt liste av feilhøringer
  var opprettet: Date = Date()
}

/// Si utløseren, få teksten.
struct Tekstsnarvei: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var utloser: String
  var tekst: String
  var opprettet: Date = Date()
}

struct Historikkrad: Codable, Equatable, Identifiable {
  var id: String = UUID().uuidString
  var tid: Date = Date()
  var tekst: String = ""     // det som ble limt inn
  var raa: String = ""       // det modellen hørte
  var app: String = ""       // appen det ble limt inn i
  var sekunder: Double = 0   // hvor lenge det ble snakket
  var ord: Int = 0
  var behandlingMs: Int = 0
  var harLyd: Bool = false   // opptaket ligger fortsatt på disk
  var kategori: String = ""
}

/// Tellere som lever videre selv om historikken slettes eller er slått av.
struct Statistikk: Codable, Equatable {
  struct Dag: Codable, Equatable {
    var ord: Int = 0
    var sekunder: Double = 0
    var antall: Int = 0
  }
  var dager: [String: Dag] = [:]     // «2026-12-07» → tall
  var apper: [String: Int] = [:]     // appnavn → ord
  var kategorier: [String: Int] = [:]

  init() {}
  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    dager = (try? c.decodeIfPresent([String: Dag].self, forKey: .dager)) ?? [:]
    apper = (try? c.decodeIfPresent([String: Int].self, forKey: .apper)) ?? [:]
    kategorier = (try? c.decodeIfPresent([String: Int].self, forKey: .kategorier)) ?? [:]
  }

  static func nokkel(_ d: Date) -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
  }
}
