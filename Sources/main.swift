import AppKit

// ============================================================
//  FONEM — dictation that happens on your Mac.
//
//  Hold a key, speak, release: the text appears where the cursor is.
//  The speech is turned into text by a model that runs locally
//  (NB-Whisper from the National Library of Norway), and cleaned up by the language
//  model that comes with macOS. Nothing you say is sent anywhere.
//
//  Built by build.sh (swiftc, no Xcode project).
// ============================================================

/// What ties the parts together when something changes.
enum AppCore {
  static func settingsChanged(from old: Settings, to new: Settings) {
    Dictation.shared.applySettings(new)
    if old.launchAtLogin != new.launchAtLogin {
      if !Permissions.setLaunchAtLogin(new.launchAtLogin) {
        // The system said no (the app may not be in Applications): show it as it is.
        Store.settings.modify { $0.launchAtLogin = Permissions.launchesAtLogin }
      }
    }
    let support = LanguageBlend.support(for: new)
    if old.model != new.model || support != LanguageBlend.support(for: old),
      let m = ModelCatalog.find(new.model), ModelCatalog.isInstalled(m)
    {
      // The multilingual model should not take up memory when it is not in use.
      if support == nil { SpeechEngine.shared.releaseSupport() }
      if old.model != new.model || SpeechEngine.shared.isLoaded {
        SpeechEngine.shared.warmUp(new.model, support: support) { _ in DispatchQueue.main.async { AppCore.stateChanged() } }
      }
    }
    if new.cleanup == .smart, old.cleanup != .smart { LanguageModel.warmUp() }
    if old.microphone != new.microphone { Dictation.shared.stopMicTest() }
    stateChanged()
  }

  /// Quits and opens the app again. `quietly` starts it in the menu bar only, without the window.
  static var quitting = false
  static var restartQuietly: Bool?

  static func relaunch(quietly: Bool = false) {
    guard !quitting else { return }
    restartQuietly = quietly
    NSApp.terminate(nil)
  }

  static func restartIfRequested() {
    guard let quietly = restartQuietly else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    // Waits until this one has quit: before that, “open” would only bring it forward.
    let wait = "n=0; while kill -0 $1 2>/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done; sleep 0.3; "
    p.arguments = ["-c", wait + (quietly ? "/usr/bin/open \"$0\" --args --stille" : "/usr/bin/open \"$0\""), Bundle.main.bundlePath, "\(ProcessInfo.processInfo.processIdentifier)"]
    try? p.run()
  }

