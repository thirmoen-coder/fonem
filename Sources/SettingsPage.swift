import SwiftUI

// ============================================================
//  Keep all six settings tabs in the content area. The window
//  toolbar collapses longer titles into overflow at small widths.
// ============================================================

struct SettingsPage: View {
  @ObservedObject var m: AppModel

  private static let tabs = [
    ("generelt", t("Generelt")), ("lyd", t("Lyd")), ("tekst", t("Tekst")), ("modell", t("Modell")), ("personvern", t("Personvern")), ("om", t("Om")),
  ]

  var body: some View {
    Side {
      if Look.isPaper {
        Text(t("Innstillinger"))
          .font(.system(size: 30, weight: .semibold)).tracking(-0.85)
          .accessibilityAddTraits(.isHeader)
          .padding(.top, 13).padding(.bottom, 14)
      }
      ChoiceBar(t("Del av innstillingene"), Self.tabs, selection: $m.selectedTab, large: true)
        .padding(.bottom, Look.isPaper ? 24 : 0)
      VStack(alignment: .leading, spacing: 0) {
        switch m.selectedTab {
        case "lyd": AudioTab(m: m)
        case "tekst": TextTab(m: m)
        case "modell": ModelTab(m: m)
        case "personvern": PrivacyTab(m: m)
        case "om": AboutTab(m: m)
        default: GeneralTab(m: m)
        }
      }
    }
    .navigationTitle(t("Innstillinger"))
    .confirmationDialog(t("Slette all historikk?"), isPresented: $m.confirmDeleteAll, titleVisibility: .visible) {
      Button(t("Slett alt"), role: .destructive) { m.deleteHistory(includingStats: false) }
      Button(t("Slett alt, og nullstill tallene under Innsikt"), role: .destructive) { m.deleteHistory(includingStats: true) }
      Button(t("Avbryt"), role: .cancel) {}
    } message: {
      Text(t("Dikteringer og lydopptak fjernes fra Macen. Møter og notatblokken beholdes. Det kan ikke angres."))
    }
    .onChange(of: m.selectedTab) {
      m.cancelCapture()
      m.stopMicTest()
    }
    .onDisappear {
      m.cancelCapture()
      m.stopMicTest()
    }
  }
}

/// A toggle with no visible label (the label is in the row), but with a name for VoiceOver.
struct ToggleRow: View {
  let name: String
  let isOn: Binding<Bool>
  var isDisabled = false

  var body: some View {
    Toggle(name, isOn: isOn)
      .toggleStyle(.switch)
      .tint(Look.control)
      .labelsHidden()
      .disabled(isDisabled)
  }
}

// MARK: - General

/// Picks the hotkey: one of the presets, or a custom one captured from the keyboard.
struct HotkeyPicker: View {
  @ObservedObject var m: AppModel

  private var choice: Binding<HotkeyChoice> {
    Binding(get: { m.i.hotkey }, set: { new in m.store { $0.hotkey = new } })
  }

  var body: some View {
    if m.isCapturingKey {
      Text(t("Trykk tasten, kombinasjonen eller museknappen …"))
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(Look.accent)
      Button(t("Avbryt")) { m.cancelCapture() }.capsuleButton()
    } else {
      Picker(t("Hurtigtast"), selection: choice) {
        Text("fn (🌐)").tag(HotkeyChoice.fn)
        Text(t("Høyre ⌥ option")).tag(HotkeyChoice.rightOption)
        Text(t("Høyre ⌘ kommando")).tag(HotkeyChoice.rightCommand)
        Text(t("⌃ kontroll + ⌥ option")).tag(HotkeyChoice.controlOption)
        if !m.i.customDisplay.isEmpty || m.i.hotkey == .custom {
          Text(t("Egen: \(m.i.hotkey == .custom ? m.hotkey : Hotkey.shortcutLabel(choice: .custom, code: m.i.customKeyCode, flags: m.i.customModifiers))")).tag(HotkeyChoice.custom)
        }
      }
      .menuLook()
      .fixedSize()
      Button(t("Velg egen …")) { m.captureKey() }.capsuleButton()
    }
  }
}

struct GeneralTab: View {
  @ObservedObject var m: AppModel


