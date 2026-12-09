import AppKit

// ============================================================
//  Appen het «Tale» før den ble Fonem. Første gang Fonem starter
//  på en Mac der Tale har vært i bruk, flyttes alt med: ordbok,
//  snarveier, historikk, innstillinger og modellene som er
//  lastet ned. Ingenting kopieres ut av Macen, mappen bytter
//  bare navn.
// ============================================================

enum Flytting {
  static let gammeltNavn = "Tale"
  /// Filene Tale la i mappen sin. Uten minst én av dem er en mappe som heter «Tale» noen andres.
  static let kjenteFiler = ["innstillinger.json", "ordbok.json", "snarveier.json", "historikk.json", "statistikk.json", "moter.json", "notatblokk.json"]

  /// Bunt-ID-en til den gamle appen, lest fra appen der den ligger på denne Macen.
  static var gammelBuntID: String? {
    let steder = ["/Applications", NSHomeDirectory() + "/Applications"]
    for sted in steder {
      if let id = Bundle(path: "\(sted)/\(gammeltNavn).app")?.bundleIdentifier, id.lowercased().hasSuffix(".tale") { return id }
    }
    return nil
  }
  private static let gammelFnNokkel = "fnBrukForTale"

  enum Utfall: Equatable { case ingenting, flyttet, feilet }

  /// Ble dataene flyttet i denne oppstarten?
  private(set) static var flyttetNaa = false
  private static var kjort = false
  private static let las = NSLock()

  /// Er mappen urørt, altså tom eller bare med en tom modellmappe?
  static func erUrort(_ mappe: URL, fm: FileManager = .default) -> Bool {
    guard let innhold = try? fm.contentsOfDirectory(atPath: mappe.path) else { return false }
    for navn in innhold where navn != ".DS_Store" {
      guard navn == "Modeller" else { return false }
      guard let under = try? fm.contentsOfDirectory(atPath: mappe.appendingPathComponent(navn).path) else { return false }
      if under.contains(where: { $0 != ".DS_Store" }) { return false }
    }
    return true
  }

  /// Er dette datamappen til Tale, og ikke en mappe et annet program har kalt det samme?
  static func erVaar(_ mappe: URL, fm: FileManager = .default) -> Bool {
    kjenteFiler.contains { fm.fileExists(atPath: mappe.appendingPathComponent($0).path) }
  }

  /// Skal den gamle mappen flyttes? Bare når den finnes og er vår, og den nye ikke er tatt i bruk.
  static func skalFlytte(fra gammel: URL, til ny: URL, fm: FileManager = .default) -> Bool {
    var erMappe: ObjCBool = false
    guard fm.fileExists(atPath: gammel.path, isDirectory: &erMappe), erMappe.boolValue else { return false }
    guard erVaar(gammel, fm: fm) else { return false }
    return !fm.fileExists(atPath: ny.path) || erUrort(ny, fm: fm)
  }

  /// Flytter den gamle datamappen til den nye plassen. Er den nye alt i bruk, røres ingenting.
  static func flytt(fra gammel: URL, til ny: URL, fm: FileManager = .default) -> Utfall {
    guard skalFlytte(fra: gammel, til: ny, fm: fm) else { return .ingenting }
    do {
      if fm.fileExists(atPath: ny.path) { try fm.removeItem(at: ny) }
      try fm.moveItem(at: gammel, to: ny)
      return .flyttet
    } catch {
      logg("Kunne ikke flytte dataene fra \(gammel.lastPathComponent): \(error.localizedDescription)")
      return .feilet
    }
  }

  /// Kalles før datamappen tas i bruk. Gjør ingenting under testing (FONEM_DATA).
  static func vedOppstart() {
    las.lock()
    defer { las.unlock() }
    guard !kjort else { return }
    kjort = true
    guard ProcessInfo.processInfo.environment["FONEM_DATA"] == nil else { return }

    let fm = FileManager.default
    let rot = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let gammel = rot.appendingPathComponent(gammeltNavn, isDirectory: true)
    let ny = rot.appendingPathComponent(App.navn, isDirectory: true)
    guard skalFlytte(fra: gammel, til: ny) else { return }

    // Den gamle appen må ikke skrive i mappen mens den flyttes.
    let buntID = gammelBuntID
    let gamle = buntID.map { NSRunningApplication.runningApplications(withBundleIdentifier: $0) } ?? []
    gamle.forEach { $0.terminate() }
    func lever(_ a: NSRunningApplication) -> Bool { kill(a.processIdentifier, 0) == 0 }
    var frist = Date().addingTimeInterval(6)
    while gamle.contains(where: lever), Date() < frist { usleep(100_000) }
    gamle.filter(lever).forEach { $0.forceTerminate() }
    frist = Date().addingTimeInterval(2)
    while gamle.contains(where: lever), Date() < frist { usleep(100_000) }

    guard flytt(fra: gammel, til: ny) == .flyttet else { return }
    flyttetNaa = true
    logg("Dataene fra Tale er flyttet til \(App.navn).")

    // Hadde Tale slått av emojivelgeren på fn, skal Fonem vite hva som sto der før.
    guard let buntID else { return }
    let gammelt = buntID as CFString
    if UserDefaults.standard.object(forKey: Fnsperre.nokkel) == nil,
      let verdi = CFPreferencesCopyAppValue(gammelFnNokkel as CFString, gammelt) as? Int
    {
      UserDefaults.standard.set(verdi, forKey: Fnsperre.nokkel)
      CFPreferencesSetAppValue(gammelFnNokkel as CFString, nil, gammelt)
      CFPreferencesAppSynchronize(gammelt)
    }
  }
}
