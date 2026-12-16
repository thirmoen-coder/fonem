import AppKit
import ApplicationServices
import Carbon.HIToolbox

// ============================================================
//  Where the text should go (the frontmost app, the text field, the text around
//  the cursor) and the paste itself: the clipboard is borrowed, ⌘V
//  is sent, and whatever was there before is put back.
// ============================================================

struct FocusInfo {
  var bundleID = ""
  var appName = ""
  var windowTitle = ""
  var category: AppCategory = .other
  var isAI = false               // AI chats and terminals: only light cleanup
  var isKnownTextField: Bool? = nil // nil = unknown (web apps without an accessibility tree)
  var before: String? = nil       // the text right before the cursor
  var after: String? = nil       // the text right after
  var selectedText: String? = nil
  var field: AXUIElement?
  var pid: pid_t?
  var caret: Int?
  var isSecureField = false        // password field — do not touch
  var notepad = false         // Fonem's own notepad has the keyboard
}

// A queued shortcut may arrive long after it was posted. Start the grace
// period when the string is requested, including in apps without AX support.
private final class PasteText: NSObject, NSPasteboardItemDataProvider {
  let value: String
  private let lock = NSLock()
  private var readAt: TimeInterval?
  init(_ value: String) { self.value = value }
  var firstRead: TimeInterval? {
    lock.lock(); defer { lock.unlock() }
    return readAt
  }
  func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                  provideDataForType type: NSPasteboard.PasteboardType) {
    guard type == .string, item.setString(value, forType: type) else { return }
    lock.lock()
    if readAt == nil { readAt = ProcessInfo.processInfo.systemUptime }
    lock.unlock()
  }
}

enum Paster {

  /// Marker on events the app sends itself, so the hotkey listener ignores them.
  static let ownMarker: Int64 = 0x7461_6C65  // «tale»

  // MARK: What is in front?

  static func focus(includeField: Bool = true) -> FocusInfo {
    // The notepad has the keyboard without Fonem being the frontmost app: then that is where the text goes.
    if let note = Notepad.shared.focus() { return note }
    var f = FocusInfo()
    guard let app = NSWorkspace.shared.frontmostApplication else { return f }
    f.pid = app.processIdentifier
    f.bundleID = app.bundleIdentifier ?? ""
    f.appName = app.localizedName ?? ""

    if AXIsProcessTrusted() {
      let axApp = AXUIElementCreateApplication(app.processIdentifier)
      // Web-based apps (Slack, Discord, VS Code …) build the accessibility tree only when someone asks for it.
      AXUIElementSetMessagingTimeout(axApp, 0.25)
      AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

      if let win = element(axApp, kAXFocusedWindowAttribute) {
        AXUIElementSetMessagingTimeout(win, 0.25)
        f.windowTitle = text(win, kAXTitleAttribute) ?? ""
      }
      if includeField, let field = element(axApp, kAXFocusedUIElementAttribute) {
        f.field = field
        AXUIElementSetMessagingTimeout(field, 0.25)
        let role = text(field, kAXRoleAttribute) ?? ""
        let subrole = text(field, kAXSubroleAttribute) ?? ""
        f.isSecureField = subrole == (kAXSecureTextFieldSubrole as String)
        let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
        let nonTextRoles: Set<String> = ["AXButton", "AXImage", "AXList", "AXOutline", "AXTable", "AXRow", "AXMenuBar", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXSlider", "AXToolbar", "AXTabGroup"]
        var span: CFTypeRef?
        let hasCaret = AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &span) == .success
        if textRoles.contains(role) || hasCaret { f.isKnownTextField = true }
        else if nonTextRoles.contains(role) { f.isKnownTextField = false }

        if hasCaret, !f.isSecureField, let span, CFGetTypeID(span) == AXValueGetTypeID() {
          var r = CFRange()
          if AXValueGetValue(span as! AXValue, .cfRange, &r), let fullText = text(field, kAXValueAttribute) {
            let ns = fullText as NSString
            if r.location >= 0, r.location <= ns.length, r.location + r.length <= ns.length {
              f.caret = r.location
              let start = max(0, r.location - 120)
              f.before = ns.substring(with: NSRange(location: start, length: r.location - start))
              let end = r.location + r.length
              f.after = ns.substring(with: NSRange(location: end, length: min(60, ns.length - end)))
              if r.length > 0 { f.selectedText = ns.substring(with: NSRange(location: r.location, length: min(r.length, 6000))) }
            }
          }
        }
        if !f.isSecureField, f.selectedText == nil, let m = text(field, kAXSelectedTextAttribute), !m.isEmpty { f.selectedText = String(m.prefix(6000)) }
      } else if f.bundleID == "com.apple.finder" {
        f.isKnownTextField = false
      }
    }
    (f.category, f.isAI) = AppCategories.find(bundleID: f.bundleID, heading: f.windowTitle)
    return f
  }

