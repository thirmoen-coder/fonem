import AppKit

// ============================================================
//  The app was called «Tale» before it became Fonem. The first time Fonem starts
//  on a Mac where Tale has been used, everything comes along: dictionary,
//  shortcuts, history, settings and the models that have been
//  downloaded. Nothing is copied off the Mac; the folder is
//  just renamed.
// ============================================================

enum Migration {
  static let oldName = "Tale"
  /// The files Tale put in its folder. Without at least one of them, a folder named «Tale» belongs to someone else.
  static let knownFiles = ["innstillinger.json", "ordbok.json", "snarveier.json", "historikk.json", "statistikk.json", "moter.json", "notatblokk.json"]

  /// The bundle ID of the old app, read from the app where it sits on this Mac.
  static var oldBundleID: String? {
    let locations = ["/Applications", NSHomeDirectory() + "/Applications"]
    for location in locations {
      if let id = Bundle(path: "\(location)/\(oldName).app")?.bundleIdentifier, id.lowercased().hasSuffix(".tale") { return id }
    }
    return nil
  }
  private static let oldFnKey = "fnBrukForTale"

  enum Outcome: Equatable { case nothing, migrated, failed }

  /// Was the data moved during this launch?
  private(set) static var migratedNow = false
  private static var hasRun = false
  private static let lock = NSLock()

  /// Is the folder untouched, i.e. empty or containing only an empty models folder?
  static func isUntouched(_ folder: URL, fm: FileManager = .default) -> Bool {
    guard let content = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
    for name in content where name != ".DS_Store" {
      guard name == "Modeller" else { return false }
      guard let under = try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(name).path) else { return false }
      if under.contains(where: { $0 != ".DS_Store" }) { return false }
    }
    return true
  }

  /// Is this Tale's data folder, and not a folder another program has given the same name?
  static func isOurs(_ folder: URL, fm: FileManager = .default) -> Bool {
    knownFiles.contains { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
  }

  /// Should the old folder be moved? Only when it exists and is ours, and the new one has not been taken into use.
  static func shouldMove(from old: URL, to new: URL, fm: FileManager = .default) -> Bool {
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: old.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
    guard isOurs(old, fm: fm) else { return false }
    return !fm.fileExists(atPath: new.path) || isUntouched(new, fm: fm)
  }

  /// Moves the old data folder to the new location. If the new one is already in use, nothing is touched.
  static func migrate(from old: URL, to new: URL, fm: FileManager = .default) -> Outcome {
    guard shouldMove(from: old, to: new, fm: fm) else { return .nothing }
    do {
      if fm.fileExists(atPath: new.path) { try fm.removeItem(at: new) }
      try fm.moveItem(at: old, to: new)
      return .migrated
    } catch {
      log("Could not move the data from \(old.lastPathComponent): \(error.localizedDescription)")
      return .failed
    }
  }

  /// Called before the data folder is used. Does nothing during testing (FONEM_DATA).
  static func onLaunch() {
    lock.lock()
    defer { lock.unlock() }
    guard !hasRun else { return }
    hasRun = true
    guard ProcessInfo.processInfo.environment["FONEM_DATA"] == nil else { return }

    let fm = FileManager.default
    let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let old = root.appendingPathComponent(oldName, isDirectory: true)
    let new = root.appendingPathComponent(App.name, isDirectory: true)
    guard shouldMove(from: old, to: new) else { return }

    // The old app must not write to the folder while it is being moved.
    let bundleID = oldBundleID
    let oldOnes = bundleID.map { NSRunningApplication.runningApplications(withBundleIdentifier: $0) } ?? []
    oldOnes.forEach { $0.terminate() }
    func isAlive(_ a: NSRunningApplication) -> Bool { kill(a.processIdentifier, 0) == 0 }
    var deadline = Date().addingTimeInterval(6)
    while oldOnes.contains(where: isAlive), Date() < deadline { usleep(100_000) }
    oldOnes.filter(isAlive).forEach { $0.forceTerminate() }
    deadline = Date().addingTimeInterval(2)
    while oldOnes.contains(where: isAlive), Date() < deadline { usleep(100_000) }

    guard migrate(from: old, to: new) == .migrated else { return }
    migratedNow = true
    log("The data from Tale has been moved to \(App.name).")

    // If Tale had turned off the emoji picker on fn, Fonem needs to know what was set there before.
    guard let bundleID else { return }
    let prior = bundleID as CFString
    if UserDefaults.standard.object(forKey: FnKeyGuard.key) == nil,
      let value = CFPreferencesCopyAppValue(oldFnKey as CFString, prior) as? Int
    {
      UserDefaults.standard.set(value, forKey: FnKeyGuard.key)
      CFPreferencesSetAppValue(oldFnKey as CFString, nil, prior)
      CFPreferencesAppSynchronize(prior)
    }
  }
}
