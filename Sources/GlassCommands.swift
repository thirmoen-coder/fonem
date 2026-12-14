import AppKit

@available(macOS 26.0, *)
enum GlassAction: Int, CaseIterable {
  case record, cancel, history, copy, edit, save, bookmark, original, listen, back, forward, read,
    delete
  var title: String {
    switch self {
    case .record: t("Ny diktering")
    case .cancel: t("Forkast opptak")
    case .history: t("Vis eller skjul historikk")
    case .copy: t("Kopier vist tekst")
    case .edit: t("Rediger tekst …")
    case .save: t("Lagre endring")
    case .bookmark: t("Legg til bokmerke")
    case .original: t("Vis originaltekst")
    case .listen: t("Spill av eller sett på pause")
    case .back: t("Spol fem sekunder tilbake")
    case .forward: t("Spol fem sekunder frem")
    case .read: t("Les opp vist tekst")
    case .delete: t("Slett diktering …")
    }
  }
  var key: String {
    switch self {
    case .record: "D"
    case .cancel: "\u{1b}"
    case .history: "H"
    case .copy: "C"
    case .edit: "e"
    case .save: "\r"
    case .bookmark: "b"
    case .original: "o"
    case .listen: "l"
    case .back: String(UnicodeScalar(NSLeftArrowFunctionKey)!)
    case .forward: String(UnicodeScalar(NSRightArrowFunctionKey)!)
    case .read: "r"
    case .delete: "\u{8}"
    }
  }
  var flags: NSEvent.ModifierFlags {
    switch self {
    case .record, .history, .copy: [.command, .shift]
    case .cancel: []
    case .forward, .back: [.command, .option]
    default: [.command]
    }
  }
}

/// Local to the Fonem window. Never intercept editing or shortcuts in a
/// feedback sheet, onboarding, the notepad, or another application.
@available(macOS 26.0, *)
final class GlassMenu: NSObject, NSMenuItemValidation {
  static let shared = GlassMenu()
  let state = GlassState.shared
  var window: NSWindow? { state.window }
  private var monitor: Any?