  /// The multilingual model that listens alongside the Norwegian one.
  private var support: ModelStatus? { m.models.first { $0.id == LanguageBlend.supportModel } }

  private func englishHelp(_ s: ModelStatus) -> String {
    if s.installed {
      return t("Sier du «landing page» eller «checkout» midt i en norsk setning, skrives det på engelsk. En flerspråklig modell hører på det samme opptaket. De norske ordene dine endres aldri.")
    }
    return t("Skriver engelske ord riktig midt i norske setninger. Krever \(s.info.name), \(Formatting.size(s.info.megabyte)). Lastes ned én gang og kjører uten nett.")
  }

  var body: some View {
    Surface {
      Row(heading: t("Hurtigtast"), help: t("Hold den inne mens du snakker. Slipp, og teksten limes inn.")) {
        HotkeyPicker(m: m)
      }
      if m.i.hotkey == .fn {
        Separator()
        Row(
          heading: t("Sperr emojivelgeren"),
          help: t("Fonem setter «Trykk 🌐-tasten for å» til «Ikke gjør noe» i macOS, så fn bare styrer dikteringen. Slår du av her, settes valget tilbake. Snarveier som fn + pil virker som før.")
        ) {
          ToggleRow(name: t("Sperr emojivelgeren"), isOn: m.field(\.blockEmoji))
        }
      }
      Separator()
      Row(heading: t("Språk"), help: t("Språket du snakker når du dikterer.")) {
        Picker(t("Språk"), selection: Binding(get: { m.i.language }, set: { m.changeSpokenLanguage($0) })) {
          Text(SpeechLanguage.name(SpeechLanguage.auto)).tag(SpeechLanguage.auto)
          Divider()
          ForEach(SpeechLanguage.atStart, id: \.self) { k in Text(SpeechLanguage.name(k)).tag(k) }
          Divider()
          ForEach(SpeechLanguage.otherLanguages, id: \.self) { k in Text(SpeechLanguage.name(k)).tag(k) }
        }
        .menuLook()
        .fixedSize()
      }
      if let s = m.selectedModel, !s.installed {
        Separator()
        Row(heading: t("Talemodellen mangler"), help: t("Last ned \(s.info.name) (\(Formatting.size(s.info.megabyte))) eller velg en annen modell under Modell.")) {
          if let turbo = support, turbo.installed, turbo.id != s.id {
            Button(t("Bruk Turbo")) { m.chooseSpeechModel(turbo.id) }.capsuleButton()
          }
          if m.downloading == s.id {
            Text(t("\(Int((m.downloadProgress * 100).rounded())) %"))
              .font(.system(size: 12.5))
              .monospacedDigit()
              .foregroundStyle(Look.quiet(0.7))
            Button(t("Avbryt")) { m.cancelDownload() }.capsuleButton()
          } else {
            Button { m.download(s.id) } label: { Label(t("Last ned"), systemImage: "arrow.down.circle") }
              .capsuleButton(prominent: true)
              .disabled(m.downloading != nil)
          }
        }
      }
      if let recommended = SpeechLanguage.specialists[m.i.language],
        let suggestion = m.models.first(where: { $0.id == recommended }),
        !suggestion.selected, m.selectedModel?.installed == true {
        Separator()
        Row(heading: t("Anbefalt for \(SpeechLanguage.name(m.i.language))"),
          help: t("\(suggestion.info.name) er trent på dette språket. Den bruker \(Formatting.size(suggestion.info.megabyte)) på Macen.")) {
          if suggestion.installed {
            Button(t("Bruk")) { m.chooseSpeechModel(suggestion.id) }.capsuleButton(prominent: true)
          } else if m.downloading == suggestion.id {
            Text(t("\(Int((m.downloadProgress * 100).rounded())) %")).monospacedDigit()
            Button(t("Avbryt")) { m.cancelDownload() }.capsuleButton()
          } else {
            Button { m.download(suggestion.id) } label: { Label(t("Last ned"), systemImage: "arrow.down.circle") }
              .capsuleButton().disabled(m.downloading != nil)
          }
        }
      }
      if let failure = m.downloadError {
        Banner(heading: t("Nedlastingen stoppet"), text: failure)
      }
      if SpeechLanguage.isNorwegian(m.i.language), m.selectedModel?.info.norwegian == true, let s = support {
        Separator()
        Row(heading: t("Engelske ord i norsk tale"), help: englishHelp(s)) {
          if s.installed {
            ToggleRow(name: t("Engelske ord i norsk tale"), isOn: m.field(\.fixEnglishWords))
          } else if m.downloading == s.id {
            Text(t("\(Int((m.downloadProgress * 100).rounded())) %"))
              .font(.system(size: 12.5))
              .monospacedDigit()
              .foregroundStyle(Look.quiet(0.7))
            Button(t("Avbryt")) { m.cancelDownload() }.capsuleButton()
          } else {
            Button { m.download(s.id) } label: { Label(t("Last ned"), systemImage: "arrow.down.circle") }
              .capsuleButton()
              .disabled(m.downloading != nil)
          }
        }
      }
    }

    Caption(t("Slik dikterer du"))
    Surface {
      Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 13) {
        GridRow {
          KeyCombo(m.hotkey)
          KeyHint(t("Hold og snakk. Slipp for å lime inn."))
        }
        GridRow {
          HStack(spacing: 4) { KeyCombo(m.hotkey); KeyCombo(m.hotkey) }
          KeyHint(t("Dobbelttrykk for å diktere uten å holde. Trykk én gang til for å avslutte."))
        }
        GridRow {
          HStack(spacing: 4) { KeyCombo(m.hotkey); Keycap(t("mellomrom")) }
          KeyHint(t("Lås opptaket mens du holder, så kan du slippe."))
        }
        GridRow {
          Keycap("esc")
          KeyHint(t("Avbryt. Du kan angre i noen sekunder."))
        }
        GridRow {
          HStack(spacing: 3) { Keycap("⌃"); Keycap("⌘"); Keycap("V") }
          KeyHint(t("Lim inn den siste dikteringen én gang til."))
        }
        GridRow {
          HStack(spacing: 3) { Keycap("⌃"); Keycap("⌘"); Keycap("C") }
          KeyHint(t("Kopier den siste dikteringen."))
        }
        if !Hotkey.meetingShortcut(m.i).isEmpty {
          GridRow {
            HStack(spacing: 3) { Keycap("⌃"); Keycap("⇧"); Keycap("⌘"); Keycap("M") }
            KeyHint(t("Start møtenotat. Stopp opptaket under Møter eller i menylinja."))
          }
        }
        if m.i.notepad {
          GridRow {
            HStack(spacing: 3) { Keycap("⌥"); Keycap("S") }
            KeyHint(t("Åpne eller lukk notatblokka."))
          }
        }
        if m.i.polish {
          GridRow {
            HStack(spacing: 3) { Keycap("⌥"); Keycap("1") }
            KeyHint(t("Finpuss teksten som er markert."))
          }
        }
      }
      .padding(.horizontal, Metrics.row)
      .padding(.vertical, Metrics.input)
    }

