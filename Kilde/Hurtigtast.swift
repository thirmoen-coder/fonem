import AppKit
import Carbon.HIToolbox

// ============================================================
//  Lytter på tastaturet i hele systemet (krever Tilgjengelighet).
//
//  Lytteren går på sin egen tråd, så tastaturet aldri hakker selv
//  om resten av appen har det travelt. Den gjør bare det enkleste:
//  kjenner igjen hurtigtasten og sier fra. All timing (trykk, hold,
//  dobbelttrykk) avgjøres i Diktering.
// ============================================================

final class Hurtigtast: @unchecked Sendable {

  enum Hendelse {
    case ned(kommando: Bool)   // hurtigtasten ble trykket (kommando = ⌃ holdt samtidig)
    case opp                   // … og sluppet
    case kommando              // ⌃ lagt til mens hurtigtasten holdes
    case forstyrret            // en annen tast ble trykket mens hurtigtasten holdes
    case handsfri              // mellomrom mens hurtigtasten holdes
    case esc
    case limSiste              // ⌃⌘V
    case kopierSiste           // ⌃⌘C
    case notatblokk            // ⌥ S
    case finpuss               // ⌥ 1
    case fanget(kode: Int, flagg: UInt64, valg: Hurtigtastvalg, visning: String)
    case fangstAvbrutt
  }

  /// Kalles på hovedtråden.
  var vedHendelse: ((Hendelse) -> Void)?

  // Modifikatorene som teller når en kombinasjon sammenlignes.
  static let skift: UInt64 = 0x0002_0000
  static let kontroll: UInt64 = 0x0004_0000
  static let option: UInt64 = 0x0008_0000
  static let kommando: UInt64 = 0x0010_0000
  static let fn: UInt64 = 0x0080_0000
  static let relevante: UInt64 = skift | kontroll | option | kommando
  // Maskinnære biter som skiller høyre fra venstre.
  private static let hoyreOptionBit: UInt64 = 0x40
  private static let hoyreKommandoBit: UInt64 = 0x10

  private let las = NSLock()
  private var valg: Hurtigtastvalg = .fn
  private var egenKode = -1
  private var egneFlagg: UInt64 = 0
  private var holdt = false
  private var oktAktiv = false
  private var fanger = false
  private var fangMaks: UInt64 = 0
  private var fangFn = false
  private var fangHoyre: Hurtigtastvalg?
  private var svelgOpp: Set<Int64> = []
  /// Museknapper lagres som egendefinert tast med kode 1000 + knappenummer (2 = midtknappen).
  static let museknappStart = 1000
  private var svelgMuseOpp: Set<Int64> = []
  // fn som hurtigtast: trykket stoppes her, så macOS ikke åpner emojivelgeren når tasten slippes.
  private var sperrFn = false
  // ⌥ S og ⌥ 1 lyttes bare etter når funksjonene er slått på.
  private var notatTast = false
  private var finpussTast = false
  private var fnSvelget = false

  private var port: CFMachPort?
  private var kilde: CFRunLoopSource?
  private var lokke: CFRunLoop?

  var kjorer: Bool {
    las.lock(); defer { las.unlock() }
    guard let port else { return false }
    return CGEvent.tapIsEnabled(tap: port)
  }

  func sett(_ i: Innstillinger) {
    las.lock()
    valg = i.hurtigtast
    egenKode = i.egenTastekode
    egneFlagg = i.egneModifikatorer & Self.relevante
    sperrFn = i.hurtigtast == .fn && i.sperrEmoji
    notatTast = i.notatblokk
    finpussTast = i.finpuss
    holdt = false
    las.unlock()
  }

  /// Diktering sier fra når noe pågår, så esc avbryter i stedet for å gå til appen foran.
  func settOktAktiv(_ paa: Bool) {
    las.lock(); oktAktiv = paa; las.unlock()
  }

  /// Neste kombinasjon som trykkes, fanges og meldes tilbake (til «velg egen hurtigtast»).
  func startFangst() {
    las.lock()
    fanger = true
    fangMaks = 0
    fangFn = false
    fangHoyre = nil
    holdt = false
    las.unlock()
  }