  func install(in bar: NSMenu, copyItem: NSMenuItem) {
    func group(_ title: String) -> NSMenu {
      let item = NSMenuItem()
      let menu = NSMenu(title: title)
      item.submenu = menu
      bar.addItem(item)
      return menu
    }
    copyItem.action = #selector(copySelectionOrRow(_:))
    copyItem.target = self
    let dictation = group(t("Diktering"))
    for command in GlassAction.allCases {
      if [.copy, .listen, .delete].contains(command) { dictation.addItem(.separator()) }
      let item = dictation.addItem(withTitle: command.title, action: #selector(invoke(_:)), keyEquivalent: command.key)
      item.keyEquivalentModifierMask = command.flags
      item.tag = command.rawValue
      item.target = self
    }
    let look = group(t("Visning"))
    for (i, page) in GlassPage.allCases.enumerated() where page != .settings {
      let item = look.addItem(withTitle: page.title, action: #selector(navigate(_:)), keyEquivalent: String(i + 1))
      item.target = self
      item.tag = i
    }
    look.addItem(.separator())
    let search = look.addItem(withTitle: t("Søk"), action: #selector(searchPage(_:)), keyEquivalent: "f")
    search.target = self
    for (label, step, key) in [
      (t("Neste diktering"), 1, NSDownArrowFunctionKey),
      (t("Forrige diktering"), -1, NSUpArrowFunctionKey),
    ] {
      let item = look.addItem(withTitle: label, action: #selector(stepRow(_:)), keyEquivalent: String(UnicodeScalar(key)!))
      item.target = self
      item.tag = step
    }
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      return self.localKey(event)
    }
  }

  @objc func navigate(_ item: NSMenuItem) {
    guard validateMenuItem(item) else { return }
    state.open(GlassPage.allCases[item.tag], .shared)
  }
  @objc func stepRow(_ item: NSMenuItem) {
    if validateMenuItem(item) { state.step(item.tag, .shared) }
  }
  @objc func searchPage(_ item: NSMenuItem) {
    guard validateMenuItem(item) else { return }
    let m = AppModel.shared
    let page = GlassPage(rawValue: m.page ?? "") ?? .home
    if page.search == nil || page == .home {
      state.open(.home, m)
      state.history = true
    }
    state.find += 1
  }

  var activeEditor: NSTextView? {
    guard let view = (window?.attachedSheet ?? window)?.firstResponder as? NSTextView,
      view.isEditable
    else { return nil }
    return view
  }
  var editableResponder: Bool { activeEditor != nil }

  func localKey(_ event: NSEvent) -> NSEvent? {
    let m = AppModel.shared
    guard let window, m.i.onboardingDone, !m.forceOnboarding, !m.isCapturingKey,
      let target = event.window, target === window || (state.editing != nil && target === window.attachedSheet) else {
      return event
    }
    let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
    if flags == .command, let text = activeEditor {
      if event.keyCode == 126 {
        text.moveToBeginningOfDocument(nil)
        return nil
      }
      if event.keyCode == 125 {
        text.moveToEndOfDocument(nil)
        return nil
      }
    }
    guard event.keyCode == 53, m.page == "hjem", window.attachedSheet == nil, flags.isEmpty else { return event }
    if state.busy {
      state.cancelOperation()
      return nil
    }
    if state.history && !editableResponder {
      state.toggleHistory(AppModel.shared)
      return nil
    }
    return event
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    let m = AppModel.shared
    if item.action == #selector(copySelectionOrRow(_:)) {
      return NSApp.target(forAction: #selector(NSText.copy(_:))) != nil || canCopyRow
    }
    guard let window, window.isKeyWindow || window.attachedSheet?.isKeyWindow == true,
      m.i.onboardingDone, !m.forceOnboarding, !m.isCapturingKey, !AppCore.quitting else { return false }
    let home = m.page == "hjem"
    let free = window.attachedSheet == nil && state.removal == nil && state.editing == nil
    if item.action == #selector(stepRow(_:)) {
      return free && home && !state.busy && !editableResponder
    }
    if item.action == #selector(navigate(_:)) {
      item.state = GlassPage.allCases[item.tag].rawValue == m.page ? .on : .off
    }
    guard item.action == #selector(invoke(_:)), let command = GlassAction(rawValue: item.tag)
    else { return free && !state.working }
    item.title = command.title
    if command == .save {
      return state.editing != nil
        && !state.revised.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    guard free else { return false }
    if command == .history { return !state.busy }
    guard home else { return false }
    if command == .cancel {
      if !state.recording && state.retainedAudio == nil || state.transcribing {
        item.title = t("Avbryt")
      }
      return state.busy && state.stage != .cancelling
    }
    if command == .record {
      if state.recording { item.title = t("Stopp og lag tekst") }
      if case .failure = state.stage {
        item.title = t("Prøv igjen")
        return true
      }
      return (!state.busy && m.busy == nil && !Dictation.shared.hasWork) || state.recording
    }
    guard !state.busy, let row = state.focus(m) else { return false }
    let raw = m.rawShown.contains(row.id)
    switch command {
    case .listen, .forward, .back: return state.canPlay(row) && !editableResponder
    case .copy: if raw { item.title = t("Kopier originaltekst") }
    case .read: if state.player.reading { item.title = t("Stopp opplesing") }
    case .bookmark: if state.stars.contains(row.id) { item.title = t("Fjern bokmerke") }
    case .original: if row.raw.isEmpty { return false }; if raw { item.title = t("Vis bearbeidet tekst") }
    case .edit: if m.busy == row.id { return false }
    case .delete: if state.isDraft(row) { item.title = t("Forkast utkast …") }
    default: break
    }
    return command == .copy || command == .edit || !editableResponder
  }

  private var canCopyRow: Bool {
    let m = AppModel.shared
    return window?.isKeyWindow == true && window?.attachedSheet == nil && m.i.onboardingDone
      && !m.forceOnboarding && m.page == "hjem" && !editableResponder && !state.busy
      && state.editing == nil && state.removal == nil && state.focus(m) != nil
  }

  @objc func copySelectionOrRow(_ sender: NSMenuItem) {
    // Native selection, including in other windows and sheets, always goes first.
    let board = state.pasteboard
    let old = board.changeCount
    if board.name == .general { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: sender) }
    guard board.changeCount == old, canCopyRow, let row = state.focus(.shared) else { return }
    state.copy(row, .shared)
  }

  @objc func invoke(_ item: NSMenuItem) {
    guard validateMenuItem(item), let command = GlassAction(rawValue: item.tag) else { return }
    let m = AppModel.shared
    switch command {
    case .record:
      if case .failure = state.stage { state.retry(m) } else { state.record(m) }
    case .cancel: state.cancelOperation()
    case .history: state.toggleHistory(m)
    case .save: if let row = state.editing { state.save(row, in: m) }
    default:
      guard let row = state.focus(m) else { return }
      let player = state.player
      switch command {
      case .copy: state.copy(row, m)
      case .edit: state.edit(row)
      case .bookmark: state.star(row)
      case .original: state.toggleVersion(row, m)
      case .delete: state.remove(row)
      case .listen: player.toggle(row)
      case .read: player.read(row, text: state.version(row, m).text)
      case .forward, .back:
        let from = player.id == row.id ? player.fraction : 0
        player.seek(row, position: from + (command == .back ? -5 : 5) / max(0.01, row.seconds))
      default: break
      }
    }
  }
}
