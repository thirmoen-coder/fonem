import AVFoundation
import AppKit
import ApplicationServices
import ServiceManagement

// ============================================================
//  What macOS has to allow the app: microphone (to hear) and
//  accessibility (to see the hotkey and paste the text).
// ============================================================

enum Permissions {

  static var microphone: String {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: return "gitt"
    case .denied, .restricted: return "nektet"
    case .notDetermined: return "ikke-spurt"
    @unknown default: return "ikke-spurt"
    }
  }

  static var hasMicrophone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

  /// True when the screen is locked. Then nothing should be recorded or pasted.
  static var isScreenLocked: Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any], let v = d["CGSSessionScreenIsLocked"] else { return false }
    return (v as? Bool) ?? ((v as? Int) == 1)
  }

  static var hasAccessibility: Bool { AXIsProcessTrusted() }

  /// Where other copies of Fonem lie (the same app ID, another place on the disk), shortened for display.
  /// The disk image and the Trash are left out: they are not what the user turned on.
  static var otherCopies: [String] {
    guard let id = Bundle.main.bundleIdentifier else { return [] }
    let own = Bundle.main.bundleURL.resolvingSymlinksInPath().path
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
      .map { $0.resolvingSymlinksInPath().path }
      .filter { $0 != own && !$0.contains("/.Trash/") && !$0.hasPrefix("/Volumes/") && !$0.contains("/AppTranslocation/") }
      .map { $0.hasPrefix(home) ? "~" + $0.dropFirst(home.count) : $0 }
  }

  /// Asks for the microphone. If it is already denied, System Settings opens instead.
  static func requestMicrophone(_ done: @escaping (Bool) -> Void) {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: done(true)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
    default:
      reveal(.microphone)
      done(false)
    }
  }

  /// Shows the system's accessibility prompt (the first time) and opens the right page in System Settings.
  static func requestAccessibility() {
    let choice = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    if !AXIsProcessTrustedWithOptions(choice) { reveal(.accessibility) }
  }

  /// macOS remembers which build of the app was granted Accessibility. After an update the switch can
  /// be on in System Settings without applying to the build that is running, and then turning it off
  /// and on does not help. The entry must be removed and added again. This does that, for Fonem only,
  /// and then asks again. Touches nothing during testing (FONEM_DATA).
  static func resetAccessibility() {
    guard ProcessInfo.processInfo.environment["FONEM_DATA"] == nil, let bundle = Bundle.main.bundleIdentifier else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
    p.arguments = ["reset", "Accessibility", bundle]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.terminationHandler = { _ in DispatchQueue.main.async { requestAccessibility() } }
    do { try p.run() } catch { requestAccessibility() }
  }

  /// The same, without asking again: for right before the app is replaced by a new version.
  static func forgetAccessibility() {
    guard ProcessInfo.processInfo.environment["FONEM_DATA"] == nil, let bundle = Bundle.main.bundleIdentifier else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
    p.arguments = ["reset", "Accessibility", bundle]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return }
    p.waitUntilExit()
  }

  enum Side { case microphone, accessibility, keyboard, audio }

  static func reveal(_ page: Side) {
    let address: String
    switch page {
    case .microphone: address = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    case .accessibility: address = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    case .keyboard: address = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
    case .audio: address = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
    }
    if let u = URL(string: address) { NSWorkspace.shared.open(u) }
  }

  /// What macOS does when 🌐/fn is pressed alone: 0 nothing, 1 change input source, 2 emoji, 3 dictation.
  /// nil = never changed (the system default, which can show the emoji picker).
  static var fnUsage: Int? {
    UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int
  }

  /// Sets «Trykk 🌐-tasten for å» (Press 🌐 key to) in macOS. nil removes the setting (the system default).
  /// Running apps reread the setting when the notification below is sent, so it takes effect at once, without logging out.
  @discardableResult
  static func setFnUsage(_ value: Int?) -> Bool {
    let domain = "com.apple.HIToolbox" as CFString
    CFPreferencesSetValue("AppleFnUsageType" as CFString, value.map { $0 as CFNumber }, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    let ok = CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    DistributedNotificationCenter.default().postNotificationName(
      .init("AppleKeyboardPreferencesFnKeySettingChangedNotification"), object: nil, userInfo: nil, deliverImmediately: true)
    return ok && fnUsage == value
  }

  /// Other dictation apps that listen on the same keys and want to start at the same time.
  static var competitors: [String] {
    let known = ["com.electron.wispr-flow": "Wispr Flow", "com.superduper.superwhisper": "Superwhisper", "com.prakashjoshipax.VoiceInk": "VoiceInk"]  // lang: ok
    var found: [String] = []
    for app in NSWorkspace.shared.runningApplications {
      if let id = app.bundleIdentifier, let name = known[id] { found.append(name) }
      else if let name = app.localizedName, name == "Wispr Flow", !found.contains(name) { found.append(name) }  // lang: ok
    }
    return Array(Set(found)).sorted()
  }

  // MARK: Launch at login

  static var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

  @discardableResult
  static func setLaunchAtLogin(_ isOn: Bool) -> Bool {
    do {
      if isOn { if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() } }
      else { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } }
      return true
    } catch {
      log("Launch at login: \(error.localizedDescription)")
      return false
    }
  }
}