  func stoppFangst() {
    las.lock(); fanger = false; las.unlock()
  }

  // MARK: Start og stopp

  /// Prøver å starte lytteren. Returnerer false når appen mangler Tilgjengelighet.
  @discardableResult
  func start() -> Bool {
    las.lock()
    if let port, CGEvent.tapIsEnabled(tap: port) { las.unlock(); return true }
    las.unlock()
    stopp()
    guard AXIsProcessTrusted() else { return false }

    let maske: CGEventMask =
      (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
      | (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
    let meg = Unmanaged.passUnretained(self).toOpaque()
    guard
      let ny = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: maske,
        callback: { _, type, hendelse, refcon in
          guard let refcon else { return Unmanaged.passUnretained(hendelse) }
          let h = Unmanaged<Hurtigtast>.fromOpaque(refcon).takeUnretainedValue()
          return h.taImot(type, hendelse) ? nil : Unmanaged.passUnretained(hendelse)
        }, userInfo: meg)
    else { return false }

    let k = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, ny, 0)
    las.lock()
    port = ny
    kilde = k
    las.unlock()

    let traad = Thread { [weak self] in
      let l = CFRunLoopGetCurrent()
      CFRunLoopAddSource(l, k, .commonModes)
      CGEvent.tapEnable(tap: ny, enable: true)
      self?.las.lock()
      self?.lokke = l
      self?.las.unlock()
      CFRunLoopRun()
    }
    traad.name = "app.fonem.hurtigtast"
    traad.qualityOfService = .userInteractive
    traad.start()
    return true
  }

  func stopp() {
    las.lock()
    let p = port, k = kilde, l = lokke
    port = nil
    kilde = nil
    lokke = nil
    holdt = false
    las.unlock()
    if let p { CGEvent.tapEnable(tap: p, enable: false) }
    if let l {
      if let k { CFRunLoopRemoveSource(l, k, .commonModes) }
      CFRunLoopStop(l)
    }
    if let p { CFMachPortInvalidate(p) }
  }

  // MARK: Hendelsene (på lyttetråden)

  private func meld(_ h: Hendelse) {
    DispatchQueue.main.async { [weak self] in self?.vedHendelse?(h) }
  }

  /// Returnerer true når hendelsen skal svelges (ikke nå appen foran).
  private func taImot(_ type: CGEventType, _ e: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      las.lock()
      let p = port
      // Hendelser kan ha gått tapt mens lytteren var av. Holdes tasten fortsatt, går opptaket
      // videre. Er den sluppet, sier vi fra, så dikteringen ikke blir hengende.
      if holdt, !(holdesNaa?() ?? tastHoldesNaa()) {
        holdt = false
        fnSvelget = false
        meld(.opp)
      }
      las.unlock()
      if let p { CGEvent.tapEnable(tap: p, enable: true) }
      return false
    }
    // Det appen selv sender (⌘V ved innliming) skal rett gjennom.
    if e.getIntegerValueField(.eventSourceUserData) == Innliming.egetMerke { return false }

    if type == .otherMouseDown || type == .otherMouseUp {
      las.lock()
      defer { las.unlock() }
      return museknapp(e.getIntegerValueField(.mouseEventButtonNumber), ned: type == .otherMouseDown)
    }

    let kode = e.getIntegerValueField(.keyboardEventKeycode)
    let flagg = e.flags.rawValue
    let mod = flagg & Self.relevante

    las.lock()
    defer { las.unlock() }

    if fanger { return fang(type, kode, flagg) }

