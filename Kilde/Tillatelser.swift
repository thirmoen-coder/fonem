import AVFoundation
import AppKit
import ApplicationServices
import ServiceManagement

// ============================================================
//  Det macOS må gi appen lov til: mikrofon (høre) og
//  tilgjengelighet (se hurtigtasten og lime inn teksten).
// ============================================================

enum Tillatelser {

  static var mikrofon: String {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: return "gitt"
    case .denied, .restricted: return "nektet"
    case .notDetermined: return "ikke-spurt"
    @unknown default: return "ikke-spurt"
    }
  }

  static var harMikrofon: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

  /// Sant når skjermen er låst. Da skal ingenting tas opp eller limes inn.
  static var skjermLaast: Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any], let v = d["CGSSessionScreenIsLocked"] else { return false }
    return (v as? Bool) ?? ((v as? Int) == 1)
  }

  static var harTilgjengelighet: Bool { AXIsProcessTrusted() }

  /// Spør om mikrofon. Er det alt nektet, åpnes Systeminnstillinger i stedet.
  static func beOmMikrofon(_ ferdig: @escaping (Bool) -> Void) {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: ferdig(true)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { ferdig(ok) } }
    default:
      apne(.mikrofon)
      ferdig(false)
    }
  }

  /// Viser systemets spørsmål om tilgjengelighet (første gang) og åpner riktig side i Systeminnstillinger.
  static func beOmTilgjengelighet() {
    let valg = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    if !AXIsProcessTrustedWithOptions(valg) { apne(.tilgjengelighet) }
  }

  /// macOS husker hvilken utgave av appen som fikk Tilgjengelighet. Etter en oppdatering kan bryteren
  /// stå på i Systeminnstillinger uten at den gjelder utgaven som kjører, og da hjelper det ikke å slå
  /// den av og på. Oppføringen må fjernes og legges inn på nytt. Dette gjør det, bare for Fonem,
  /// og spør deretter på nytt. Rører ingenting under testing (FONEM_DATA).
  static func nullstillTilgjengelighet() {
    guard ProcessInfo.processInfo.environment["FONEM_DATA"] == nil, let bunt = Bundle.main.bundleIdentifier else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
    p.arguments = ["reset", "Accessibility", bunt]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.terminationHandler = { _ in DispatchQueue.main.async { beOmTilgjengelighet() } }
    do { try p.run() } catch { beOmTilgjengelighet() }
  }

  enum Side { case mikrofon, tilgjengelighet, tastatur, lyd }

  static func apne(_ side: Side) {
    let adresse: String
    switch side {
    case .mikrofon: adresse = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    case .tilgjengelighet: adresse = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    case .tastatur: adresse = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
    case .lyd: adresse = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
    }
    if let u = URL(string: adresse) { NSWorkspace.shared.open(u) }
  }

  /// Hva macOS gjør når 🌐/fn trykkes alene: 0 ingenting, 1 bytt inndatakilde, 2 emoji, 3 diktering.
  /// nil = aldri endret (systemets standard, som kan vise emoji-velgeren).
  static var fnBruk: Int? {
    UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int
  }

  /// Setter «Trykk 🌐-tasten for å» i macOS. nil fjerner valget (systemets standard).
  /// Apper som kjører leser valget på nytt når varselet under sendes, så det virker med en gang, uten utlogging.
  @discardableResult
  static func settFnBruk(_ verdi: Int?) -> Bool {
    let domene = "com.apple.HIToolbox" as CFString
    CFPreferencesSetValue("AppleFnUsageType" as CFString, verdi.map { $0 as CFNumber }, domene, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    let ok = CFPreferencesSynchronize(domene, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    DistributedNotificationCenter.default().postNotificationName(
      .init("AppleKeyboardPreferencesFnKeySettingChangedNotification"), object: nil, userInfo: nil, deliverImmediately: true)
    return ok && fnBruk == verdi
  }

  /// Andre dikteringsapper som lytter på de samme tastene og vil starte samtidig.
  static var konkurrenter: [String] {
    let kjente = ["com.electron.wispr-flow": "Wispr Flow", "com.superduper.superwhisper": "Superwhisper", "com.prakashjoshipax.VoiceInk": "VoiceInk"]  // språk: ok
    var funnet: [String] = []
    for app in NSWorkspace.shared.runningApplications {
      if let id = app.bundleIdentifier, let navn = kjente[id] { funnet.append(navn) }
      else if let navn = app.localizedName, navn == "Wispr Flow", !funnet.contains(navn) { funnet.append(navn) }  // språk: ok
    }
    return Array(Set(funnet)).sorted()
  }

  // MARK: Start ved innlogging

  static var starterVedInnlogging: Bool { SMAppService.mainApp.status == .enabled }

  @discardableResult
  static func settStartVedInnlogging(_ paa: Bool) -> Bool {
    do {
      if paa { if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() } }
      else { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } }
      return true
    } catch {
      logg("Start ved innlogging: \(error.localizedDescription)")
      return false
    }
  }
}

