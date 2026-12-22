import AppKit

// ============================================================
//  The icon in the menu bar and the menu below it. The app lives here when
//  the window is closed.
// ============================================================

final class MenuBar: NSObject, NSMenuDelegate {
  static let shared = MenuBar()
  private var element: NSStatusItem?

  func start() {
    let e = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    e.behavior = []
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false
    e.menu = menu
    element = e
    refresh()
  }

  /// The icon shows whether recording is in progress.
  func refresh() {
    guard let button = element?.button else { return }
    let name: String
    switch Dictation.shared.phase {
    case .idle: name = MeetingRecorder.shared.isRecording ? "record.circle" : "waveform"
    case .recording, .handsFree: name = "waveform.circle.fill"
    case .processing: name = "ellipsis.circle"
    }
    let image = NSImage(systemSymbolName: name, accessibilityDescription: "Fonem")?
      .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium))
    image?.isTemplate = true
    button.image = image
    button.toolTip = t("Fonem — hold \(Hotkey.shortcutLabel(Store.settings.value)) for å diktere")
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    populate(menu, forPill: false)
  }

  /// The menu on right-click on the pill.
  func pillMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    populate(menu, forPill: true)
    return menu
  }

  private func populate(_ menu: NSMenu, forPill: Bool) {
    let i = Store.settings.value
    func menuItem(_ heading: String, _ handling: Selector?, keyStroke: String = "", isOn: Bool = true) -> NSMenuItem {
      let p = NSMenuItem(title: heading, action: handling, keyEquivalent: keyStroke)
      p.target = self
      p.isEnabled = isOn && handling != nil
      menu.addItem(p)
      return p
    }

    if !forPill {
      let status: String
      if !Permissions.hasAccessibility || !Permissions.hasMicrophone {
        status = t("Mangler tillatelser — åpne Fonem")
      } else {
        status = t("Hold \(Hotkey.shortcutLabel(i)) for å diktere")
      }
      _ = menuItem(status, nil)
      menu.addItem(.separator())
      _ = menuItem(t("Åpne Fonem"), #selector(reveal))
      if MeetingRecorder.shared.isRecording {
        _ = menuItem(t("Stopp møtenotat (\(Meetings.timestamp(MeetingRecorder.shared.seconds)))"), #selector(stopMeeting), isOn: !MeetingRecorder.shared.finishing)
      } else {
        let call = CallWatcher.shared.active
        _ = menuItem(call.map { t("Ta møtenotat fra \($0.app)") } ?? t("Start møtenotat"), #selector(startMeeting))
      }
    }

    let pasteEntry = menuItem(t("Lim inn siste diktering"), #selector(pasteLast), isOn: Dictation.shared.hasLastText)
    pasteEntry.keyEquivalent = "v"
    pasteEntry.keyEquivalentModifierMask = [.control, .command]
    if i.notepad {
      let note = menuItem(Notepad.shared.hasFocus ? t("Lukk notatblokka") : t("Notatblokk"), #selector(notepad))
      note.keyEquivalent = "s"
      note.keyEquivalentModifierMask = [.option]
    }
    if forPill { _ = menuItem(t("Historikk"), #selector(openHistory)) }

    menu.addItem(.separator())

    // Microphone
    let microphone = NSMenuItem(title: t("Mikrofon"), action: nil, keyEquivalent: "")
    let submenu = NSMenu()
    submenu.autoenablesItems = false
    let standard = AudioDevices.defaultInput()?.name
    let auto = NSMenuItem(title: t("Systemets valg") + (standard.map { " (\($0))" } ?? ""), action: #selector(chooseMicrophone(_:)), keyEquivalent: "")
    auto.target = self
    auto.representedObject = ""
    auto.state = i.microphone.isEmpty ? .on : .off
    submenu.addItem(auto)
    submenu.addItem(.separator())
    for unit in AudioDevices.inputs() {
      let p = NSMenuItem(title: unit.name + (unit.builtIn ? t(" (anbefalt)") : ""), action: #selector(chooseMicrophone(_:)), keyEquivalent: "")
      p.target = self
      p.representedObject = unit.uid
      p.state = i.microphone == unit.uid ? .on : .off
      submenu.addItem(p)
    }
    microphone.submenu = submenu
    menu.addItem(microphone)

    // Language
    let language = NSMenuItem(title: t("Språk"), action: nil, keyEquivalent: "")
    let languageMenu = NSMenu()
    languageMenu.autoenablesItems = false
    // The most common ones here; the other languages are chosen in settings. A choice made there is shown too.
    var languageChoices = SpeechLanguage.atStart + [SpeechLanguage.auto]
    if !languageChoices.contains(i.language), SpeechLanguage.isValid(i.language) { languageChoices.insert(i.language, at: 0) }
    for code in languageChoices {
      let p = NSMenuItem(title: SpeechLanguage.name(code), action: #selector(chooseLanguage(_:)), keyEquivalent: "")
      p.target = self
      p.representedObject = code
      p.state = i.language == code ? .on : .off
      languageMenu.addItem(p)
    }
    language.submenu = languageMenu
    menu.addItem(language)

    // Where the pill sits
    let placement = NSMenuItem(title: t("Plassering av pillen"), action: nil, keyEquivalent: "")
    let placementMenu = NSMenu()
    placementMenu.autoenablesItems = false
    for choice in PillPosition.allCases {
      let p = NSMenuItem(title: choice.name, action: #selector(choosePosition(_:)), keyEquivalent: "")
      p.target = self
      p.representedObject = choice.rawValue
      p.state = i.pillPlacement == choice ? .on : .off
      placementMenu.addItem(p)
    }
    placement.submenu = placementMenu
    menu.addItem(placement)

    menu.addItem(.separator())
    if Overlay.shared.isPillHidden {
      _ = menuItem(t("Vis pillen igjen"), #selector(showPill))
    } else {
      _ = menuItem(t("Skjul pillen i én time"), #selector(hidePill))
    }
    _ = menuItem(t("Innstillinger …"), #selector(openSettings), keyStroke: forPill ? "" : ",")
    if !forPill {
      _ = menuItem(t("Gi tilbakemelding …"), #selector(giveFeedback))
      if let new = Updates.shared.available { _ = menuItem(t("Oppdater til Fonem \(new.version) …"), #selector(showUpdate)) }
    }
    if !forPill {
      menu.addItem(.separator())
      _ = menuItem(t("Avslutt Fonem"), #selector(shutDown), keyStroke: "q")
    }
  }

  @objc private func reveal() { MainWindow.shared.present() }
  @objc private func startMeeting() {
    let call = CallWatcher.shared.active
    if MeetingRecorder.shared.start(app: call?.app ?? "", fromCall: call != nil) {
      Dictation.shared.showCard(Card(heading: t("Møtenotatet er i gang"), text: t("Stopp det fra menylinja eller under Møter i Fonem."), seconds: 4))
    }
  }
  @objc private func stopMeeting() { Meetings.stop() }
  @objc private func openHistory() { MainWindow.shared.present(page: "hjem") }
  @objc private func giveFeedback() { MainWindow.shared.giveFeedback() }
  @objc private func showUpdate() { MainWindow.shared.showUpdate() }
  @objc private func openSettings() { MainWindow.shared.present(page: "innstillinger") }
  @objc private func notepad() {
    // The menu must close first, otherwise it takes the keyboard back.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Notepad.shared.toggle() }
  }
  @objc private func pasteLast() {
    // The menu must close and the frontmost app get focus back before pasting.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Dictation.shared.pasteLastDictation() }
  }
  @objc private func hidePill() { Overlay.shared.hideForAnHour() }
  @objc private func showPill() { Overlay.shared.showAgain() }
  @objc private func shutDown() { NSApp.terminate(nil) }

  @objc private func chooseMicrophone(_ p: NSMenuItem) {
    guard let uid = p.representedObject as? String else { return }
    let old = Store.settings.value
    let new = Store.settings.modify { $0.microphone = uid }
    AppCore.settingsChanged(from: old, to: new)
  }

  @objc private func choosePosition(_ p: NSMenuItem) {
    guard let name = p.representedObject as? String, let choice = PillPosition(rawValue: name) else { return }
    let old = Store.settings.value
    let new = Store.settings.modify { $0.pillPlacement = choice }
    AppCore.settingsChanged(from: old, to: new)
  }

  @objc private func chooseLanguage(_ p: NSMenuItem) {
    guard let code = p.representedObject as? String else { return }
    // Use the same transaction as the picker. Catalog localization can read
    // settings, so it must not happen inside FileStore's non-recursive lock.
    AppModel.shared.changeSpokenLanguage(code)
    let new = Store.settings.value
    // If the chosen model is missing, open its download controls.
    if new.language == code, let required = ModelCatalog.find(new.model), !ModelCatalog.isInstalled(required) {
      AppModel.shared.selectedTab = "modell"
      MainWindow.shared.present(page: "innstillinger")
    }
  }
}