    switch type {
    case .flagsChanged:
      return flaggEndret(kode, flagg, mod)

    case .keyDown:
      let gjentak = e.getIntegerValueField(.keyboardEventAutorepeat) != 0
      if valg == .egendefinert, egenKode >= 0, kode == Int64(egenKode), mod == egneFlagg {
        if !holdt, !gjentak {
          holdt = true
          meld(.ned(kommando: false))
        }
        svelgOpp.insert(kode)
        return true
      }
      if holdt {
        if kode == Int64(kVK_Space) {
          if !gjentak { meld(.handsfri) }
          svelgOpp.insert(kode)
          return true
        }
        if kode == Int64(kVK_Escape) {
          if !gjentak { meld(.esc) }
          svelgOpp.insert(kode)
          return true
        }
        if !gjentak { meld(.forstyrret) }
        return false
      }
      if kode == Int64(kVK_Escape), oktAktiv, mod == 0 {
        if !gjentak { meld(.esc) }
        svelgOpp.insert(kode)
        return true
      }
      if mod == (Self.kontroll | Self.kommando) {
        if kode == Int64(kVK_ANSI_V) {
          if !gjentak { meld(.limSiste) }
          svelgOpp.insert(kode)
          return true
        }
        if kode == Int64(kVK_ANSI_C) {
          if !gjentak { meld(.kopierSiste) }
          svelgOpp.insert(kode)
          return true
        }
      }
      if mod == Self.option {
        if notatTast, kode == Int64(kVK_ANSI_S) {
          if !gjentak { meld(.notatblokk) }
          svelgOpp.insert(kode)
          return true
        }
        if finpussTast, kode == Int64(kVK_ANSI_1) {
          if !gjentak { meld(.finpuss) }
          svelgOpp.insert(kode)
          return true
        }
      }
      return false

    case .keyUp:
      if valg == .egendefinert, egenKode >= 0, kode == Int64(egenKode), holdt {
        holdt = false
        svelgOpp.remove(kode)
        meld(.opp)
        return true
      }
      return svelgOpp.remove(kode) != nil

    default:
      return false
    }
  }

  /// Midtknappen og sideknappene på musa (knapp 2 og oppover). Venstre og høyre knapp kommer aldri hit.
  /// Returnerer true når trykket er vårt og skal svelges.
  private func museknapp(_ knapp: Int64, ned: Bool) -> Bool {
    guard knapp >= 2, knapp <= 31 else { return false }
    if fanger {
      if ned {
        svelgMuseOpp.insert(knapp)
        ferdigFanget(Self.museknappStart + Int(knapp), 0, .egendefinert)
      }
      return true
    }
    if !ned, svelgMuseOpp.remove(knapp) != nil {
      if holdt, valg == .egendefinert, egenKode == Self.museknappStart + Int(knapp) {
        holdt = false
        meld(.opp)
      }
      return true
    }
    guard valg == .egendefinert, egenKode == Self.museknappStart + Int(knapp), ned else { return false }
    if !holdt {
      holdt = true
      meld(.ned(kommando: false))
    }
    svelgMuseOpp.insert(knapp)
    return true
  }

  /// Til tester: et museknapptrykk rett inn i tolkingen. Returnerer true når det ville blitt svelget.
  func testMus(_ knapp: Int, ned: Bool) -> Bool {
    las.lock()
    defer { las.unlock() }
    return museknapp(Int64(knapp), ned: ned)
  }

  /// Spør systemet om hurtigtasten holdes akkurat nå (låsen er tatt).
  private func tastHoldesNaa() -> Bool {
    let flagg = CGEventSource.flagsState(.combinedSessionState).rawValue
    switch valg {
    case .fn: return flagg & Self.fn != 0
    case .hoyreOption: return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_RightOption))
    case .hoyreKommando: return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_RightCommand))
    case .kontrollOption: return flagg & (Self.kontroll | Self.option) == (Self.kontroll | Self.option)
    case .egendefinert:
      if egenKode >= Self.museknappStart, let knapp = CGMouseButton(rawValue: UInt32(egenKode - Self.museknappStart)) {
        return CGEventSource.buttonState(.combinedSessionState, button: knapp)
      }
      if egenKode >= 0 { return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(egenKode)) }
      return egneFlagg != 0 && flagg & egneFlagg == egneFlagg
    }
  }

  /// Til tester: svarer på «holdes tasten nå?» i stedet for å spørre systemet.
  var holdesNaa: (() -> Bool)?

  /// Til tester: legger en tastehendelse rett inn i tolkingen. Ingenting sendes til systemet.
  /// Returnerer true når hendelsen ville blitt svelget.
  func testInn(_ type: CGEventType, kode: Int = 0, flagg: UInt64 = 0, gjentak: Bool = false, merke: Int64 = 0) -> Bool {
    guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kode), keyDown: type != .keyUp) else { return false }
    if type == .flagsChanged || type == .keyDown || type == .keyUp { e.type = type }
    e.flags = CGEventFlags(rawValue: flagg)
    if gjentak { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    if merke != 0 { e.setIntegerValueField(.eventSourceUserData, value: merke) }
    return taImot(type, e)
  }

  /// Returnerer true når hendelsen skal svelges. Det gjelder bare fn-tasten selv, og bare når
  /// trykket er vårt: fn + pil, fn + F-taster og fn sammen med ⌘ ⌥ ⇧ går til systemet som før.
  private func flaggEndret(_ kode: Int64, _ flagg: UInt64, _ mod: UInt64) -> Bool {
    switch valg {
    case .fn, .hoyreOption, .hoyreKommando:
      let (tast, nede, egenBit): (Int, Bool, UInt64)
      switch valg {
      case .fn: (tast, nede, egenBit) = (kVK_Function, flagg & Self.fn != 0, 0)
      case .hoyreOption: (tast, nede, egenBit) = (kVK_RightOption, flagg & Self.hoyreOptionBit != 0, Self.option)
      default: (tast, nede, egenBit) = (kVK_RightCommand, flagg & Self.hoyreKommandoBit != 0, Self.kommando)
      }
      if kode == Int64(tast) {
        let andre = mod & ~egenBit
        if nede, !holdt {
          // Holdes ⇧ ⌥ eller ⌘ fra før, er dette en annen snarvei. ⌃ alene betyr kommandomodus.
          if andre == 0 {
            holdt = true
            meld(.ned(kommando: false))
          } else if andre == Self.kontroll {
            holdt = true
            meld(.ned(kommando: true))
          }
        } else if !nede, holdt {
          holdt = false
          meld(.opp)
        }
        guard valg == .fn else { return false }
        if nede {
          if holdt, sperrFn { fnSvelget = true }
          return fnSvelget
        }
        // Slippet svelges bare når trykket også ble det, så appen foran aldri ser et halvt trykk.
        let svelg = fnSvelget
        fnSvelget = false
        return svelg
      } else if holdt {
        let andre = mod & ~egenBit
        if andre == Self.kontroll, kode == Int64(kVK_Control) || kode == Int64(kVK_RightControl) {
          meld(.kommando)
        } else if andre != 0 {
          meld(.forstyrret)
        }
      }

    case .kontrollOption, .egendefinert:
      if valg == .egendefinert, egenKode >= 0 {
        // Tast + modifikatorer: slippes modifikatorene, er kombinasjonen sluppet.
        if holdt, mod & egneFlagg != egneFlagg {
          holdt = false
          meld(.opp)
        }
        return false
      }
      let onsket = valg == .kontrollOption ? (Self.kontroll | Self.option) : egneFlagg
      guard onsket != 0 else { return false }
      if !holdt {
        if mod == onsket {
          holdt = true
          meld(.ned(kommando: false))
        }
      } else if mod & onsket != onsket {
        holdt = false
        meld(.opp)
      } else if mod != onsket {
        // Noe mer ble lagt til: ⇧ betyr kommandomodus, alt annet er en annen snarvei.
        if mod & ~onsket == Self.skift { meld(.kommando) } else { meld(.forstyrret) }
      }
    }
    return false
  }

  // MARK: Fang en ny kombinasjon

  private func fang(_ type: CGEventType, _ kode: Int64, _ flagg: UInt64) -> Bool {
    let mod = flagg & Self.relevante
    switch type {
    case .flagsChanged:
      if kode == Int64(kVK_Function) {
        if flagg & Self.fn != 0 { fangFn = true } else if fangFn, fangMaks == 0 {
          ferdigFanget(-1, 0, .fn)
        }
        return true
      }
      if kode == Int64(kVK_RightOption), flagg & Self.hoyreOptionBit != 0, mod == Self.option { fangHoyre = .hoyreOption }
      else if kode == Int64(kVK_RightCommand), flagg & Self.hoyreKommandoBit != 0, mod == Self.kommando { fangHoyre = .hoyreKommando }
      else if mod != 0, mod.nonzeroBitCount > 1 { fangHoyre = nil }
      if mod != 0 {
        fangMaks |= mod
      } else if fangMaks != 0 {
        if let h = fangHoyre, fangMaks.nonzeroBitCount == 1 {
          ferdigFanget(-1, 0, h)
        } else if fangMaks == (Self.kontroll | Self.option) {
          ferdigFanget(-1, fangMaks, .kontrollOption)
        } else {
          ferdigFanget(-1, fangMaks, .egendefinert)
        }
      }
      return true
    case .keyDown:
      svelgOpp.insert(kode)
      if kode == Int64(kVK_Escape), mod == 0 {
        fanger = false
        meld(.fangstAvbrutt)
        return true
      }
      // En vanlig tast alene kan ikke være hurtigtast — da ville den aldri kunne skrives.
      if mod != 0, mod.nonzeroBitCount <= 2 { ferdigFanget(Int(kode), mod, .egendefinert) }
      return true
    case .keyUp:
      svelgOpp.remove(kode)
      return true
    default:
      return false
    }
  }

  private func ferdigFanget(_ kode: Int, _ flagg: UInt64, _ v: Hurtigtastvalg) {
    fanger = false
    fangMaks = 0
    fangFn = false
    fangHoyre = nil
    // Tastenavnet slås opp i tastaturoppsettet, og det må skje på hovedtråden.
    DispatchQueue.main.async { [weak self] in
      self?.vedHendelse?(.fanget(kode: kode, flagg: flagg, valg: v, visning: Self.visning(valg: v, kode: kode, flagg: flagg)))
    }
  }

  // MARK: Hvordan en kombinasjon skrives

  static func visning(_ i: Innstillinger) -> String {
    visning(valg: i.hurtigtast, kode: i.egenTastekode, flagg: i.egneModifikatorer)
  }

  static func visning(valg: Hurtigtastvalg, kode: Int, flagg: UInt64) -> String {
    switch valg {
    case .fn: return "fn"
    case .hoyreOption: return t("høyre ⌥")
    case .hoyreKommando: return t("høyre ⌘")
    case .kontrollOption: return "⌃ ⌥"
    case .egendefinert:
      var deler: [String] = []
      if flagg & kontroll != 0 { deler.append("⌃") }
      if flagg & option != 0 { deler.append("⌥") }
      if flagg & skift != 0 { deler.append("⇧") }
      if flagg & kommando != 0 { deler.append("⌘") }
      if kode >= 0 { deler.append(tastenavn(kode)) }
      return deler.isEmpty ? t("ikke valgt") : deler.joined(separator: " ")
    }
  }

  static func tastenavn(_ kode: Int) -> String {
    if kode >= museknappStart {
      let knapp = kode - museknappStart
      return knapp == 2 ? t("midtknappen") : t("museknapp \(knapp + 1)")
    }
    let faste: [Int: String] = [
      kVK_Space: t("mellomrom"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "esc",
      kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
      kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
      kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
      kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]
    if let n = faste[kode] { return n }
    guard let kilde = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raa = TISGetInputSourceProperty(kilde, kTISPropertyUnicodeKeyLayoutData)
    else { return t("tast \(kode)") }
    let data = unsafeBitCast(raa, to: CFData.self) as Data
    let tegn: String? = data.withUnsafeBytes { buf in
      guard let oppsett = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
      var dode: UInt32 = 0
      var lengde = 0
      var ut = [UniChar](repeating: 0, count: 4)
      let status = UCKeyTranslate(
        oppsett, UInt16(kode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
        &dode, 4, &lengde, &ut)
      guard status == noErr, lengde > 0 else { return nil }
      return String(utf16CodeUnits: ut, count: lengde)
    }
    let t = (tegn ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    return t.isEmpty ? "tast \(kode)" : t
  }
}
