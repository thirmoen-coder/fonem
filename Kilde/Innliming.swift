import AppKit
import ApplicationServices
import Carbon.HIToolbox

// ============================================================
//  Hvor teksten skal (appen foran, tekstfeltet, teksten rundt
//  markøren) og selve innlimingen: utklippstavla lånes, ⌘V
//  sendes, og det som lå der fra før legges tilbake.
// ============================================================

struct Fokus {
  var buntID = ""
  var appnavn = ""
  var vindustittel = ""
  var kategori: Appkategori = .annet
  var erKI = false               // KI-prat og terminaler: bare lett rydding
  var kjentTekstfelt: Bool? = nil // nil = vet ikke (nettapper uten tilgjengelighetstre)
  var foran: String? = nil       // teksten rett før markøren
  var etter: String? = nil       // teksten rett etter
  var markert: String? = nil
  var sikkertFelt = false        // passordfelt — rør ikke
  var notatblokk = false         // Fonems egen notatblokk har tastaturet
}

enum Innliming {

  /// Merke på hendelser appen selv sender, så hurtigtastlytteren ikke reagerer på dem.
  static let egetMerke: Int64 = 0x7461_6C65  // «tale»

  // MARK: Hva står foran?

  static func fokus() -> Fokus {
    // Notatblokka har tastaturet uten at Fonem er appen foran: da er det den teksten skal inn i.
    if let notat = Notatblokk.delt.fokus() { return notat }
    var f = Fokus()
    guard let app = NSWorkspace.shared.frontmostApplication else { return f }
    f.buntID = app.bundleIdentifier ?? ""
    f.appnavn = app.localizedName ?? ""

    if AXIsProcessTrusted() {
      let axApp = AXUIElementCreateApplication(app.processIdentifier)
      // Nettbaserte apper (Slack, Discord, VS Code …) bygger tilgjengelighetstreet først når noen ber om det.
      AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
      AXUIElementSetMessagingTimeout(axApp, 0.25)

      if let vindu = element(axApp, kAXFocusedWindowAttribute), let tittel = tekst(vindu, kAXTitleAttribute) {
        f.vindustittel = tittel
      }
      if let felt = element(axApp, kAXFocusedUIElementAttribute) {
        AXUIElementSetMessagingTimeout(felt, 0.25)
        let rolle = tekst(felt, kAXRoleAttribute) ?? ""
        let underrolle = tekst(felt, kAXSubroleAttribute) ?? ""
        f.sikkertFelt = underrolle == (kAXSecureTextFieldSubrole as String)
        let tekstroller: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
        let ikkeTekst: Set<String> = ["AXButton", "AXImage", "AXList", "AXOutline", "AXTable", "AXRow", "AXMenuBar", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXSlider", "AXToolbar", "AXTabGroup"]
        var omraade: CFTypeRef?
        let harMarkor = AXUIElementCopyAttributeValue(felt, kAXSelectedTextRangeAttribute as CFString, &omraade) == .success
        if tekstroller.contains(rolle) || harMarkor { f.kjentTekstfelt = true }
        else if ikkeTekst.contains(rolle) { f.kjentTekstfelt = false }

        if harMarkor, !f.sikkertFelt, let omraade, CFGetTypeID(omraade) == AXValueGetTypeID() {
          var r = CFRange()
          if AXValueGetValue(omraade as! AXValue, .cfRange, &r), let hele = tekst(felt, kAXValueAttribute) {
            let ns = hele as NSString
            if r.location >= 0, r.location <= ns.length, r.location + r.length <= ns.length {
              let start = max(0, r.location - 120)
              f.foran = ns.substring(with: NSRange(location: start, length: r.location - start))
              let slutt = r.location + r.length
              f.etter = ns.substring(with: NSRange(location: slutt, length: min(60, ns.length - slutt)))
              if r.length > 0 { f.markert = ns.substring(with: NSRange(location: r.location, length: min(r.length, 6000))) }
            }
          }
        }
        if f.markert == nil, let m = tekst(felt, kAXSelectedTextAttribute), !m.isEmpty { f.markert = String(m.prefix(6000)) }
      } else if f.buntID == "com.apple.finder" {
        f.kjentTekstfelt = false
      }
    }
    (f.kategori, f.erKI) = Appkategorier.finn(buntID: f.buntID, tittel: f.vindustittel)
    return f
  }

  private static func element(_ e: AXUIElement, _ attr: String) -> AXUIElement? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
  }