  static func stateChanged() {
    Overlay.shared.refresh()
    MenuBar.shared.refresh()
    MainWindow.shared.sendState()
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {

  func applicationDidFinishLaunching(_ notification: Notification) {
    StorageFeedback.present = { [weak self] name, reading, pending, retry in
      self?.reportStorage(name, reading: reading, pending: pending, retry: retry)
    }
    NSWindow.allowsAutomaticWindowTabbing = false
    buildMenu()

    if let failure = misplacement() {
      NSApp.setActivationPolicy(.regular)
      NSApp.activate(ignoringOtherApps: true)
      let warning = NSAlert()
      warning.messageText = t("Flytt Fonem til Programmer først")
      warning.informativeText = failure
      warning.addButton(withTitle: t("Avslutt"))
      warning.runModal()
      NSApp.terminate(nil)
      return
    }

    let d = Dictation.shared
    d.onChanged = {
      Overlay.shared.refresh()
      MenuBar.shared.refresh()
      MainWindow.shared.phaseChanged()
    }
    d.onCard = { Overlay.shared.showCard($0) }
    d.onFinish = { row in MainWindow.shared.rowAdded(row) }
    d.onOpen = { page in MainWindow.shared.present(page: page) }
    d.onCapture = { h in MainWindow.shared.captured(h) }
    d.onTestLevel = { MainWindow.shared.testLevel($0) }
    ModelDownloader.shared.onChanged = {
      // A download does not change the spoken language or the selected model.
      let i = Store.settings.value
      // A new model that has just been downloaded is loaded right away if it is the one selected.
      // The same goes for the multilingual model that listens alongside.
      if ModelDownloader.shared.active == nil, let m = ModelCatalog.find(i.model), ModelCatalog.isInstalled(m) {
        let support = LanguageBlend.support(for: i)
        if SpeechEngine.shared.loadedID != i.model {
          SpeechEngine.shared.warmUp(i.model, support: support) { _ in DispatchQueue.main.async { AppCore.stateChanged() } }
        } else if support != nil {
          SpeechEngine.shared.warmUp(i.model, support: support)
        }
      }
      MainWindow.shared.sendState()
    }

    Overlay.shared.buildMenu = { MenuBar.shared.pillMenu() }
    // During development, and only with test data: «--plass oppe|venstre|hoyre|nede» (top|left|right|bottom) moves the pill.
    if let n = CommandLine.arguments.firstIndex(of: "--plass"), n + 1 < CommandLine.arguments.count,
      ProcessInfo.processInfo.environment["FONEM_DATA"] != nil, let p = PillPosition(rawValue: CommandLine.arguments[n + 1])
    {
      Store.settings.modify { $0.pillPlacement = p }
    }
    Overlay.shared.start()
    MenuBar.shared.start()
    // Test runs and demos of the pill must never listen to the keyboard.
    if CommandLine.arguments.contains("--test-okt") || CommandLine.arguments.contains("--demo-pille") || CommandLine.arguments.contains("--demo-notat") || CommandLine.arguments.contains("--test-notat") { d.listeningDisabled = true }
    d.start()
    // During development, and only with test data: «--demo-notat» shows the notepad without taking the keyboard.
    if CommandLine.arguments.contains("--demo-notat"), ProcessInfo.processInfo.environment["FONEM_DATA"] != nil {
      d.listeningDisabled = true
      if Notepad.shared.text.isEmpty {
        Notepad.shared.insert("Ring Kari om leveransen før fredag.\n\nHuskeliste til møtet:\nNye bilder til nettbutikken, pris på frakt og hvem som tar kundeservice i jula.")  // Demo text. lang: ok
      }
      Notepad.shared.present(takeFocus: false)
    }
    // During development, and only with test data: «--test-notat» tries the notepad for real (it takes the keyboard
    // for half a second), but waits until keyboard and mouse have been idle, so it never receives anything you type.
    if CommandLine.arguments.contains("--test-notat"), ProcessInfo.processInfo.environment["FONEM_DATA"] != nil {
      d.listeningDisabled = true
      Tests.testNote()
    }
    MeetingRecorder.shared.onChanged = {
      MenuBar.shared.refresh()
      MainWindow.shared.sendState()
    }
    Meetings.onSummary = { MainWindow.shared.sendState() }
    // The call watcher runs only in normal operation, never in test runs or with test data.
    if !d.listeningDisabled, !CommandLine.arguments.contains("--test-ekte"), ProcessInfo.processInfo.environment["FONEM_DATA"] == nil { Meetings.connect() }

    // The setting should show what the system actually does.
    // After the rename from Tale, macOS must be told that it is Fonem that should launch at login.
    if Migration.migratedNow, Store.settings.value.launchAtLogin, !Permissions.launchesAtLogin {
      _ = Permissions.setLaunchAtLogin(true)
    }
    let starters = Permissions.launchesAtLogin
    if Store.settings.value.launchAtLogin != starters { Store.settings.modify { $0.launchAtLogin = starters } }

    if let n = CommandLine.arguments.firstIndex(of: "--demo-pille"), n + 1 < CommandLine.arguments.count {
      demoPill(CommandLine.arguments[n + 1])
    }

    // For tests: a whole dictation with audio from a file (see Tests.swift).
    if let n = CommandLine.arguments.firstIndex(of: "--test-okt"), n + 1 < CommandLine.arguments.count {
      let a = CommandLine.arguments
      let scenario = a.firstIndex(of: "--scenario").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } ?? "hold"
      Tests.runSession(file: a[n + 1], scenario: scenario)
    }

    if let n = CommandLine.arguments.firstIndex(of: "--test-ekte"), n + 1 < CommandLine.arguments.count {
      let a = CommandLine.arguments
      Tests.runLive(divide: a[n + 1], file: n + 2 < a.count ? a[n + 2] : nil, app: n + 3 < a.count ? a[n + 3] : nil)
    }

    Updates.shared.start()
    // For tests on a machine of its own: updates for real, from a test server, and starts the new version.
    if CommandLine.arguments.contains("--oppdater-naa"), Updates.testAddress != nil {
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Updates.shared.check { _ in Updates.shared.install() } }
    }
    if CommandLine.arguments.contains("--ny-utgave"), ProcessInfo.processInfo.environment["FONEM_DATA"] != nil { Updates.shared.pretend("9.9") }

    let i = Store.settings.value
    // Developer flags ask for the window explicitly. Otherwise Fonem starts quietly in the menu bar at login,
    // and when the user is in another app in full screen (the window should not cover what they are doing).
    let requested = ["--side", "--fane", "--steg", "--ark", "--apne-mote", "--beskjed"].contains(where: CommandLine.arguments.contains)
    let silent = CommandLine.arguments.contains("--stille")
      || (i.onboardingDone && !requested && (launchedAtLogin() || FullScreen.before()))
    if let n = CommandLine.arguments.firstIndex(of: "--skriv-fullskjerm"), n + 1 < CommandLine.arguments.count {
      try? FullScreen.explain().write(toFile: CommandLine.arguments[n + 1], atomically: true, encoding: .utf8)
    }
    if silent {
      NSApp.setActivationPolicy(.accessory)
    } else {
      // During development: «--side innsikt» and «--fane lyd» open the window directly on a specific page.
      func value(_ flags: String) -> String? {
        guard let n = CommandLine.arguments.firstIndex(of: flags), n + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[n + 1]
      }
      if let selectedTab = value("--fane") { AppModel.shared.selectedTab = selectedTab }
      if let steps = value("--steg").flatMap({ Int($0) }) {
        AppModel.shared.onboardingStep = steps
        AppModel.shared.forceOnboarding = true
      }
      // With test data (screenshots during development) the window must never take focus.
      MainWindow.shared.present(
        page: value("--side") ?? (value("--fane") != nil ? "innstillinger" : nil),
        activate: ProcessInfo.processInfo.environment["FONEM_DATA"] == nil)
      // More developer flags, for screenshots: sheet, message, question, background and window size.
      let m = AppModel.shared
      if CommandLine.arguments.contains("--apne-mote") { m.openMeeting = Store.meetings.value.first?.id }
      if let b = value("--bakgrunn") { m.i.backdrop = b }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
        if let st = value("--storrelse")?.split(separator: "x").compactMap({ Double($0) }), st.count == 2, let v = MainWindow.shared.win {
          v.setFrame(NSRect(x: v.frame.minX, y: v.frame.maxY - st[1], width: st[0], height: st[1]), display: true)
        }
        switch value("--ark") {
        case "ord": m.editWord()
        case "snarvei": m.editSnippet()
        case "slett-alt": m.confirmDeleteAll = true
        case "slett-rad": m.rowToDelete = m.rows.first
        case "tast": m.captureKey()
        case "tilbakemelding": m.giveFeedback()
        case "oppdatering": Updates.shared.pretend("9.9"); Updates.shared.isPresented = true
        default: break
        }
        if let b = value("--beskjed") { m.si(b, failure: CommandLine.arguments.contains("--feil")) }
      }
    }
  }

  /// Shows the pill in one specific state, for screenshots during development.
  private func demoPill(_ subtitle: String) {
    let m = Overlay.shared.model
    Overlay.shared.isDemo = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      switch subtitle {
      case "svever": m.hovering = true
      case "tar-opp":
        m.level = { Float(0.55 + 0.4 * sin(Date().timeIntervalSinceReferenceDate * 3.1)) }
        m.phase = .recording
      case "kommando":
        m.level = { 0.7 }
        m.command = true
        m.phase = .recording
      case "handsfri":
        m.level = { Float(0.55 + 0.4 * sin(Date().timeIntervalSinceReferenceDate * 3.1)) }
        m.phase = .handsFree
      case "behandler": m.phase = .processing
      case "syklus":
        // Goes through all the states, so the transitions can be photographed frame by frame.
        let audio: () -> Float = { Float(0.55 + 0.4 * sin(Date().timeIntervalSinceReferenceDate * 3.1)) }
        let steps: [() -> Void] = [
          { m.hovering = true },
          { m.hovering = false; m.level = audio; m.phase = .recording },
          { m.phase = .handsFree },
          { m.phase = .processing },
          { m.phase = .idle; Overlay.shared.showCard(Card(heading: t("Diktering avbrutt"), button: t("Angre"), handling: "angre", seconds: 30)) },
          { Overlay.shared.showCard(nil) },
        ]
        for (n, s) in steps.enumerated() {
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.1 * Double(n)) { s() }
        }
      case "kort":
        Overlay.shared.showCard(Card(heading: t("Diktering avbrutt"), button: t("Angre"), handling: "angre", seconds: 30))
      case "kort-feil":
        Overlay.shared.showCard(Card(kind: .failure, heading: t("Fonem har ikke tilgang til mikrofonen"), text: t("Slå den på i Systeminnstillinger."), button: t("Åpne"), handling: "apne-mikrofon", seconds: 30))
      case "kort-oppdatering":
        if let r = AppRelease(tag: "9.9") { var k = Updates.card(r); k.seconds = 30; Overlay.shared.showCard(k) }
      case "kort-samtale":
        Overlay.shared.showCard(Card(kind: .call, heading: t("Samtale i \("Google Meet")"), text: t("Vil du ta møtenotat? Alt blir på Macen."), button: t("Start"), handling: "start-mote", seconds: 30))
      case "kort-hint":
        Overlay.shared.showCard(Card(kind: .hint, heading: t("Hold inne fn mens du snakker"), text: t("Dobbelttrykk for å diktere uten å holde."), seconds: 30))
      default: break
      }
    }
  }

  /// Right after login the app starts in the background (only the pill and the menu bar).
  private func launchedAtLogin() -> Bool {
    guard Permissions.launchesAtLogin else { return false }
    if let h = NSAppleEventManager.shared().currentAppleEvent, h.eventID == kAEOpenApplication,
      h.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    {
      return true
    }
    // Fallback: the app started within the first minute after the Mac turned on.
    return ProcessInfo.processInfo.systemUptime < 90
  }

  /// The app must live somewhere permanent (not on the disk image), or macOS will not remember the permissions.
  private func misplacement() -> String? {
    let path = Bundle.main.bundlePath
    guard path.hasSuffix(".app") else { return nil }
    if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
      return t("Dra Fonem til Programmer-mappen og åpne den derfra. macOS husker bare tillatelsene til mikrofon og tastatur for apper som ligger fast.")
    }
    return nil
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    MainWindow.shared.present()
    return false
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  private var storageAlerts = Set<String>()

  private func reportStorage(_ name: String, reading: Bool, pending: Bool, retry: () -> Bool) {
    guard !AppCore.quitting, storageAlerts.insert(name).inserted else { return }
    defer { storageAlerts.remove(name) }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = reading ? t("Kunne ikke lese \(name)") : t("Kunne ikke lagre \(name)")
    alert.informativeText = reading
      ? t("Originalen er urørt. Gjenopprett filen fra en sikkerhetskopi i Finder, og prøv igjen.")
      : (pending ? t("Utkastet finnes bare i minnet. Frigjør plass eller sjekk skrivetilgangen før du prøver igjen.")
        : t("Endringen ble ikke lagret. Sjekk ledig plass og skrivetilgang før du gjør endringen på nytt."))
    let canRetry = reading || pending
    if canRetry { alert.addButton(withTitle: t("Prøv igjen")) }
    alert.addButton(withTitle: t("Vis i Finder"))
    alert.addButton(withTitle: t("Lukk"))
    let response = alert.runModal()
    if canRetry, response == .alertFirstButtonReturn {
      if retry() { AppCore.stateChanged() }
    } else if response == (canRetry ? .alertSecondButtonReturn : .alertFirstButtonReturn) {
      NSWorkspace.shared.open(Paths.support)
    }
  }

  /// All quit paths (also relaunch and updates) wait for the same recorder
  /// drains. Never block main while speech work is returning to MainActor.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    Updates.shared.cancelInstall()
    if AppCore.quitting {
      guard !busy else { return .terminateCancel }
      return confirmSaved() ? .terminateNow : .terminateCancel
    }
    AppCore.quitting = true
    Notepad.shared.saveNow()
    if #available(macOS 26.0, *) {
      let state = GlassState.shared
      state.player.stop()
      if state.recording { state.stopAndTranscribe(.shared) }
      if state.preparing { state.discard() }
    }
    Dictation.shared.finishForQuit()
    if MeetingRecorder.shared.isRecording && !MeetingRecorder.shared.finishing {
      MeetingRecorder.shared.halt()
    }
    if !busy { return confirmSaved() ? .terminateNow : .terminateCancel }
    // A relaunch can arrive on DispatchQueue.main. AppKit's terminateLater
    // would nest a modal loop there, preventing the final MainActor callback.
    // Leave the queue, then request termination once more when drained.
    waitForDrain(sender)
    return .terminateCancel
  }

  private func waitForDrain(_ sender: NSApplication) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
      guard AppCore.quitting else { return }
      if busy { waitForDrain(sender) }
      else { sender.terminate(nil) }
    }
  }

  private var busy: Bool {
    if #available(macOS 26.0, *), GlassState.shared.working || AppModel.shared.busy != nil { return true }
    return MeetingRecorder.shared.isRecording || Dictation.shared.hasWork || Meetings.summarizingID != nil
  }

  private func confirmSaved() -> Bool {
    RecordingStore.flush()
    if #available(macOS 26.0, *), !GlassState.shared.confirmQuit() {
      AppCore.quitting = false
      AppCore.restartQuietly = nil
      return false
    }
    while true {
      let saved = [Notepad.shared.flush(), Store.history.flush(), Store.statistics.flush(), Store.meetings.flush()]
      if saved.allSatisfy({ $0 }) { return true }
      let alert = NSAlert()
      alert.messageText = t("Noe er ikke lagret")
      alert.informativeText = t("Avslutter du nå, mister du endringene som bare finnes i minnet.")
      alert.addButton(withTitle: t("Prøv igjen"))
      alert.addButton(withTitle: t("Avbryt"))
      alert.addButton(withTitle: t("Avslutt uten å lagre"))
      switch alert.runModal() {
      case .alertFirstButtonReturn: continue
      case .alertThirdButtonReturn: return true
      default:
        AppCore.quitting = false
        AppCore.restartQuietly = nil
        return false
      }
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    Notepad.shared.saveNow()
    RecordingStore.flush()
    SpeechEngine.shared.cancel()
    Dictation.shared.shutDown()
    // The model must be released before the process exits, or Metal blocks the shutdown.
    SpeechEngine.shared.shutDown()
    AppCore.restartIfRequested()
  }

  // MARK: The menu

  @objc private func showSettings() { MainWindow.shared.present(page: "innstillinger") }
  @objc private func giveFeedback() { MainWindow.shared.giveFeedback() }
  @objc private func showHome() { MainWindow.shared.present() }
  @objc private func closeWindow() { MainWindow.shared.dismiss() }

  private func buildMenu() {
    let primary = NSMenu()

    let app = NSMenu()
    app.addItem(withTitle: t("Om Fonem"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    let input = app.addItem(withTitle: t("Innstillinger …"), action: #selector(showSettings), keyEquivalent: ",")
    input.target = self
    app.addItem(withTitle: t("Gi tilbakemelding …"), action: #selector(giveFeedback), keyEquivalent: "").target = self
    app.addItem(.separator())
    app.addItem(withTitle: t("Skjul Fonem"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let others = app.addItem(withTitle: t("Skjul andre"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    others.keyEquivalentModifierMask = [.command, .option]
    app.addItem(withTitle: t("Vis alle"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: t("Avslutt Fonem"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let appMenuItem = NSMenuItem()
    appMenuItem.submenu = app
    primary.addItem(appMenuItem)

    let editMenu = NSMenu(title: t("Rediger"))
    editMenu.addItem(withTitle: t("Angre"), action: Selector(("undo:")), keyEquivalent: "z")
    let redoItem = editMenu.addItem(withTitle: t("Gjør om"), action: Selector(("redo:")), keyEquivalent: "z")
    redoItem.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: t("Klipp ut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    let copyItem = editMenu.addItem(withTitle: t("Kopier"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: t("Lim inn"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: t("Merk alt"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let editItem = NSMenuItem()
    editItem.submenu = editMenu
    primary.addItem(editItem)

    if #available(macOS 26.0, *) {
      GlassMenu.shared.install(in: primary, copyItem: copyItem)
    }

    let win = NSMenu(title: t("Vindu"))
    win.addItem(withTitle: t("Minimer"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    win.addItem(withTitle: t("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    let dismiss = win.addItem(withTitle: t("Lukk"), action: #selector(closeWindow), keyEquivalent: "w")
    dismiss.target = self
    win.addItem(.separator())
    let present = win.addItem(withTitle: "Fonem", action: #selector(showHome), keyEquivalent: "0")
    present.target = self
    let windowMenuItem = NSMenuItem()
    windowMenuItem.submenu = win
    primary.addItem(windowMenuItem)

    NSApp.mainMenu = primary
    NSApp.windowsMenu = win
  }
}

// MARK: - Entry point

// Test runs from the command line come first; otherwise the app starts.
let arguments = Array(CommandLine.arguments.dropFirst())
if !Tests.execute(arguments) {
  // Only one instance at a time: if Fonem is already running, it is brought forward instead.
  // (A demo of the pill with test data may run beside the real app: it neither listens nor pastes.)
  let me = NSRunningApplication.current
  let pillDemo = arguments.contains("--demo-pille") && ProcessInfo.processInfo.environment["FONEM_DATA"] != nil
  if !pillDemo, let id = Bundle.main.bundleIdentifier,
    let supportRun = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != me.processIdentifier })
  {
    supportRun.activate()
    exit(0)
  }
  // The data folder is prepared before anything else reads from it (it moves the data over from Tale the first time).
  _ = Paths.support
  let app = NSApplication.shared
  let appDelegate = AppDelegate()
  app.delegate = appDelegate
  app.setActivationPolicy(.accessory)
  // Older windows use white labels on dark backgrounds. The Glass workspace
  // follows the system unless the user chooses a specific appearance.
  if #unavailable(macOS 26.0) { app.appearance = NSAppearance(named: .darkAqua) }
  app.run()
}