  private static func element(_ e: AXUIElement, _ attr: String) -> AXUIElement? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
  }

  private static func text(_ e: AXUIElement, _ attr: String) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
    return v as? String
  }

  // MARK: Fit the text to what surrounds the cursor

  static let smallWords: Set<String> = [
    "jeg", "vi", "du", "dere", "det", "den", "de", "han", "hun", "og", "men", "så", "for", "at", "som", "når", "hvis", "fordi",
    "kan", "skal", "vil", "må", "bør", "har", "er", "var", "blir", "på", "i", "til", "med", "fra", "av", "om", "en", "et", "ei",
    "ikke", "også", "eller", "da", "der", "her", "dette", "disse", "min", "din", "vår", "hva", "hvor", "hvordan",
    "the", "and", "but", "so", "or", "a", "an", "we", "you", "it", "they", "he", "she", "is", "are", "was", "to", "of", "in",
    "on", "for", "with", "that", "this", "if", "when", "because", "can", "should", "not", "also",
    "mitt", "mine", "ditt", "dine", "vårt", "våre", "hennes", "deres", "meg", "deg", "seg", "oss", "dem", "noe", "noen", "ingen", "alle", "alt",
    "mye", "mange", "mer", "mest", "bare", "nå", "etter", "før", "over", "under", "ved", "uten", "mot", "mellom", "hos", "enn", "hvem", "hvorfor",
    "hvilken", "hvilke", "siden", "selv", "kunne", "skulle", "ville", "måtte", "burde", "hadde", "ble", "være", "vært", "derfor", "dermed", "altså",
    "kanskje", "egentlig", "faktisk", "fortsatt", "veldig", "litt", "helt", "ellers", "samtidig", "dersom", "mens", "inn", "ut", "opp", "ned",
    "får", "fikk", "gjør", "går", "kommer", "bruker", "tror", "synes", "mener", "å",
    "there", "their", "our", "my", "your", "which", "while", "then", "than", "from", "at", "by", "as", "be", "been", "have", "has", "had", "do", "does", "would", "could",
  ]

  /// The text as it looks in the middle of a sentence: a small word gets a lowercase first letter.
  /// Names («Hans»), abbreviations («IT-avdelingen») and the English “I” keep their capital.
  static func continued(_ text: String) -> String {
    guard let initial = text.first, initial.isUppercase else { return text }
    let first = String(text.prefix(while: { $0.isLetter }))
    let rest = text.dropFirst(first.count)
    guard smallWords.contains(first.lowercased()), first.dropFirst().allSatisfy(\.isLowercase) else { return text }
    if first == "I" {
      // “I will”, “I'm” — but «I morgen», «I dag».
      guard let space = rest.first, space.isWhitespace else { return text }
      let next = String(rest.drop(while: { $0.isWhitespace }).prefix(while: { $0.isLetter })).lowercased()
      let english: Set<String> = ["am", "was", "do", "did", "had", "have", "can", "see", "need", "want", "got", "get", "think", "know", "will", "would", "like", "love", "just", "also", "really", "mean", "guess", "hope", "send", "let", "put", "ring", "bring", "went", "say", "said"]
      guard next.count >= 2, !english.contains(next), LanguageBlend.isNorwegian(next) else { return text }
    }
    return initial.lowercased() + text.dropFirst()
  }

  /// A space in front, a lowercase first letter mid-sentence, and no period when the sentence continues after the cursor.
  static func adapt(_ text: String, to f: FocusInfo, spaceAfter: Bool) -> String {
    var t = text
    guard !t.isEmpty else { return t }
    guard let before = f.before else {
      // Don't know what is there. A trailing space makes the next dictation attach correctly.
      return spaceAfter && !t.hasSuffix("\n") && t.last.map(Script.isCJK) != true ? t + " " : t
    }
    let after = f.after ?? ""
    let lastLine = before.components(separatedBy: "\n").last ?? ""
    let trimmed = lastLine.trimmingCharacters(in: .whitespaces)

    if trimmed.isEmpty {
      // Empty field or new line: capital first letter, no space in front.
    } else {
      let lastChar = trimmed.last!
      // After a bullet, a prompt («❯», «%») or a finished quote something new begins.
      let closed = trimmed.reversed().drop(while: { "\"»”)]'".contains($0) }).first ?? lastChar
      let bullet = trimmed.count == 1 && !lastChar.isLetter && !lastChar.isNumber && !"([{«\"".contains(lastChar) || "❯%$>#•*+".contains(lastChar)
      if !".!?:…".contains(closed), !bullet { t = continued(t) }
      if let prevChar = lastLine.last, !prevChar.isWhitespace, !"([{«\"'/-–".contains(prevChar), !Script.isCJK(prevChar), t.first.map(Script.isCJK) != true { t = " " + t }
    }

    // If the sentence continues after the cursor, there should be no period in the middle of it.
    let afterTrimmed = after.trimmingCharacters(in: .whitespaces)
    if let next = afterTrimmed.first, next.isLetter, next.isLowercase, t.hasSuffix("."), !t.hasSuffix("..."), !t.contains("\n") {
      t = String(t.dropLast())
    }
    // Already punctuation after the cursor: one is enough.
    if let next = after.first, ".!?,;:。、！？".contains(next), t.hasSuffix(".") || t.hasSuffix("。"), !t.hasSuffix("...") { t = String(t.dropLast()) }
    if let next = after.first, !next.isWhitespace, !".,!?;:)]}»".contains(next), !t.hasSuffix(" "), !t.hasSuffix("\n"), !Script.isCJK(next), t.last.map(Script.isCJK) != true {
      t += " "
    }
    return t
  }

  // MARK: Paste

  /// Sending is opt-in. Require the same accessible field AND evidence that
  /// the requested paste arrived at the original insertion point.
  static func received(_ text: String, from old: FocusInfo, now new: FocusInfo) -> Bool {
    guard !text.isEmpty, old.pid != nil, old.pid == new.pid,
      old.isKnownTextField == true, new.isKnownTextField == true,
      !old.isSecureField, !new.isSecureField, new.selectedText?.isEmpty != false,
      let a = old.field, let b = new.field, CFEqual(a, b),
      let start = old.caret, new.caret == start + text.utf16.count,
      let before = new.before, !before.isEmpty, new.after == old.after else { return false }
    return ((old.before ?? "") + text).hasSuffix(before)
  }

  static func canPaste(_ f: FocusInfo, frontPID: pid_t?) -> Bool {
    f.pid != nil && f.pid == frontPID && !f.isSecureField && f.isKnownTextField != false
  }

  /// Pastes the text at the cursor. Returns false when there was nothing to paste into
  /// (the text is then left on the clipboard).
  @discardableResult
  static func paste(_ text: String, focus f: FocusInfo, pressEnter: Bool = false) -> Bool {
    if f.notepad {
      Notepad.shared.insert(text)
      return true
    }
    let pasteboard = NSPasteboard.general
    if !canPaste(f, frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier) || !AXIsProcessTrusted() {
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
      return false
    }

    // Two dictations right after each other: what is on the clipboard now may be the first text. What was there before it is put back.
    let prior = lastPaste.flatMap { pasteboard.changeCount == $0.change ? $0.prior : nil } ?? preserve(pasteboard)
    let item = NSPasteboardItem()
    let provider = PasteText(text)
    item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
    item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
    pasteboard.clearContents()
    guard item.setDataProvider(provider, forTypes: [.string]), pasteboard.writeObjects([item]) else {
      copy(text)
      return false
    }
    let ourChangeCount = pasteboard.changeCount

    // Snapshotting a large clipboard can take time. Never send the shortcut to another app.
    guard canPaste(f, frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier),
      pasteboard.changeCount == ourChangeCount else {
      lastPaste = nil
      return false
    }
    lastPaste = (ourChangeCount, prior, provider, ProcessInfo.processInfo.systemUptime)
    presses(keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
    if pressEnter {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
        guard !AppCore.quitting, !Dictation.shared.hasWork, Store.settings.value.pressEnter else { return }
        guard pasteboard.changeCount == ourChangeCount, received(text, from: f, now: focus()),
          NSWorkspace.shared.frontmostApplication?.processIdentifier == f.pid else {
          Dictation.shared.showCard(Card(kind: .hint, heading: t("Enter ble ikke trykket"),
            text: t("Sjekk tekstfeltet før du sender selv."), seconds: 5))
          return
        }
        presses(CGKeyCode(kVK_Return), flags: [])
      }
    }

    scheduleRestore(ourChangeCount)
    return true
  }

  private static var lastPaste: (change: Int, prior: [[(NSPasteboard.PasteboardType, Data)]],
                                 provider: PasteText, started: TimeInterval)?

  // A clipboard manager can also request the text, so retain a grace period.
  static func waitForRead(age: TimeInterval, sinceRead: TimeInterval?, pressure: Bool) -> TimeInterval {
    let left = max(0, 12 - age)
    guard let sinceRead else { return min(left, 0.25) }
    return min(left, max(0, (pressure ? 3.0 : 0.9) - sinceRead))
  }

  static func remainingPasteDelay() -> TimeInterval {
    guard let pending = lastPaste, NSPasteboard.general.changeCount == pending.change else { return 0 }
    let now = ProcessInfo.processInfo.systemUptime
    return waitForRead(age: now - pending.started, sinceRead: pending.provider.firstRead.map { now - $0 },
                       pressure: DictationPerformance.underPressure)
  }

  private static func scheduleRestore(_ change: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, remainingPasteDelay())) {
      guard let pending = lastPaste, pending.change == change else { return }
      let board = NSPasteboard.general
      guard board.changeCount == change else { lastPaste = nil; return }
      if remainingPasteDelay() > 0 { scheduleRestore(change); return }
      lastPaste = nil
      putBack(pending.prior, board)
    }
  }

  static func copy(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  /// Gets the selected text by copying it (for apps that don't report the selection themselves).
  static func copySelection(_ done: @escaping (String?) -> Void) {
    let pasteboard = NSPasteboard.general
    let prior = preserve(pasteboard)
    let initialChangeCount = pasteboard.changeCount
    presses(keyCode(for: "c") ?? CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
      var found: String? = nil
      if pasteboard.changeCount != initialChangeCount { found = pasteboard.string(forType: .string) }
      putBack(prior, pasteboard)
      done(found?.isEmpty == false ? found : nil)
    }
  }

  static func preserve(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
    var out: [[(NSPasteboard.PasteboardType, Data)]] = []
    for element in pasteboard.pasteboardItems ?? [] {
      var types: [(NSPasteboard.PasteboardType, Data)] = []
      for type in element.types {
        if let data = element.data(forType: type), data.count < 24_000_000 { types.append((type, data)) }
      }
      if !types.isEmpty { out.append(types) }
    }
    return out
  }

  static func putBack(_ prior: [[(NSPasteboard.PasteboardType, Data)]], _ pasteboard: NSPasteboard) {
    pasteboard.clearContents()
    guard !prior.isEmpty else { return }
    let items: [NSPasteboardItem] = prior.map { types in
      let e = NSPasteboardItem()
      for (type, data) in types { e.setData(data, forType: type) }
      return e
    }
    pasteboard.writeObjects(items)
  }

  static func presses(_ code: CGKeyCode, flags: CGEventFlags) {
    let source = CGEventSource(stateID: .combinedSessionState)
    source?.userData = ownMarker
    for down in [true, false] {
      guard let h = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
      h.flags = flags
      h.setIntegerValueField(.eventSourceUserData, value: ownMarker)
      h.post(tap: .cghidEventTap)
    }
  }

  /// The key code that produces this character in the active keyboard layout (⌘V is elsewhere on Dvorak).
  static func keyCode(for chars: Character) -> CGKeyCode? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let data = unsafeBitCast(raw, to: CFData.self) as Data
    let wanted = String(chars).lowercased()
    return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> CGKeyCode? in
      guard let config = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
      for code in 0..<50 {
        var deadKeyState: UInt32 = 0
        var length = 0
        var charsOut = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
          config, UInt16(code), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
          OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, 4, &length, &charsOut)
        if status == noErr, length > 0, String(utf16CodeUnits: charsOut, count: length).lowercased() == wanted {
          return CGKeyCode(code)
        }
      }
      return nil
    }
  }
}