// ============================================================
//  Emojisperren. macOS åpner emojivelgeren når fn (🌐) trykkes
//  alene, og det kan ikke stoppes ved å fange tastetrykket.
//  Wispr Flow ber brukeren sette «Trykk 🌐-tasten for å» til
//  «Ikke gjør noe». Fonem gjør det samme valget selv når fn er
//  hurtigtasten og sperren er på, og setter det tilbake når
//  sperren slås av eller en annen tast velges.
// ============================================================

enum Fnsperre {
  enum Grep: Equatable {
    case ingen
    case sperr(husk: Int)     // sett «Ikke gjør noe», og husk hva som sto der (-1 = ikke satt)
    case tilbake(til: Int)    // sett tilbake det som sto der før Fonem endret (-1 = fjern valget)
    case glem                 // brukeren har endret valget selv i mellomtiden: ikke rør det
  }

  /// naa: macOS-valget akkurat nå (nil = ikke satt). husket: det Fonem så før den endret (nil = Fonem har ikke endret noe).
  static func grep(vilSperre: Bool, naa: Int?, husket: Int?) -> Grep {
    if vilSperre {
      if naa == 0 { return .ingen }
      return .sperr(husk: husket ?? (naa ?? -1))
    }
    guard let husket else { return .ingen }
    return naa == 0 ? .tilbake(til: husket) : .glem
  }

  static let nokkel = "fnBrukHusket"
  private static var husket: Int? {
    get { UserDefaults.standard.object(forKey: nokkel) as? Int }
    set { if let newValue { UserDefaults.standard.set(newValue, forKey: nokkel) } else { UserDefaults.standard.removeObject(forKey: nokkel) } }
  }

  /// Har Fonem selv slått av emojivelgeren på denne Macen?
  static var sattAvAppen: Bool { husket != nil && Tillatelser.fnBruk == 0 }

  /// Kalles ved start og hver gang innstillingene endres. Rører aldri systemet under testing.
  static func bruk(_ i: Innstillinger) {
    guard ProcessInfo.processInfo.environment["FONEM_DATA"] == nil else { return }
    utfor(i)
  }

  static func utfor(_ i: Innstillinger) {
    switch grep(vilSperre: i.hurtigtast == .fn && i.sperrEmoji, naa: Tillatelser.fnBruk, husket: husket) {
    case .ingen: break
    case .sperr(let husk):
      if Tillatelser.settFnBruk(0) {
        husket = husk
        logg("Emojivelgeren på fn er slått av i macOS (var \(husk)).")
      } else {
        logg("Klarte ikke å slå av emojivelgeren på fn.")
      }
    case .tilbake(let til):
      Tillatelser.settFnBruk(til < 0 ? nil : til)
      husket = nil
      logg("fn-valget i macOS er satt tilbake (\(til)).")
    case .glem: husket = nil
    }
  }
}