    Caption(t("Appen"))
    Surface {
      Row(heading: t("Språk i appen"), help: t("Språket i menyer og knapper. Et nytt valg gjelder når Fonem starter på nytt.")) {
        if m.wantedAppLanguage != Localization.code {
          Button(t("Start på nytt")) { m.restart() }.capsuleButton()
        }
        Picker(t("Språk i appen"), selection: m.field(\.appLanguage)) {
          Text(t("Som Macen")).tag("system")
          Text("Norsk").tag("nb")
          Text("English").tag("en")
        }
        .menuLook()
        .fixedSize()
      }
      Separator()
      Row(heading: t("Åpne Fonem ved innlogging"), help: t("Appen starter i bakgrunnen, klar i menylinja.")) {
        ToggleRow(name: t("Åpne Fonem ved innlogging"), isOn: m.field(\.launchAtLogin))
      }
      Separator()
      Row(heading: t("Vis pillen hele tiden"), help: t("Den lille pillen på skjermen. Av: den vises bare mens du dikterer.")) {
        ToggleRow(name: t("Vis pillen hele tiden"), isOn: m.field(\.alwaysShowPill))
      }
      Separator()
      Row(heading: t("Plassering av pillen"), help: t("Nederst over Dock, øverst under menylinja, eller midt på venstre eller høyre kant.")) {
        Picker(t("Plassering av pillen"), selection: m.field(\.pillPlacement)) {
          ForEach(PillPosition.allCases, id: \.self) { p in Text(p.name).tag(p) }
        }
        .menuLook()
        .fixedSize()
      }
      Separator()
      Row(heading: t("Notatblokk"), help: t("⌥ S henter fram et lite flytende notat, uansett hvilken app du står i. Skriv i det eller dikter rett inn.")) {
        ToggleRow(name: t("Notatblokk"), isOn: m.field(\.notepad))
      }
      Separator()
      if #available(macOS 26.0, *) {
        AppearanceRow(state: .shared)
      } else {
        Row(heading: t("Bakgrunn"), help: t("Bildet bak glasset i dette vinduet.")) {
          ForEach(Backdrop.known, id: \.self) { name in
            BackdropOption(name: name, selected: m.i.backdrop == name) { m.store { $0.backdrop = name } }
          }
        }
      }
    }
  }
}