  private static func tekst(_ e: AXUIElement, _ attr: String) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
    return v as? String
  }

  // MARK: Tilpass teksten til det som står rundt markøren

  static let smaaord: Set<String> = [
    "jeg", "vi", "du", "dere", "det", "den", "de", "han", "hun", "og", "men", "så", "for", "at", "som", "når", "hvis", "fordi",
    "kan", "skal", "vil", "må", "bør", "har", "er", "var", "blir", "på", "i", "til", "med", "fra", "av", "om", "en", "et", "ei",
    "ikke", "også", "eller", "da", "der", "her", "dette", "disse", "min", "din", "vår", "hva", "hvor", "hvordan",
    "the", "and", "but", "so", "or", "a", "an", "we", "you", "it", "they", "he", "she", "is", "are", "was", "to", "of", "in",
    "on", "for", "with", "that", "this", "if", "when", "because", "can", "will", "should", "not", "also",
  ]

  /// Mellomrom foran, liten forbokstav midt i en setning, og ikke punktum når setningen fortsetter etter markøren.
  static func tilpass(_ tekst: String, til f: Fokus, mellomromEtter: Bool) -> String {
    var t = tekst
    guard !t.isEmpty else { return t }
    guard let foran = f.foran else {
      // Vet ikke hva som står der. Et mellomrom til slutt gjør at neste diktering henger på riktig.
      return mellomromEtter && !t.hasSuffix("\n") ? t + " " : t
    }
    let etter = f.etter ?? ""
    let sisteLinje = foran.components(separatedBy: "\n").last ?? ""
    let trimmet = sisteLinje.trimmingCharacters(in: .whitespaces)

    if trimmet.isEmpty {
      // Tomt felt eller ny linje: stor forbokstav, ingen mellomrom foran.
    } else {
      let sisteTegn = trimmet.last!
      let nySetning = ".!?:".contains(sisteTegn) || sisteTegn == "…"
      if !nySetning, let forste = t.first, forste.isUppercase {
        let forsteOrd = String(t.prefix(while: { $0.isLetter }))
        // Bare ord som helt sikkert ikke er egennavn får liten bokstav.
        if smaaord.contains(forsteOrd.lowercased()), forsteOrd != "I" {
          t = forste.lowercased() + t.dropFirst()
        }
      }
      if let rett = sisteLinje.last, !rett.isWhitespace, !"([{«\"'/-–".contains(rett) { t = " " + t }
    }

    // Fortsetter setningen etter markøren, skal det ikke stå punktum midt i den.
    let etterTrim = etter.trimmingCharacters(in: .whitespaces)
    if let neste = etterTrim.first, neste.isLetter, neste.isLowercase, t.hasSuffix("."), !t.hasSuffix("..."), !t.contains("\n") {
      t = String(t.dropLast())
    }
    if let neste = etter.first, !neste.isWhitespace, !".,!?;:)]}»".contains(neste), !t.hasSuffix(" "), !t.hasSuffix("\n") {
      t += " "
    }
    return t
  }

  // MARK: Lim inn

  /// Limer inn teksten der markøren står. Returnerer false når det ikke fantes noe å lime inn i
  /// (teksten ligger da på utklippstavla).
  @discardableResult
  static func limInn(_ tekst: String, fokus f: Fokus, trykkEnter: Bool = false) -> Bool {
    if f.notatblokk {
      Notatblokk.delt.settInn(tekst)
      return true
    }
    let tavle = NSPasteboard.general
    if f.kjentTekstfelt == false || !AXIsProcessTrusted() {
      tavle.clearContents()
      tavle.setString(tekst, forType: .string)
      return false
    }

    let gammelt = taVarePa(tavle)
    tavle.clearContents()
    tavle.setString(tekst, forType: .string)
    // Ber utklippsbehandlere om å hoppe over dette (nspasteboard.org).
    tavle.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
    tavle.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
    let vaartTall = tavle.changeCount

    trykk(tastekode(for: "v") ?? CGKeyCode(kVK_ANSI_V), flagg: .maskCommand)
    if trykkEnter {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { trykk(CGKeyCode(kVK_Return), flagg: []) }
    }

    // Legg tilbake det som lå der — men bare hvis ingen har kopiert noe nytt i mellomtiden.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
      guard tavle.changeCount == vaartTall else { return }
      leggTilbake(gammelt, tavle)
    }
    return true
  }

  static func kopier(_ tekst: String) {
    let tavle = NSPasteboard.general
    tavle.clearContents()
    tavle.setString(tekst, forType: .string)
  }

  /// Henter markert tekst ved å kopiere den (for apper som ikke oppgir markeringen selv).
  static func kopierMarkering(_ ferdig: @escaping (String?) -> Void) {
    let tavle = NSPasteboard.general
    let gammelt = taVarePa(tavle)
    let for_ = tavle.changeCount
    trykk(tastekode(for: "c") ?? CGKeyCode(kVK_ANSI_C), flagg: .maskCommand)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
      var funnet: String? = nil
      if tavle.changeCount != for_ { funnet = tavle.string(forType: .string) }
      leggTilbake(gammelt, tavle)
      ferdig(funnet?.isEmpty == false ? funnet : nil)
    }
  }

  static func taVarePa(_ tavle: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
    var ut: [[(NSPasteboard.PasteboardType, Data)]] = []
    for element in tavle.pasteboardItems ?? [] {
      var typer: [(NSPasteboard.PasteboardType, Data)] = []
      for type in element.types {
        if let data = element.data(forType: type), data.count < 24_000_000 { typer.append((type, data)) }
      }
      if !typer.isEmpty { ut.append(typer) }
    }
    return ut
  }

  static func leggTilbake(_ gammelt: [[(NSPasteboard.PasteboardType, Data)]], _ tavle: NSPasteboard) {
    tavle.clearContents()
    guard !gammelt.isEmpty else { return }
    let elementer: [NSPasteboardItem] = gammelt.map { typer in
      let e = NSPasteboardItem()
      for (type, data) in typer { e.setData(data, forType: type) }
      return e
    }
    tavle.writeObjects(elementer)
  }

  static func trykk(_ kode: CGKeyCode, flagg: CGEventFlags) {
    let kilde = CGEventSource(stateID: .combinedSessionState)
    kilde?.userData = egetMerke
    for ned in [true, false] {
      guard let h = CGEvent(keyboardEventSource: kilde, virtualKey: kode, keyDown: ned) else { continue }
      h.flags = flagg
      h.setIntegerValueField(.eventSourceUserData, value: egetMerke)
      h.post(tap: .cghidEventTap)
    }
  }

  /// Tastekoden som gir dette tegnet i det aktive tastaturoppsettet (⌘V sitter et annet sted på Dvorak).
  static func tastekode(for tegn: Character) -> CGKeyCode? {
    guard let kilde = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raa = TISGetInputSourceProperty(kilde, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let data = unsafeBitCast(raa, to: CFData.self) as Data
    let onsket = String(tegn).lowercased()
    return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> CGKeyCode? in
      guard let oppsett = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
      for kode in 0..<50 {
        var dode: UInt32 = 0
        var lengde = 0
        var tegnUt = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
          oppsett, UInt16(kode), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
          OptionBits(kUCKeyTranslateNoDeadKeysBit), &dode, 4, &lengde, &tegnUt)
        if status == noErr, lengde > 0, String(utf16CodeUnits: tegnUt, count: lengde).lowercased() == onsket {
          return CGKeyCode(kode)
        }
      }
      return nil
    }
  }
}

