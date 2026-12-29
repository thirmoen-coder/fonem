import AppKit
import Carbon.HIToolbox

// ============================================================
//  Listens to the keyboard system-wide (requires Accessibility).
//
//  The listener runs on its own thread, so the keyboard never stutters even
//  if the rest of the app is busy. It only does the simplest thing:
//  recognizes the hotkey and reports it. All timing (press, hold,
//  double-press) is decided in Dictation.
// ============================================================

final class Hotkey: @unchecked Sendable {

  enum Event {
    case down(command: Bool)   // the hotkey was pressed (command = ⌃ held at the same time)
    case up                   // … and released
    case command              // ⌃ added while the hotkey is held
    case interrupted            // another key was pressed while the hotkey is held
    case handsFree              // space while the hotkey is held
    case esc
    case startMeeting           // ⌃⇧⌘M (start only)
    case pasteLast              // ⌃⌘V
    case copyLast           // ⌃⌘C
    case notepad            // ⌥ S
    case polish               // ⌥ 1
    case captured(code: Int, flags: UInt64, choice: HotkeyChoice, shortcutLabel: String)
    case captureCancelled
  }

  /// Called on the main thread.
  var onEvent: ((Event) -> Void)?

  // The modifiers that count when a combination is compared.
  static let shift: UInt64 = 0x0002_0000
  static let control: UInt64 = 0x0004_0000
  static let option: UInt64 = 0x0008_0000
  static let command: UInt64 = 0x0010_0000
  static let fn: UInt64 = 0x0080_0000
  static let meetingFlags = control | shift | command
  static let meetingKey = kVK_ANSI_M
  static func meetingShortcut(_ settings: Settings) -> String {
    if settings.hotkey == .custom && settings.customKeyCode == meetingKey && settings.customModifiers == meetingFlags { return "" }
    return "⌃⇧⌘M"
  }
  static let relevant: UInt64 = shift | control | option | command
  // Low-level bits that tell right from left.
  private static let rightOptionBit: UInt64 = 0x40
  private static let rightCommandBit: UInt64 = 0x10

  private let lock = NSLock()
  private var choice: HotkeyChoice = .fn
  private var customCode = -1
  private var customFlags: UInt64 = 0
  private var isHolding = false
  private var sessionActive = false
  private var isCapturing = false
  private var capturedMaxFlags: UInt64 = 0
  private var capturedFn = false
  private var capturedRight: HotkeyChoice?
  private var swallowKeyUp: Set<Int64> = []
  /// Mouse buttons are stored as a custom key with code 1000 + button number (2 = the middle button).
  static let mouseButtonBase = 1000
  private var swallowMouseUp: Set<Int64> = []
  // fn as the hotkey: the press is stopped here, so macOS does not open the emoji picker when the key is released.
  private var blockFn = false
  // ⌥ S and ⌥ 1 are only listened for when those features are turned on.
  private var noteKey = false
  private var polishKey = false
  private var fnSwallowed = false

  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var runLoop: CFRunLoop?

  var isRunning: Bool {
    lock.lock(); defer { lock.unlock() }
    guard let port else { return false }
    return CGEvent.tapIsEnabled(tap: port)
  }

  func store(_ i: Settings) {
    lock.lock()
    choice = i.hotkey
    customCode = i.customKeyCode
    customFlags = i.customModifiers & Self.relevant
    blockFn = i.hotkey == .fn && i.blockEmoji
    noteKey = i.notepad
    polishKey = i.polish
    isHolding = false
    lock.unlock()
  }

  /// Dictation reports when something is in progress, so esc cancels instead of going to the frontmost app.
  func setSessionActive(_ isOn: Bool) {
    lock.lock(); sessionActive = isOn; lock.unlock()
  }

  /// The next combination pressed is captured and reported back (to «velg egen hurtigtast», choose your own hotkey).
  func startCapture() {
    lock.lock()
    isCapturing = true
    capturedMaxFlags = 0
    capturedFn = false
    capturedRight = nil
    isHolding = false
    lock.unlock()
  }

  func stopCapture() {
    lock.lock(); isCapturing = false; lock.unlock()
  }

  // MARK: Start and stop