struct KeyHint: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.system(size: 13))
      .foregroundStyle(Look.body(0.84))
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Light, dark or like the Mac. The same choice as in the menu at the top right.
@available(macOS 26.0, *)
private struct AppearanceRow: View {
  @ObservedObject var state: GlassState

  var body: some View {
    Row(heading: t("Utseende"), help: t("Lyst, mørkt eller som resten av Macen.")) {
      ChoiceBar(t("Utseende"), GlassState.Appearance.allCases.map { ($0, $0.title) }, selection: $state.theme)
    }
  }
}

/// The picture behind the glass on macOS 15.
struct BackdropOption: View {
  let name: String
  let selected: Bool
  let choose: () -> Void

  private static let displayNames = ["dis": t("Dis"), "natt": t("Natt"), "skifer": t("Skifer"), "grafitt": t("Grafitt"), "indigo": t("Indigo")]

  var body: some View {
    let heading = Self.displayNames[name] ?? name
    Button(action: choose) {
      Group {
        if let b = Backdrop.image(name, small: true) {
          Image(nsImage: b).resizable().scaledToFill()
        } else {
          Color.gray
        }
      }
      .frame(width: 30, height: 30)
      .clipShape(Circle())
      .overlay(Circle().strokeBorder(.white.opacity(selected ? 0.95 : 0.22), lineWidth: selected ? 2 : 0.8))
      .padding(3)
      .overlay(Circle().strokeBorder(Palette.accent.opacity(selected ? 1 : 0), lineWidth: 1.5))
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .help(heading)
    .accessibilityLabel(t("Bakgrunn: \(heading)"))
    .accessibilityAddTraits(selected ? [.isSelected] : [])
  }
}

// MARK: - Audio

struct MicrophonePicker: View {
  @ObservedObject var m: AppModel

  private var choice: Binding<String> {
    Binding(
      get: { m.microphones.contains { $0.uid == m.i.microphone } ? m.i.microphone : "" },
      set: { new in m.store { $0.microphone = new } })
  }

  var body: some View {
    Picker(t("Mikrofon"), selection: choice) {
      Text(t("Systemets valg") + (m.defaultMicrophone.isEmpty ? "" : " (\(m.defaultMicrophone))")).tag("")
      ForEach(m.microphones, id: \.uid) { e in
        Text(e.name + (e.builtIn ? t(" · innebygd") : e.isBluetooth ? " · Bluetooth" : "")).tag(e.uid)
      }
    }
    .menuLook()
    .frame(maxWidth: 300)
  }
}

/// Shows the level from the microphone while it is being tested.
struct Mikrofontest: View {
  @ObservedObject var m: AppModel
  @ObservedObject var meter: LevelMeter

  init(m: AppModel) {
    self.m = m
    self.meter = m.meter
  }