enum Appkategorier {
  private static let personlig: Set<String> = [
    "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "com.facebook.archon", "com.facebook.archon.developerID",
    "ru.keepcoder.Telegram", "org.telegram.desktop", "com.hnc.Discord", "org.whispersystems.signal-desktop",
    "com.apple.iChat", "com.snapchat.Snapchat", "com.burbn.instagram",
  ]
  private static let jobb: Set<String> = [
    "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams", "com.linkedin.LinkedIn",
  ]
  private static let epost: Set<String> = [
    "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
    "com.google.Gmail", "com.airmailapp.airmail2", "it.bloop.airmail2", "com.mimestream.Mimestream", "org.mozilla.thunderbird",
  ]
  private static let ki: Set<String> = [
    "com.openai.chat", "com.anthropic.claudefordesktop", "ai.perplexity.mac", "com.google.Gemini",
    "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
    "org.alacritty", "co.zeit.hyper", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.microsoft.VSCode",
    "dev.zed.Zed", "com.apple.dt.Xcode",
  ]
  private static let nettlesere: Set<String> = [
    "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia", "com.brave.Browser",
    "com.microsoft.edgemac", "org.mozilla.firefox", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen",
  ]

  /// Terminaler og kodeverktøy: der er et linjeskift ofte «kjør», så teksten limes inn som én linje.
  private static let enLinje: Set<String> = [
    "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
    "org.alacritty", "co.zeit.hyper", "com.github.wez.wezterm", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf",
    "com.microsoft.VSCode", "dev.zed.Zed", "com.apple.dt.Xcode",
  ]
  static func erEnLinje(_ buntID: String) -> Bool { enLinje.contains(buntID) }

  static func finn(buntID: String, tittel: String) -> (Appkategori, Bool) {
    if ki.contains(buntID) { return (.annet, true) }
    if epost.contains(buntID) { return (.epost, false) }
    if jobb.contains(buntID) { return (.jobb, false) }
    if personlig.contains(buntID) { return (.personlig, false) }
    if nettlesere.contains(buntID) {
      let t = tittel.lowercased()
      for n in ["chatgpt", "claude", "gemini", "perplexity", "copilot", "grok"] where t.contains(n) { return (.annet, true) }
      for n in ["gmail", "outlook", "proton mail", "fastmail", "– e-post", "- mail", "innboks", "inbox"] where t.contains(n) { return (.epost, false) }
      for n in ["slack", "microsoft teams", "linkedin"] where t.contains(n) { return (.jobb, false) }
      for n in ["whatsapp", "messenger", "instagram", "discord", "telegram", "snapchat", "signal"] where t.contains(n) { return (.personlig, false) }
    }
    return (.annet, false)
  }
}