  /// Tries to start the listener. Returns false when the app lacks Accessibility.
  @discardableResult
  func start() -> Bool {
    lock.lock()
    if let port, CGEvent.tapIsEnabled(tap: port) { lock.unlock(); return true }
    lock.unlock()
    halt()
    guard AXIsProcessTrusted() else { return false }

    let eventMask: CGEventMask =
      (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
      | (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
    let me = Unmanaged.passUnretained(self).toOpaque()
    guard
      let new = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: eventMask,
        callback: { _, type, event, refcon in
          guard let refcon else { return Unmanaged.passUnretained(event) }
          let h = Unmanaged<Hotkey>.fromOpaque(refcon).takeUnretainedValue()
          return h.receive(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me)
    else { return false }

    let k = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, new, 0)
    lock.lock()
    port = new
    source = k
    lock.unlock()

    let thread = Thread { [weak self] in
      let l = CFRunLoopGetCurrent()
      CFRunLoopAddSource(l, k, .commonModes)
      CGEvent.tapEnable(tap: new, enable: true)
      self?.lock.lock()
      self?.runLoop = l
      self?.lock.unlock()
      CFRunLoopRun()
    }
    thread.name = "app.fonem.hurtigtast"
    thread.qualityOfService = .userInteractive
    thread.start()
    return true
  }

  func halt() {
    lock.lock()
    let p = port, k = source, l = runLoop
    port = nil
    source = nil
    runLoop = nil
    isHolding = false
    lock.unlock()
    if let p { CGEvent.tapEnable(tap: p, enable: false) }
    if let l {
      if let k { CFRunLoopRemoveSource(l, k, .commonModes) }
      CFRunLoopStop(l)
    }
    if let p { CFMachPortInvalidate(p) }
  }

  // MARK: The events (on the listener thread)

  private func emit(_ h: Event) {
    DispatchQueue.main.async { [weak self] in self?.onEvent?(h) }
  }

  /// Returns true when the event should be swallowed (not reach the frontmost app).
  private func receive(_ type: CGEventType, _ e: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      lock.lock()
      let p = port
      // Events may have been lost while the listener was off. If the key is still held, the recording
      // continues. If it has been released, we report it, so the dictation is not left hanging.
      if isHolding, !(isHeldNow?() ?? isKeyHeldNow()) {
        isHolding = false
        fnSwallowed = false
        emit(.up)
      }
      lock.unlock()
      if let p { CGEvent.tapEnable(tap: p, enable: true) }
      return false
    }
    // What the app itself sends (⌘V when pasting) goes straight through.
    if e.getIntegerValueField(.eventSourceUserData) == Paster.ownMarker { return false }

    if type == .otherMouseDown || type == .otherMouseUp {
      lock.lock()
      defer { lock.unlock() }
      return mouseButton(e.getIntegerValueField(.mouseEventButtonNumber), down: type == .otherMouseDown)
    }

    let code = e.getIntegerValueField(.keyboardEventKeycode)
    let flags = e.flags.rawValue
    let mod = flags & Self.relevant

    lock.lock()
    defer { lock.unlock() }

    if isCapturing { return capture(type, code, flags) }

    switch type {
    case .flagsChanged:
      return handleFlagsChanged(code, flags, mod)

    case .keyDown:
      let isRepeat = e.getIntegerValueField(.keyboardEventAutorepeat) != 0
      if choice == .custom, customCode >= 0, code == Int64(customCode), mod == customFlags {
        if !isHolding, !isRepeat {
          isHolding = true
          emit(.down(command: false))
        }
        swallowKeyUp.insert(code)
        return true
      }
      if isHolding {
        if code == Int64(kVK_Space) {
          if !isRepeat { emit(.handsFree) }
          swallowKeyUp.insert(code)
          return true
        }
        if code == Int64(kVK_Escape) {
          if !isRepeat { emit(.esc) }
          swallowKeyUp.insert(code)
          return true
        }
        if !isRepeat { emit(.interrupted) }
        return false
      }
      if code == Int64(kVK_Escape), sessionActive, mod == 0 {
        if !isRepeat { emit(.esc) }
        swallowKeyUp.insert(code)
        return true
      }
      if mod == Self.meetingFlags, code == Int64(Self.meetingKey) {
        if !isRepeat { emit(.startMeeting) }
        swallowKeyUp.insert(code)
        return true
      }
      if mod == (Self.control | Self.command) {
        if code == Int64(kVK_ANSI_V) {
          if !isRepeat { emit(.pasteLast) }
          swallowKeyUp.insert(code)
          return true
        }
        if code == Int64(kVK_ANSI_C) {
          if !isRepeat { emit(.copyLast) }
          swallowKeyUp.insert(code)
          return true
        }
      }
      if mod == Self.option {
        if noteKey, code == Int64(kVK_ANSI_S) {
          if !isRepeat { emit(.notepad) }
          swallowKeyUp.insert(code)
          return true
        }
        if polishKey, code == Int64(kVK_ANSI_1) {
          if !isRepeat { emit(.polish) }
          swallowKeyUp.insert(code)
          return true
        }
      }
      return false

    case .keyUp:
      if choice == .custom, customCode >= 0, code == Int64(customCode), isHolding {
        isHolding = false
        swallowKeyUp.remove(code)
        emit(.up)
        return true
      }
      return swallowKeyUp.remove(code) != nil

    default:
      return false
    }
  }

  /// The middle button and side buttons on the mouse (button 2 and up). The left and right buttons never get here.
  /// Returns true when the press is ours and should be swallowed.
  private func mouseButton(_ button: Int64, down: Bool) -> Bool {
    guard button >= 2, button <= 31 else { return false }
    if isCapturing {
      if down {
        swallowMouseUp.insert(button)
        finishCapture(Self.mouseButtonBase + Int(button), 0, .custom)
      }
      return true
    }
    if !down, swallowMouseUp.remove(button) != nil {
      if isHolding, choice == .custom, customCode == Self.mouseButtonBase + Int(button) {
        isHolding = false
        emit(.up)
      }
      return true
    }
    guard choice == .custom, customCode == Self.mouseButtonBase + Int(button), down else { return false }
    if !isHolding {
      isHolding = true
      emit(.down(command: false))
    }
    swallowMouseUp.insert(button)
    return true
  }

  /// For tests: a mouse button press straight into the interpretation. Returns true when it would have been swallowed.
  func testMouse(_ button: Int, down: Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return mouseButton(Int64(button), down: down)
  }

  /// Asks the system whether the hotkey is held right now (the lock is held).
  private func isKeyHeldNow() -> Bool {
    let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
    switch choice {
    case .fn: return flags & Self.fn != 0
    case .rightOption: return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_RightOption))
    case .rightCommand: return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_RightCommand))
    case .controlOption: return flags & (Self.control | Self.option) == (Self.control | Self.option)
    case .custom:
      if customCode >= Self.mouseButtonBase, let button = CGMouseButton(rawValue: UInt32(customCode - Self.mouseButtonBase)) {
        return CGEventSource.buttonState(.combinedSessionState, button: button)
      }
      if customCode >= 0 { return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(customCode)) }
      return customFlags != 0 && flags & customFlags == customFlags
    }
  }

  /// For tests: answers “is the key held now?” instead of asking the system.
  var isHeldNow: (() -> Bool)?

  /// For tests: puts a key event straight into the interpretation. Nothing is sent to the system.
  /// Returns true when the event would have been swallowed.
  func testInput(_ type: CGEventType, code: Int = 0, flags: UInt64 = 0, isRepeat: Bool = false, marker: Int64 = 0) -> Bool {
    guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type != .keyUp) else { return false }
    if type == .flagsChanged || type == .keyDown || type == .keyUp { e.type = type }
    e.flags = CGEventFlags(rawValue: flags)
    if isRepeat { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    if marker != 0 { e.setIntegerValueField(.eventSourceUserData, value: marker) }
    return receive(type, e)
  }

  /// Returns true when the event should be swallowed. That applies only to the fn key itself, and only when
  /// the press is ours: fn + arrow, fn + F-keys and fn together with ⌘ ⌥ ⇧ go to the system as before.
  private func handleFlagsChanged(_ code: Int64, _ flags: UInt64, _ mod: UInt64) -> Bool {
    switch choice {
    case .fn, .rightOption, .rightCommand:
      let (keyStroke, bottom, ownBit): (Int, Bool, UInt64)
      switch choice {
      case .fn: (keyStroke, bottom, ownBit) = (kVK_Function, flags & Self.fn != 0, 0)
      case .rightOption: (keyStroke, bottom, ownBit) = (kVK_RightOption, flags & Self.rightOptionBit != 0, Self.option)
      default: (keyStroke, bottom, ownBit) = (kVK_RightCommand, flags & Self.rightCommandBit != 0, Self.command)
      }
      if code == Int64(keyStroke) {
        let others = mod & ~ownBit
        if bottom, !isHolding {
          // If ⇧ ⌥ or ⌘ is already held, this is a different shortcut. ⌃ alone means command mode.
          if others == 0 {
            isHolding = true
            emit(.down(command: false))
          } else if others == Self.control {
            isHolding = true
            emit(.down(command: true))
          }
        } else if !bottom, isHolding {
          isHolding = false
          emit(.up)
        }
        guard choice == .fn else { return false }
        if bottom {
          if isHolding, blockFn { fnSwallowed = true }
          return fnSwallowed
        }
        // The release is only swallowed when the press was too, so the frontmost app never sees half a press.
        let swallow = fnSwallowed
        fnSwallowed = false
        return swallow
      } else if isHolding {
        let others = mod & ~ownBit
        if others == Self.control, code == Int64(kVK_Control) || code == Int64(kVK_RightControl) {
          emit(.command)
        } else if others != 0 {
          emit(.interrupted)
        }
      }

    case .controlOption, .custom:
      if choice == .custom, customCode >= 0 {
        // Key + modifiers: when the modifiers are released, the combination is released.
        if isHolding, mod & customFlags != customFlags {
          isHolding = false
          emit(.up)
        }
        return false
      }
      let wanted = choice == .controlOption ? (Self.control | Self.option) : customFlags
      guard wanted != 0 else { return false }
      if !isHolding {
        if mod == wanted {
          isHolding = true
          emit(.down(command: false))
        }
      } else if mod & wanted != wanted {
        isHolding = false
        emit(.up)
      } else if mod != wanted {
        // Something more was added: ⇧ means command mode, anything else is a different shortcut.
        if mod & ~wanted == Self.shift { emit(.command) } else { emit(.interrupted) }
      }
    }
    return false
  }

  // MARK: Capture a new combination

  private func capture(_ type: CGEventType, _ code: Int64, _ flags: UInt64) -> Bool {
    let mod = flags & Self.relevant
    switch type {
    case .flagsChanged:
      if code == Int64(kVK_Function) {
        if flags & Self.fn != 0 { capturedFn = true } else if capturedFn, capturedMaxFlags == 0 {
          finishCapture(-1, 0, .fn)
        }
        return true
      }
      if code == Int64(kVK_RightOption), flags & Self.rightOptionBit != 0, mod == Self.option { capturedRight = .rightOption }
      else if code == Int64(kVK_RightCommand), flags & Self.rightCommandBit != 0, mod == Self.command { capturedRight = .rightCommand }
      else if mod != 0, mod.nonzeroBitCount > 1 { capturedRight = nil }
      if mod != 0 {
        capturedMaxFlags |= mod
      } else if capturedMaxFlags != 0 {
        if let h = capturedRight, capturedMaxFlags.nonzeroBitCount == 1 {
          finishCapture(-1, 0, h)
        } else if capturedMaxFlags == (Self.control | Self.option) {
          finishCapture(-1, capturedMaxFlags, .controlOption)
        } else {
          finishCapture(-1, capturedMaxFlags, .custom)
        }
      }
      return true
    case .keyDown:
      swallowKeyUp.insert(code)
      if code == Int64(kVK_Escape), mod == 0 {
        isCapturing = false
        emit(.captureCancelled)
        return true
      }
      // An ordinary key alone cannot be the hotkey — then it could never be typed.
      if mod != 0, mod.nonzeroBitCount <= 2 { finishCapture(Int(code), mod, .custom) }
      return true
    case .keyUp:
      swallowKeyUp.remove(code)
      return true
    default:
      return false
    }
  }

  private func finishCapture(_ code: Int, _ flags: UInt64, _ v: HotkeyChoice) {
    isCapturing = false
    capturedMaxFlags = 0
    capturedFn = false
    capturedRight = nil
    // The key name is looked up in the keyboard layout, and that must happen on the main thread.
    DispatchQueue.main.async { [weak self] in
      self?.onEvent?(.captured(code: code, flags: flags, choice: v, shortcutLabel: Self.shortcutLabel(choice: v, code: code, flags: flags)))
    }
  }

  // MARK: How a combination is written

  static func shortcutLabel(_ i: Settings) -> String {
    shortcutLabel(choice: i.hotkey, code: i.customKeyCode, flags: i.customModifiers)
  }

  static func shortcutLabel(choice: HotkeyChoice, code: Int, flags: UInt64) -> String {
    switch choice {
    case .fn: return "fn"
    case .rightOption: return t("høyre ⌥")
    case .rightCommand: return t("høyre ⌘")
    case .controlOption: return "⌃ ⌥"
    case .custom:
      var parts: [String] = []
      if flags & control != 0 { parts.append("⌃") }
      if flags & option != 0 { parts.append("⌥") }
      if flags & shift != 0 { parts.append("⇧") }
      if flags & command != 0 { parts.append("⌘") }
      if code >= 0 { parts.append(keyName(code)) }
      return parts.isEmpty ? t("ikke valgt") : parts.joined(separator: " ")
    }
  }

  static func keyName(_ code: Int) -> String {
    if code >= mouseButtonBase {
      let button = code - mouseButtonBase
      return button == 2 ? t("midtknappen") : t("museknapp \(button + 1)")
    }
    let fixedNames: [Int: String] = [
      kVK_Space: t("mellomrom"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "esc",
      kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
      kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
      kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
      kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]
    if let n = fixedNames[code] { return n }
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return t("tast \(code)") }
    let data = unsafeBitCast(raw, to: CFData.self) as Data
    let chars: String? = data.withUnsafeBytes { buf in
      guard let config = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
      var deadKeyState: UInt32 = 0
      var length = 0
      var out = [UniChar](repeating: 0, count: 4)
      let status = UCKeyTranslate(
        config, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
        &deadKeyState, 4, &length, &out)
      guard status == noErr, length > 0 else { return nil }
      return String(utf16CodeUnits: out, count: length)
    }
    let t = (chars ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    return t.isEmpty ? "tast \(code)" : t
  }
}