  var body: some View {
    let level = min(1, meter.level)
    HStack(spacing: 14) {
      Button { m.toggleMicTest() } label: {
        Label(meter.isOn ? t("Stopp testen") : t("Test mikrofonen"), systemImage: meter.isOn ? "stop.fill" : "mic.fill")
      }
      .capsuleButton()
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(Look.fill(0.08, glass: 0.1))
          Capsule()
            .fill(Look.success)
            .frame(width: max(0, g.size.width * level))
            .animation(.linear(duration: 0.06), value: level)
        }
      }
      .frame(height: 6)
      .accessibilityElement()
      .accessibilityLabel(t("Lydnivå"))
      .accessibilityValue(t("\(Int(level * 100)) prosent"))
      Text(meter.isOn ? (meter.level > 0.08 ? t("Hører deg") : t("Si noe …")) : "")
        .font(.system(size: 12))
        .foregroundStyle(Look.quiet(0.66))
        .frame(width: 70, alignment: .trailing)
    }
    .padding(.horizontal, Metrics.row)
    .padding(.vertical, 14)
  }
}

struct AudioTab: View {
  @ObservedObject var m: AppModel

  var body: some View {
    let isBluetooth = m.microphones.first { $0.uid == m.i.microphone }?.isBluetooth ?? false
    Surface {
      Row(
        heading: t("Mikrofon"),
        help: isBluetooth
          ? t("Trådløse mikrofoner bruker et sekund eller to på å våkne. Macens egen mikrofon tar opp imens, så du mister ingen ord.")
          : t("Den innebygde mikrofonen gir som regel best treff.")
      ) {
        MicrophonePicker(m: m)
      }
      Separator()
      Mikrofontest(m: m)
    }

    Caption(t("Lyder"))
    Surface {
      Row(heading: t("Lydeffekter"), help: t("Et lite pling når opptaket starter og stopper.")) {
        ToggleRow(name: t("Lydeffekter"), isOn: m.field(\.sounds))
      }
      if m.i.sounds {
        Separator()
        Row(heading: t("Lydstyrke")) {
          Slider(value: m.volume, in: 0.05...1)
            .frame(width: 190)
            .tint(Look.control)
            .accessibilityLabel(t("Lydstyrke"))
          IconButton(symbol: "speaker.wave.2.fill", help: t("Prøv lyden")) { m.playTestSound() }
        }
      }
      Separator()
      Row(heading: t("Demp lyden fra Macen mens du dikterer"), help: t("Musikk og video blir stille mens opptaket går, og kommer tilbake etterpå.")) {
        ToggleRow(name: t("Demp lyden fra Macen mens du dikterer"), isOn: m.field(\.muteMedia))
      }
    }
  }
}

// MARK: - Text

struct TextTab: View {
  @ObservedObject var m: AppModel

  private var cleanupHelp: String {
    switch m.i.cleanup {
    case .off: return t("Teksten limes inn akkurat slik modellen hørte den.")
    case .light: return t("Fjerner fyllord og nøling, og retter mellomrom og tegnsetting.")
    case .smart:
      return t("Som Lett, og i tillegg retter språkmodellen i macOS opp når du ombestemmer deg («klokka to, nei tre»), og setter opp lister og avsnitt. Alt skjer på Macen.")
    }
  }

  var body: some View {
    let off = m.i.cleanup == .off
    if m.i.cleanup == .smart, !m.languageModelReady {
      if #available(macOS 26.0, *) {
        Banner(heading: t("Språkmodellen er ikke klar"), text: t("\(Formatting.capitalizeFirst(m.languageModelStatus)). Fonem rydder med Lett til den er på plass."))
      } else {
        Banner(heading: t("Smart rydding krever macOS 26"), text: t("Fonem rydder med Lett på denne Macen."))
      }
    }
    Surface {
      Row(heading: t("Rydding"), help: cleanupHelp) {
        ChoiceBar(t("Rydding"), [(CleanupLevel.off, t("Av")), (.light, t("Lett")), (.smart, t("Smart"))], selection: m.field(\.cleanup))
          .fixedSize()
      }
      Separator()
      Row(heading: t("Fjern fyllord"), help: t("«Eh», «øh», «hm» og annen nøling tas bort.")) {
        ToggleRow(
          name: t("Fjern fyllord"),
          isOn: Binding(get: { m.i.removeFillerWords && !off }, set: { new in m.store { $0.removeFillerWords = new } }), isDisabled: off)
      }
      Separator()
      Row(heading: t("Talekommandoer"), help: t("Si «ny linje» eller «nytt avsnitt», så settes linjeskiftet inn i teksten.")) {
        ToggleRow(
          name: t("Talekommandoer"),
          isOn: Binding(get: { m.i.voiceCommands && !off }, set: { new in m.store { $0.voiceCommands = new } }), isDisabled: off)
      }
      Separator()
      Row(heading: t("Del i avsnitt"), help: t("Lange dikteringer deles i avsnitt, og hilsenen i en e-post får egen linje. Ordene dine endres aldri.")) {
        ToggleRow(
          name: t("Del i avsnitt"),
          isOn: Binding(get: { m.i.paragraphs && !off }, set: { new in m.store { $0.paragraphs = new } }), isDisabled: off)
      }
      Separator()
      Row(heading: t("Mellomrom etter teksten"), help: t("Så kan du diktere videre uten å trykke mellomrom først.")) {
        ToggleRow(name: t("Mellomrom etter teksten"), isOn: m.field(\.spaceAfter))
      }
      Separator()
      Row(heading: t("Lær ord av rettelsene mine"), help: t("Retter du et ord rett etter en diktering, spør Fonem om det skal inn i ordboka. Ingenting legges til uten at du sier ja.")) {
        ToggleRow(name: t("Lær ord av rettelsene mine"), isOn: m.field(\.learnWords))
      }
    }