// ============================================================
//  The emoji block. macOS opens the emoji picker when fn (🌐) is pressed
//  alone, and that cannot be stopped by catching the key press.
//  Wispr Flow asks the user to set «Trykk 🌐-tasten for å» (Press 🌐 key to) to
//  «Ikke gjør noe» (Do Nothing). Fonem makes the same choice itself when fn is
//  the hotkey and the block is on, and sets it back when
//  the block is turned off or another key is chosen.
// ============================================================

enum FnKeyGuard {
  enum Action: Equatable {
    case noChange
    case block(remember: Int)     // set «Ikke gjør noe» (Do Nothing), and remember what was there (-1 = not set)
    case restored(to: Int)    // restore what was there before Fonem changed it (-1 = remove the setting)
    case forget                 // the user has changed the setting themselves in the meantime: leave it alone
  }

  /// current: the macOS setting right now (nil = not set). remembered: what Fonem saw before changing it (nil = Fonem has not changed anything).
  static func decideAction(wantsBlock: Bool, current: Int?, remembered: Int?) -> Action {
    if wantsBlock {
      if current == 0 { return .noChange }
      return .block(remember: remembered ?? (current ?? -1))
    }
    guard let remembered else { return .noChange }
    return current == 0 ? .restored(to: remembered) : .forget
  }

  static let key = "fnBrukHusket"
  private static var remembered: Int? {
    get { UserDefaults.standard.object(forKey: key) as? Int }
    set { if let newValue { UserDefaults.standard.set(newValue, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
  }

  /// Has Fonem itself turned off the emoji picker on this Mac?
  static var setByApp: Bool { remembered != nil && Permissions.fnUsage == 0 }

  /// Called at launch and every time the settings change. Never touches the system during testing.
  static func apply(_ i: Settings) {
    guard ProcessInfo.processInfo.environment["FONEM_DATA"] == nil else { return }
    perform(i)
  }

  static func perform(_ i: Settings) {
    switch decideAction(wantsBlock: i.hotkey == .fn && i.blockEmoji, current: Permissions.fnUsage, remembered: remembered) {
    case .noChange: break
    case .block(let remember):
      if Permissions.setFnUsage(0) {
        remembered = remember
        log("The emoji picker on fn is turned off in macOS (was \(remember)).")
      } else {
        log("Could not turn off the emoji picker on fn.")
      }
    case .restored(let to):
      Permissions.setFnUsage(to < 0 ? nil : to)
      remembered = nil
      log("The fn setting in macOS has been restored (\(to)).")
    case .forget: remembered = nil
    }
  }
}