enum AppCategories {
  private static let personal: Set<String> = [
    "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "com.facebook.archon", "com.facebook.archon.developerID",
    "ru.keepcoder.Telegram", "org.telegram.desktop", "com.hnc.Discord", "org.whispersystems.signal-desktop",
    "com.apple.iChat", "com.snapchat.Snapchat", "com.burbn.instagram",
  ]
  private static let work: Set<String> = [
    "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams", "com.linkedin.LinkedIn",
  ]
  private static let email: Set<String> = [
    "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
    "com.google.Gmail", "com.airmailapp.airmail2", "it.bloop.airmail2", "com.mimestream.Mimestream", "org.mozilla.thunderbird",
  ]
  private static let ai: Set<String> = [
    "com.openai.chat", "com.anthropic.claudefordesktop", "ai.perplexity.mac", "com.google.Gemini",
    "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
    "org.alacritty", "co.zeit.hyper", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.microsoft.VSCode",
    "dev.zed.Zed", "com.apple.dt.Xcode",
  ]
  private static let browsers: Set<String> = [
    "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia", "com.brave.Browser",
    "com.microsoft.edgemac", "org.mozilla.firefox", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen",
  ]

  /// Terminals and code tools: there a line break often means “run”, so the text is pasted as a single line.
  private static let singleLineApps: Set<String> = [
    "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
    "org.alacritty", "co.zeit.hyper", "com.github.wez.wezterm", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf",
    "com.microsoft.VSCode", "dev.zed.Zed", "com.apple.dt.Xcode",
  ]
  static func isSingleLine(_ bundleID: String) -> Bool { singleLineApps.contains(bundleID) }

  static func find(bundleID: String, heading: String) -> (AppCategory, Bool) {
    if ai.contains(bundleID) { return (.other, true) }
    if email.contains(bundleID) { return (.email, false) }
    if work.contains(bundleID) { return (.work, false) }
    if personal.contains(bundleID) { return (.personal, false) }
    if browsers.contains(bundleID) {
      let t = heading.lowercased()
      for n in ["chatgpt", "claude", "gemini", "perplexity", "copilot", "grok"] where t.contains(n) { return (.other, true) }
      for n in ["gmail", "outlook", "proton mail", "fastmail", "– e-post", "- mail", "innboks", "inbox"] where t.contains(n) { return (.email, false) }
      for n in ["slack", "microsoft teams", "linkedin"] where t.contains(n) { return (.work, false) }
      for n in ["whatsapp", "messenger", "instagram", "discord", "telegram", "snapchat", "signal"] where t.contains(n) { return (.personal, false) }
    }
    return (.other, false)
  }
}