    Caption(t("På prøve"))
    Surface {
      Row(
        heading: t("Kommandomodus"),
        help: t("Marker en tekst, hold \(m.hotkey) sammen med ⌃ og si hva som skal gjøres: «gjør den kortere», «oversett til engelsk». Krever språkmodellen i macOS.")
      ) {
        ToggleRow(name: t("Kommandomodus"), isOn: m.field(\.commandMode))
      }
      Separator()
      Row(heading: t("«Trykk enter»"), help: t("Avslutt med å si «trykk enter», så sendes meldingen med en gang teksten er limt inn.")) {
        ToggleRow(name: t("Si trykk enter for å sende"), isOn: m.field(\.pressEnter))
      }
      Separator()
      Row(
        heading: t("Finpuss"),
        help: t("Marker en tekst og trykk ⌥ 1. Skrivefeil, tegnsetting og store bokstaver rettes. Ordene dine blir stående: forslag som skriver om, forkastes. Krever språkmodellen i macOS.")
      ) {
        ToggleRow(name: t("Finpuss"), isOn: m.field(\.polish))
      }
    }
  }
}

// MARK: - Model

struct ModelRow: View {
  @ObservedObject var m: AppModel
  let s: ModelStatus

  var body: some View {
    let isDownloading = m.downloading == s.id
    let busy = m.downloading != nil && !isDownloading
    HStack(alignment: .center, spacing: 16) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 7) {
          Text(s.info.name)
            .font(.system(size: Look.isPaper ? 15 : 14, weight: .semibold))
            .foregroundStyle(Look.text)
          if s.selected, s.installed { Badge(t("I bruk"), tone: Look.accent) }
          if s.info.id == SpeechLanguage.recommendedModel(m.i.language) { Badge(t("Anbefalt")) }
          Badge(SpeechLanguage.specialistLanguage(s.id).map { SpeechLanguage.name($0) } ?? (s.info.norwegian ? t("Norsk") : t("Flere språk")))
        }
        Text("\(s.info.details) \(Formatting.size(s.info.megabyte)).")
          .font(.system(size: Look.isPaper ? 13 : 12))
          .lineSpacing(Look.isPaper ? 2 : 0)
          .foregroundStyle(Look.quiet(0.64))
          .fixedSize(horizontal: false, vertical: true)
        if isDownloading {
          if m.usingBackup {
            Text(t("Henter fra en alternativ kilde …")).font(.caption)
          }
          HStack(spacing: 10) {
            ProgressView(value: m.downloadProgress)
              .progressViewStyle(.linear)
              .accessibilityLabel(t("Laster ned \(s.info.name)"))
            Text(t("\(Int((m.downloadProgress * 100).rounded())) % av \(Formatting.size(s.info.megabyte))"))
              .font(.system(size: 11.5))
              .monospacedDigit()
              .foregroundStyle(Look.quiet(0.7))
              .fixedSize()
          }
          .padding(.top, 5)
        }
      }
      Spacer(minLength: 8)
      HStack(spacing: 8) {
        if isDownloading {
          Button(t("Avbryt")) { m.cancelDownload() }.capsuleButton()
        } else if !s.installed {
          Button { m.download(s.id) } label: { Label(t("Last ned"), systemImage: "arrow.down.circle") }
            .capsuleButton(prominent: s.selected)
            .disabled(busy)
        } else if !s.selected {
          if s.id == LanguageBlend.supportModel, LanguageBlend.support(for: m.i) != nil { Badge(t("Lytter med")) }
          if let language = SpeechLanguage.specialistLanguage(s.id), language != m.i.language {
            Button(t("Bytt til \(SpeechLanguage.name(language))")) {
              m.store {
                $0.selectLanguage(language)
                $0.selectSpeechModel(s.id)
              }
            }.capsuleButton()
          } else {
            Button(t("Bruk")) { m.chooseSpeechModel(s.id) }.capsuleButton()
          }
          IconButton(symbol: "trash", help: t("Slett \(s.info.name) fra Macen")) { m.deleteModel(s.id) }
        }
      }
      .fixedSize()
    }
    .padding(.horizontal, Metrics.row)
    .padding(.vertical, 14)
  }
}

struct ModelTab: View {
  @ObservedObject var m: AppModel

  private var releaseAfter: Binding<Int> {
    Binding(
      get: { [5, 20, 60, 0].contains(m.i.releaseModelAfterMin) ? m.i.releaseModelAfterMin : 20 },
      set: { new in m.store { $0.releaseModelAfterMin = new } })
  }

  var body: some View {
    if let failure = m.downloadError {
      Banner(heading: t("Nedlastingen stoppet"), text: failure)
    }
    Surface {
      ForEach(Array(m.models.enumerated()), id: \.element.id) { n, s in
        if n > 0 { Separator() }
        ModelRow(m: m, s: s)
      }
    }
    HelpText(t("Velg Edda for dansk og KB-Whisper for svensk. Med automatisk språkvalg kan Fonem bruke disse modellene når de er lastet ned og språket er tydelig. Modellene hentes fra Hugging Face eller Fonems reservekopi på GitHub og kjører lokalt."))
      .padding(.top, 10)

    Caption(t("Minne"))
    Surface {
      Row(
        heading: t("Slipp modellen når Fonem ikke brukes"),
        help: t("Modellene opptar én til to gigabyte minne. Første diktering etter en pause tar da et par sekunder ekstra.")
      ) {
        Picker(t("Slipp modellen etter"), selection: releaseAfter) {
          Text(t("Etter 5 minutter")).tag(5)
          Text(t("Etter 20 minutter")).tag(20)
          Text(t("Etter en time")).tag(60)
          Text(t("Aldri")).tag(0)
        }
        .menuLook()
        .fixedSize()
      }
    }
  }
}

// MARK: - Privacy

struct Paragraph: View {
  let text: LocalizedStringKey
  init(_ text: String) { self.text = LocalizedStringKey(text) }

  var body: some View {
    Text(text)
      .font(.system(size: Look.isPaper ? 14 : 13.5))
      .lineSpacing(3.5)
      .foregroundStyle(Look.body(0.86))
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct PrivacyTab: View {
  @ObservedObject var m: AppModel

  var body: some View {
    Surface {
      Paragraph(t("**Alt skjer på denne Macen.** Lyden gjøres om til tekst av en modell som kjører lokalt, og teksten ryddes av språkmodellen som følger med macOS. Ingenting av det du sier, sendes noe sted, og Fonem har ingen konto, ingen sporing og ingen kostnad. Nettet brukes bare til å hente talemodellen, til å se etter nye utgaver, og når du selv sender en tilbakemelding."))
        .padding(.horizontal, Metrics.row)
        .padding(.vertical, Metrics.input)
    }

    Caption(t("Det som lagres"))
    Surface {
      Row(heading: t("Lagre historikk"), help: Look.isPaper ? t("Tekstene du dikterer, vises under Historikk.") : t("Tekstene du dikterer, vises under Hjem.")) {
        ToggleRow(name: t("Lagre historikk"), isOn: m.field(\.saveHistory))
      }
      Separator()
      Row(heading: t("Behold opptakene i 14 dager"), help: t("Da kan du spille av en diktering og transkribere den på nytt. Eldre opptak slettes av seg selv.")) {
        ToggleRow(
          name: t("Behold opptakene i 14 dager"),
          isOn: Binding(get: { m.i.saveAudio && m.i.saveHistory }, set: { new in m.store { $0.saveAudio = new } }), isDisabled: !m.i.saveHistory)
      }
      Separator()
      Row(
        heading: t("Historikken"),
        help: m.rowCount == 0 ? t("Tom.") : t("\(Formatting.numbers(m.rowCount)) \(m.rowCount == 1 ? t("diktering") : t("dikteringer")) ligger lagret.")
      ) {
        Button { m.revealFolder() } label: { Label(t("Vis mappen"), systemImage: "folder") }.capsuleButton()
        Button(t("Slett alt …"), role: .destructive) { m.confirmDeleteAll = true }
          .capsuleButton(destructive: true)
          .disabled(m.rowCount == 0 && m.statistics == Statistics() && !Dictation.shared.hasLastText && RecordingStore.megabyte == 0)
      }
    }
    if Look.isPaper {
      // Only the start page from macOS 26 has a writing surface with drafts.
      Separator()
      HelpText(t("Uten historikk blir dikteringer på skriveflaten bare i minnet. Kopier utkast før du avslutter. Innsikt teller fortsatt ord og tid."))
        .padding(.top, 14)
    }
  }
}

// MARK: - About

struct AboutTab: View {
  @ObservedObject var m: AppModel

  var body: some View {
    Surface {
      VStack(alignment: .leading, spacing: 10) {
        Text("Fonem \(m.version)")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(Look.text)
        Paragraph(t("Diktering som skjer på Macen din. Hold en tast, snakk, slipp, og teksten står der markøren er."))
        Paragraph(t("Fonem er bygd på **NB-Whisper** fra Nasjonalbiblioteket, **Whisper** fra OpenAI og **whisper.cpp** for talegjenkjenning, **Silero VAD** for å finne tale i lyden, og språkmodellen i **macOS** for rydding. Glasset i vinduet og i pillen tegnes av macOS selv."))
      }
      .padding(.horizontal, Metrics.row)
      .padding(.vertical, Metrics.input)
    }

    Caption(t("Oppdatering"))
    Surface { UpdateRows(m: m) }

    Caption(t("Tillatelser"))
    Surface {
      Row(heading: t("Mikrofon"), help: t("For å ta opp det du sier.")) {
        AccessBadge(ok: m.microphone == "gitt")
        Button(t("Åpne")) { Permissions.reveal(.microphone) }.capsuleButton()
      }
      Separator()
      Row(heading: t("Tilgjengelighet"), help: t("For å høre hurtigtasten og lime inn teksten der du skriver.")) {
        AccessBadge(ok: m.accessibility)
        if m.accessibility {
          Button(t("Åpne")) { Permissions.reveal(.accessibility) }.capsuleButton()
        } else {
          Button(t("Rett opp")) { m.fixAccessibility() }
            .capsuleButton()
            .help(t("Står bryteren på uten at det virker? Da husker macOS en eldre utgave av Fonem. Trykk Rett opp, og slå den på igjen."))
          Button(t("Slå på")) { m.requestAccessibility() }.capsuleButton(prominent: true)
        }
      }
      Separator()
      Row(heading: t("Språkmodellen i macOS"), help: t("Brukes til Smart rydding og kommandomodus.")) {
        if m.languageModelReady {
          Badge(t("Klar"), tone: Look.success)
        } else {
          Badge(Formatting.capitalizeFirst(m.languageModelStatus))
        }
      }
    }

    Caption(t("Hjelp"))
    Surface {
      Row(heading: t("Vis innføringen på nytt"), help: t("Går gjennom tillatelser, modell og hurtigtast én gang til.")) {
        Button(t("Start")) { m.showOnboarding() }.capsuleButton()
      }
    }
  }
}

struct AccessBadge: View {
  let ok: Bool

  var body: some View {
    if ok {
      Badge(t("I orden"), tone: Look.success)
    } else {
      Badge(t("Mangler"), tone: Look.warning)
    }
  }
}
